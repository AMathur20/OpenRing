import Foundation
import OpenRingCore

/// Swift 6 isolated actor coordinating the ingestion of decoded telemetry frames from `BLEEngine`
/// directly into the local SQLite database via `DatabaseService`.
///
/// Implements the lossless storage invariant (DEC-002, DEC-010): every received byte stream is archived
/// in `raw_ingestion_log` before parsed biometrics, temperatures, and hardware sleep stages are persisted.
public actor SyncCoordinator {

    // MARK: - State & Dependencies

    public let database: DatabaseService
    public let evaluationEngine: DailyEvaluationEngine
    public let logger: DiagnosticLogger

    /// Broadcast stream emitting a `SyncCompletionEvent` whenever a sync batch or live stream burst finishes.
    public nonisolated let syncCompletions: AsyncStream<SyncCompletionEvent>
    private let syncCompletionContinuation: AsyncStream<SyncCompletionEvent>.Continuation

    public private(set) var isSyncing: Bool = false
    public private(set) var eventsProcessedCount: Int = 0
    public private(set) var lastSyncedTimestamp: Int64? = nil

    /// Most recent `0x42` time-sync anchor ring deciseconds.
    public private(set) var anchorRingDeciseconds: UInt32? = nil
    /// Most recent `0x42` time-sync anchor Unix epoch seconds.
    public private(set) var anchorUnixSeconds: UInt32? = nil

    private var fallbackAnchorRingDeciseconds: UInt32? = nil
    private var fallbackAnchorUnixSeconds: UInt32? = nil
    private var hasInitializedSequenceId: Bool = false

    /// Rolling 5-minute nocturnal motion bins (normalized `0.0...1.0`) from Gen 3 `0x72` (`sleep_acm_period`).
    private var nocturnalAcmMotionBins: [Int64: (sum: Double, count: Int)] = [:]
    /// Rolling 5-minute nocturnal motion fallback bins from Gen 3 `0x6A` (`sleep_period_info.motionCount`).
    private var nocturnalPeriodMotionBins: [Int64: (sum: Double, count: Int)] = [:]
    /// Maximum cached 5-minute motion bins retained in memory across live micro-batches.
    private static let maxCachedMotionBins = 600
    /// Heuristic episode session ID prefix (hardware `0x4B`/`0x4E`/`0x5A` episodes always use `"sleep_"`).
    public static let heuristicSessionPrefix = "heuristic_sleep_"

    private let streamFlushDebounceNanoseconds: UInt64
    private let streamBatchSize: Int
    private var syncTask: Task<Void, Never>?
    private var idleFlushTask: Task<Void, Never>?
    private var pendingStreamEvents: [RingEvent] = []
    private var isFlushingStreamBatch: Bool = false
    private var flushWaiters: [CheckedContinuation<Void, Never>] = []

    // MARK: - Initialization

    public init(
        database: DatabaseService,
        evaluationEngine: DailyEvaluationEngine? = nil,
        logger: DiagnosticLogger = .shared,
        streamFlushDebounceNanoseconds: UInt64 = 500_000_000,
        streamBatchSize: Int = 64
    ) {
        self.database = database
        self.evaluationEngine = evaluationEngine ?? DailyEvaluationEngine(database: database)
        self.logger = logger
        self.streamFlushDebounceNanoseconds = streamFlushDebounceNanoseconds
        self.streamBatchSize = max(1, streamBatchSize)

        let (stream, continuation) = AsyncStream.makeStream(of: SyncCompletionEvent.self)
        self.syncCompletions = stream
        self.syncCompletionContinuation = continuation
    }

    deinit {
        syncTask?.cancel()
        idleFlushTask?.cancel()
        syncCompletionContinuation.finish()
    }

    // MARK: - Streaming Ingestion Pipeline

    /// Starts continuous synchronization from an asynchronous stream of `RingEvent` instances.
    /// Incoming events are buffered into micro-batches (`streamBatchSize`, default 64) and flushed
    /// atomically via `processEvents(_:)` (`database.saveSyncBatch`) whenever the chunk threshold is
    /// reached, the stream idles (`streamFlushDebounceNanoseconds`, default 500ms), or the stream closes.
    public func startSync(from stream: AsyncStream<RingEvent>) {
        guard !isSyncing else { return }
        isSyncing = true
        logger.logAsync(.sync, level: .info, "Started continuous event stream synchronization (batchSize=\(streamBatchSize))")

        syncTask = Task { [weak self] in
            for await event in stream {
                guard let self = self else { break }
                await self.ingestStreamingEvent(event)
            }
            await self?.markSyncFinished()
        }
    }

    /// Stops continuous synchronization, cancels listening/debounce tasks, and flushes any buffered events
    /// before returning so zero streamed events are lost.
    public func stopSync() async {
        syncTask?.cancel()
        syncTask = nil
        idleFlushTask?.cancel()
        idleFlushTask = nil
        await flushPendingStreamBatch()
        isSyncing = false
        logger.logAsync(.sync, level: .info, "Stopped continuous event stream synchronization")
    }

    private func ingestStreamingEvent(_ event: RingEvent) async {
        pendingStreamEvents.append(event)

        if pendingStreamEvents.count >= streamBatchSize {
            idleFlushTask?.cancel()
            idleFlushTask = nil
            await flushPendingStreamBatch()
        } else {
            scheduleIdleFlush()
        }
    }

    private func scheduleIdleFlush() {
        idleFlushTask?.cancel()
        let debounceNs = streamFlushDebounceNanoseconds
        idleFlushTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: debounceNs)
            } catch {
                return
            }
            await self?.flushPendingStreamBatch()
        }
    }

    private func markSyncFinished() async {
        idleFlushTask?.cancel()
        idleFlushTask = nil
        await flushPendingStreamBatch()
        isSyncing = false
        logger.logAsync(.sync, level: .info, "Event stream synchronization finished")
    }

    private func flushPendingStreamBatch() async {
        while isFlushingStreamBatch {
            await withCheckedContinuation { continuation in
                flushWaiters.append(continuation)
            }
        }

        guard !pendingStreamEvents.isEmpty else { return }
        isFlushingStreamBatch = true
        defer {
            isFlushingStreamBatch = false
            let waiters = flushWaiters
            flushWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }

        while !pendingStreamEvents.isEmpty {
            let chunkCount = min(pendingStreamEvents.count, streamBatchSize)
            let batch = Array(pendingStreamEvents.prefix(chunkCount))
            pendingStreamEvents.removeFirst(chunkCount)

            do {
                try await processEvents(batch)
            } catch {
                logger.logAsync(
                    .sync,
                    level: .error,
                    "Failed to persist streamed batch (\(batch.count) events): \(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - Single-Event Ingestion

    /// Ingests a single `RingEvent`, saving the raw packet audit and transforming typed payloads into SQLite records.
    public func processEvent(_ event: RingEvent) async throws {
        _ = try await ingestSingleEvent(event, evaluateImmediately: true)
    }

    private func ensureSequenceIdInitialized() async throws {
        guard !hasInitializedSequenceId else { return }
        let maxSeq = try await database.fetchMaxRawSequenceId()
        if maxSeq >= 0 {
            eventsProcessedCount = max(eventsProcessedCount, maxSeq + 1)
        }
        hasInitializedSequenceId = true
    }

    private func ingestSingleEvent(_ event: RingEvent, evaluateImmediately: Bool) async throws -> String? {
        try await ensureSequenceIdInitialized()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        // 1. Update timeSync anchor if applicable before resolving timestamp
        if case .timeSync(let unixSeconds) = event.payload {
            applyTimeSyncAnchor(ringDeciseconds: event.timestampDeciseconds, unixSeconds: unixSeconds)
        }

        // 2. Lossless Raw Audit Log
        let rawRecord = RawIngestionRecord(
            receivedTimestamp: nowMs,
            packetType: Int(event.tag),
            sequenceId: eventsProcessedCount,
            framePayload: event.rawBody,
            ringTimestampDecisec: Int64(event.timestampDeciseconds)
        )
        try await database.saveRawPacket(rawRecord)

        // 3. Anchor Ring Deciseconds to Unix Epoch Milliseconds
        let baseTimestampMs = resolveTimestampMs(for: event)
        var affectedSleepSessionId: String? = nil

        // 4. Typed Payload Processing
        switch event.payload {
        case .hrv(let samples):
            var biometricRecords: [BiometricSampleRecord] = []
            biometricRecords.reserveCapacity(samples.count)
            var nocturnalBins: Set<Int64> = []
            for (index, sample) in samples.enumerated() {
                let sampleTimeMs = baseTimestampMs + Int64(index) * SleepSessionAccumulator.intervalMs
                let binMs = Self.alignToFiveMinuteBin(sampleTimeMs)
                nocturnalBins.insert(binMs)
                biometricRecords.append(BiometricSampleRecord(
                    timestamp: sampleTimeMs,
                    heartRateBpm: Double(sample.averageHeartRateBpm),
                    rmssdMs: Double(sample.averageRmssdMs),
                    motionIntensity: resolvedNocturnalMotion(forBin: binMs),
                    ppgSignalQuality: 1.0
                ))
            }
            if !biometricRecords.isEmpty {
                try await database.saveBiometricSamples(biometricRecords)
            }
            if !nocturnalBins.isEmpty {
                let synthesized = try await synthesizeHeuristicSleepEpisodes(
                    nocturnalBins: nocturnalBins,
                    periodHrBins: [:],
                    evaluateImmediately: evaluateImmediately
                )
                affectedSleepSessionId = synthesized.last?.sessionId
            }

        case .interBeatIntervals(let ibiMs, let quality):
            guard event.tag == 0x80 else { break }
            if let sample = Self.makeBiometricSampleFromIBI(
                baseTimestampMs: baseTimestampMs,
                ibiMs: ibiMs,
                quality: quality
            ) {
                try await database.saveBiometricSamples([sample])
            }

        case .temperature(let temps):
            var tempRecords: [TemperatureTelemetryRecord] = []
            tempRecords.reserveCapacity(temps.count)
            let stepMs = Self.temperatureSampleIntervalMs(for: event.tag)
            for (index, temp) in temps.enumerated() {
                let sampleTimeMs = baseTimestampMs + Int64(index) * stepMs
                let offset = round((temp - 33.0) * 100.0) / 100.0
                tempRecords.append(TemperatureTelemetryRecord(
                    timestamp: sampleTimeMs,
                    rawCelsius: temp,
                    baselineOffsetCelsius: offset
                ))
            }
            if !tempRecords.isEmpty {
                try await database.saveTemperatureRecords(tempRecords)
            }

        case .sleepAcmPeriod(let acm):
            let binMs = Self.alignToFiveMinuteBin(baseTimestampMs)
            recordNocturnalAcmMotion(binMs: binMs, intensity: acm.normalizedMotionIntensity)

        case .sleepPeriodInfo(let info):
            let binMs = Self.alignToFiveMinuteBin(baseTimestampMs)
            let periodMotion = min(1.0, max(0.0, Double(info.motionCount) / 30.0))
            recordNocturnalPeriodMotion(binMs: binMs, intensity: periodMotion)

        case .sleepPhases(let stages):
            guard !stages.isEmpty else { break }
            let packetEndMs = baseTimestampMs + Int64(stages.count) * SleepSessionAccumulator.intervalMs
            let overlapping = try await database.fetchSleepEpisodesOverlapping(
                from: baseTimestampMs - SleepSessionAccumulator.contiguityGapMs,
                to: packetEndMs + SleepSessionAccumulator.contiguityGapMs
            )
            let overlappingHardware = overlapping.filter { !Self.isHeuristicSession($0.sessionId) }
            let overlappingHeuristic = overlapping.filter { Self.isHeuristicSession($0.sessionId) }
            var accumulator: SleepSessionAccumulator

            if let match = overlappingHardware.last(where: {
                SleepSessionAccumulator(from: $0).isContiguous(with: baseTimestampMs, stageCount: stages.count)
            }) {
                accumulator = SleepSessionAccumulator(from: match)
                accumulator.merge(baseTimestampMs: baseTimestampMs, stages: stages)
            } else {
                accumulator = SleepSessionAccumulator(baseTimestampMs: baseTimestampMs, stages: stages)
            }

            let episode = accumulator.toRecord()
            affectedSleepSessionId = episode.sessionId
            try await database.saveSleepEpisode(episode)
            for heuristic in overlappingHeuristic {
                try await database.deleteSleepEpisode(sessionId: heuristic.sessionId)
            }

            if evaluateImmediately {
                _ = try await evaluationEngine.evaluateSleepSession(episode)
            }

        default:
            // Other payloads (timeSync, ringStart, motion, raw) are preserved losslessly in raw_ingestion_log
            break
        }

        // 5. Update Ingestion State
        eventsProcessedCount += 1
        if baseTimestampMs > 0 {
            lastSyncedTimestamp = max(lastSyncedTimestamp ?? 0, baseTimestampMs)
        }

        return affectedSleepSessionId
    }

    // MARK: - Transactional Batch Ingestion

    /// Ingests an array of history events atomically inside a single SQLite WAL transaction,
    /// pre-scanning for `0x42` time-sync anchors, consolidating all 4-stage-per-byte sleep packets
    /// per contiguous session, evaluating each session ONCE, and emitting a `SyncCompletionEvent`.
    public func processEvents(_ events: [RingEvent]) async throws {
        guard !events.isEmpty else { return }
        try await ensureSequenceIdInitialized()

        // 1. Pre-scan batch for the earliest valid 0x42 timeSync anchor so even preceding events get accurate dates
        for event in events {
            if case .timeSync(let unixSeconds) = event.payload, unixSeconds > 0 {
                applyTimeSyncAnchor(ringDeciseconds: event.timestampDeciseconds, unixSeconds: unixSeconds)
                break
            }
        }

        // 2. Seed sleep session accumulators with ALL existing episodes overlapping incoming sleep packets
        //    (supports multi-night Full Re-Syncs and micro-batched pagination without splitting older nights)
        var minSleepTs: Int64? = nil
        var maxSleepEndTs: Int64? = nil
        var scanRingAnchor = anchorRingDeciseconds
        var scanUnixAnchor = anchorUnixSeconds
        for event in events {
            if case .timeSync(let unixSeconds) = event.payload, unixSeconds > 0 {
                scanRingAnchor = event.timestampDeciseconds
                scanUnixAnchor = unixSeconds
            }
            if case .sleepPhases(let stages) = event.payload, !stages.isEmpty {
                let ts: Int64
                if let r = scanRingAnchor, let u = scanUnixAnchor {
                    ts = event.anchoredTimestampMs(anchorRingDeciseconds: r, anchorUnixSeconds: u)
                } else {
                    ts = resolveTimestampMs(for: event)
                }
                let endTs = ts + Int64(stages.count) * SleepSessionAccumulator.intervalMs
                minSleepTs = minSleepTs.map { min($0, ts) } ?? ts
                maxSleepEndTs = maxSleepEndTs.map { max($0, endTs) } ?? endTs
            }
        }

        var sleepAccumulators: [SleepSessionAccumulator] = []
        var modifiedAccumulatorIndices: Set<Int> = []
        var heuristicIdsSupersededByHardware: Set<String> = []
        if let minTs = minSleepTs, let maxEnd = maxSleepEndTs {
            let overlappingEpisodes = try await database.fetchSleepEpisodesOverlapping(
                from: minTs - SleepSessionAccumulator.contiguityGapMs,
                to: maxEnd + SleepSessionAccumulator.contiguityGapMs
            )
            for ep in overlappingEpisodes {
                if Self.isHeuristicSession(ep.sessionId) {
                    heuristicIdsSupersededByHardware.insert(ep.sessionId)
                } else {
                    sleepAccumulators.append(SleepSessionAccumulator(from: ep))
                }
            }
        }

        var rawPackets: [RawIngestionRecord] = []
        rawPackets.reserveCapacity(events.count)
        var biometrics: [BiometricSampleRecord] = []
        var temperatures: [TemperatureTelemetryRecord] = []
        var hrvSampleBinsInBatch: Set<Int64> = []
        var nocturnalEpochBins: Set<Int64> = []
        var periodHrBinsInBatch: [Int64: (sum: Double, count: Int)] = [:]

        var recognizedCount = 0
        var rawFallbackCount = 0
        var sequenceCounter = eventsProcessedCount
        var maxTimestampMs = lastSyncedTimestamp ?? 0
        let batchNowMs = Int64(Date().timeIntervalSince1970 * 1000)

        // 3. Transform all events in memory
        for event in events {
            if case .timeSync(let unixSeconds) = event.payload {
                applyTimeSyncAnchor(ringDeciseconds: event.timestampDeciseconds, unixSeconds: unixSeconds)
            }

            let baseTimestampMs = resolveTimestampMs(for: event)

            rawPackets.append(RawIngestionRecord(
                receivedTimestamp: batchNowMs,
                packetType: Int(event.tag),
                sequenceId: sequenceCounter,
                framePayload: event.rawBody,
                ringTimestampDecisec: Int64(event.timestampDeciseconds)
            ))
            sequenceCounter += 1

            switch event.payload {
            case .hrv(let samples):
                recognizedCount += 1
                for (index, sample) in samples.enumerated() {
                    let sampleTimeMs = baseTimestampMs + Int64(index) * SleepSessionAccumulator.intervalMs
                    let binMs = Self.alignToFiveMinuteBin(sampleTimeMs)
                    hrvSampleBinsInBatch.insert(binMs)
                    nocturnalEpochBins.insert(binMs)
                    biometrics.append(BiometricSampleRecord(
                        timestamp: sampleTimeMs,
                        heartRateBpm: Double(sample.averageHeartRateBpm),
                        rmssdMs: Double(sample.averageRmssdMs),
                        motionIntensity: resolvedNocturnalMotion(forBin: binMs),
                        ppgSignalQuality: 1.0
                    ))
                }

            case .interBeatIntervals(let ibiMs, let quality):
                recognizedCount += 1
                // Persist daytime 0x80 green_ibi_quality only; nocturnal 0x60 stays in raw_ingestion_log
                // so 6,000+ overnight 0x60 beat packets do not bloat biometric_samples alongside 0x5D.
                guard event.tag == 0x80 else { break }
                if let sample = Self.makeBiometricSampleFromIBI(
                    baseTimestampMs: baseTimestampMs,
                    ibiMs: ibiMs,
                    quality: quality
                ) {
                    biometrics.append(sample)
                }

            case .temperature(let temps):
                recognizedCount += 1
                let stepMs = Self.temperatureSampleIntervalMs(for: event.tag)
                for (index, temp) in temps.enumerated() {
                    let sampleTimeMs = baseTimestampMs + Int64(index) * stepMs
                    let offset = round((temp - 33.0) * 100.0) / 100.0
                    temperatures.append(TemperatureTelemetryRecord(
                        timestamp: sampleTimeMs,
                        rawCelsius: temp,
                        baselineOffsetCelsius: offset
                    ))
                }

            case .sleepAcmPeriod(let acm):
                recognizedCount += 1
                let binMs = Self.alignToFiveMinuteBin(baseTimestampMs)
                nocturnalEpochBins.insert(binMs)
                recordNocturnalAcmMotion(binMs: binMs, intensity: acm.normalizedMotionIntensity)

            case .sleepPeriodInfo(let info):
                recognizedCount += 1
                let binMs = Self.alignToFiveMinuteBin(baseTimestampMs)
                nocturnalEpochBins.insert(binMs)
                let periodMotion = min(1.0, max(0.0, Double(info.motionCount) / 30.0))
                recordNocturnalPeriodMotion(binMs: binMs, intensity: periodMotion)
                if info.averageHeartRateBpm > 0 {
                    let existing = periodHrBinsInBatch[binMs] ?? (0.0, 0)
                    periodHrBinsInBatch[binMs] = (existing.sum + info.averageHeartRateBpm, existing.count + 1)
                }

            case .sleepPhases(let stages):
                recognizedCount += 1
                guard !stages.isEmpty else { break }

                if let matchIdx = sleepAccumulators.lastIndex(where: {
                    $0.isContiguous(with: baseTimestampMs, stageCount: stages.count)
                }) {
                    sleepAccumulators[matchIdx].merge(baseTimestampMs: baseTimestampMs, stages: stages)
                    modifiedAccumulatorIndices.insert(matchIdx)
                } else {
                    let newAcc = SleepSessionAccumulator(baseTimestampMs: baseTimestampMs, stages: stages)
                    sleepAccumulators.append(newAcc)
                    modifiedAccumulatorIndices.insert(sleepAccumulators.count - 1)
                }

            case .raw:
                rawFallbackCount += 1

            default:
                recognizedCount += 1
            }

            if baseTimestampMs > maxTimestampMs {
                maxTimestampMs = baseTimestampMs
            }
        }

        // Re-apply latest resolved nocturnal motion onto any 0x5D biometrics emitted earlier in the same batch
        if !nocturnalAcmMotionBins.isEmpty || !nocturnalPeriodMotionBins.isEmpty {
            for idx in biometrics.indices {
                let sample = biometrics[idx]
                let binMs = Self.alignToFiveMinuteBin(sample.timestamp)
                let motion = resolvedNocturnalMotion(forBin: binMs)
                if motion > 0 && sample.motionIntensity == 0 {
                    biometrics[idx] = BiometricSampleRecord(
                        timestamp: sample.timestamp,
                        heartRateBpm: sample.heartRateBpm,
                        rmssdMs: sample.rmssdMs,
                        motionIntensity: motion,
                        ppgSignalQuality: sample.ppgSignalQuality
                    )
                }
            }
        }

        // Synthesize 5-minute biometric records for 0x6A bins that had no 0x5D HRV sample in this batch
        for (binMs, hrAgg) in periodHrBinsInBatch where !hrvSampleBinsInBatch.contains(binMs) {
            let avgHr = round((hrAgg.sum / Double(hrAgg.count)) * 10.0) / 10.0
            let existingSamples = try await database.fetchBiometrics(from: binMs, to: binMs + SleepSessionAccumulator.intervalMs - 1)
            if existingSamples.isEmpty {
                biometrics.append(BiometricSampleRecord(
                    timestamp: binMs,
                    heartRateBpm: avgHr,
                    rmssdMs: 0.0,
                    motionIntensity: resolvedNocturnalMotion(forBin: binMs),
                    ppgSignalQuality: 1.0
                ))
            }
        }

        let hardwareEpisodesToPersist = modifiedAccumulatorIndices
            .sorted()
            .map { sleepAccumulators[$0].toRecord() }
            .sorted { $0.startTime < $1.startTime }

        // 4. Commit entire batch atomically in a single SQLite WAL transaction
        try await database.saveSyncBatch(
            rawPackets: rawPackets,
            biometrics: biometrics,
            temperatures: temperatures,
            sleepEpisodes: hardwareEpisodesToPersist
        )

        // Delete any overlapping heuristic episodes superseded by hardware 0x4B/0x4E/0x5A stages
        if !hardwareEpisodesToPersist.isEmpty && !heuristicIdsSupersededByHardware.isEmpty {
            for heuristicId in heuristicIdsSupersededByHardware {
                try await database.deleteSleepEpisode(sessionId: heuristicId)
            }
        }

        // Update coordinator progress counters after verified commit
        eventsProcessedCount = sequenceCounter
        if maxTimestampMs > 0 {
            lastSyncedTimestamp = maxTimestampMs
        }

        // 4b. Synthesize Gen 3 heuristic sleep episodes for nocturnal windows lacking hardware 0x4B/0x4E/0x5A
        var heuristicEpisodesPersisted: [SleepEpisodeRecord] = []
        if !nocturnalEpochBins.isEmpty {
            heuristicEpisodesPersisted = try await synthesizeHeuristicSleepEpisodes(
                nocturnalBins: nocturnalEpochBins,
                periodHrBins: periodHrBinsInBatch,
                evaluateImmediately: false
            )
        }

        let episodesToEvaluate = (hardwareEpisodesToPersist + heuristicEpisodesPersisted)
            .sorted { $0.startTime < $1.startTime }

        // 5. Evaluate each persisted sleep session ONCE in chronological order
        var latestEvaluation: DailyEvaluationRecord? = nil
        if !episodesToEvaluate.isEmpty {
            for episode in episodesToEvaluate {
                let (eval, _) = try await evaluationEngine.evaluateSleepSession(episode)
                if let eval = eval {
                    latestEvaluation = eval
                }
            }
        } else if !biometrics.isEmpty || !temperatures.isEmpty {
            latestEvaluation = try await evaluationEngine.evaluateLatestSession()
        }

        // 6. Emit diagnostics and notify UI subscribers
        let anchorSummary: String
        if let ringAnchor = anchorRingDeciseconds, let unixAnchor = anchorUnixSeconds {
            anchorSummary = "0x42(ring=\(ringAnchor)ds,unix=\(unixAnchor)s)"
        } else {
            anchorSummary = "host-fallback"
        }

        let evalSummary: String
        if let eval = latestEvaluation {
            evalSummary = "date=\(eval.evaluationDate), readiness=\(eval.readinessScore), sleep=\(eval.sleepScore)"
        } else {
            evalSummary = "none"
        }

        logger.logAsync(
            .sync,
            level: .info,
            "Batch synced: events=\(events.count) (recognized=\(recognizedCount), raw=\(rawFallbackCount)), biometrics=\(biometrics.count), temps=\(temperatures.count), episodes=\(episodesToEvaluate.count), anchor=\(anchorSummary), eval=[\(evalSummary)]"
        )

        syncCompletionContinuation.yield(
            SyncCompletionEvent(
                completedAt: Date(),
                eventsProcessed: events.count,
                evaluationDate: latestEvaluation?.evaluationDate
            )
        )
    }

    // MARK: - Stored Raw Packet Reprocessing

    /// Re-decodes stored `raw_ingestion_log` frames in memory-bounded pages (without re-inserting raw rows),
    /// correcting `0x75` 30-second temperature timestamps, restoring real `0x72`/`0x6A` nocturnal motion,
    /// synthesizing Gen 3 `heuristic_sleep_*` episodes where hardware `0x4B`/`0x4E`/`0x5A` stages are absent,
    /// and optionally cascading `DailyEvaluationEngine.recomputeEvaluations(from:)` while preserving AI summaries.
    @discardableResult
    public func reprocessStoredRawPackets(recomputeEvaluations: Bool = true) async throws -> RawReprocessSummary {
        let reprocessTags: [UInt8] = [0x42, 0x46, 0x4B, 0x4E, 0x5A, 0x5D, 0x60, 0x69, 0x6A, 0x72, 0x75, 0x80]
        let pageSize = 2000

        // 1. Collect all stored 0x42 time-sync anchors in insertion order
        var timeSyncAnchors: [(id: Int64, ringDecisec: UInt32, unixSeconds: UInt32)] = []
        var anchorAfterId: Int64 = 0
        while true {
            let page = try await database.fetchRawPacketsForReprocessing(tags: [0x42], afterId: anchorAfterId, limit: pageSize)
            guard !page.isEmpty else { break }
            for record in page {
                anchorAfterId = record.id
                guard let ringTs = record.ringTimestampDecisec else { continue }
                let (_, payload) = RingEvent.decodeEventBody(tag: 0x42, body: record.framePayload)
                if case .timeSync(let unixSeconds) = payload, unixSeconds > 0 {
                    timeSyncAnchors.append((id: record.id, ringDecisec: UInt32(clamping: ringTs), unixSeconds: unixSeconds))
                }
            }
            if page.count < pageSize { break }
        }

        // 2. If zero 0x42 anchors exist in raw_ingestion_log, derive fallback anchor from the latest
        //    (max ringTimestampDecisec, receivedTimestampMs) in the stored burst — NEVER wall-clock Date()!
        var fallbackReprocessAnchor: (ringDecisec: UInt32, unixSeconds: UInt32)? = nil
        if timeSyncAnchors.isEmpty {
            var scanAfterId: Int64 = 0
            var bestRingTs: Int64 = -1
            var bestReceivedMs: Int64 = 0
            while true {
                let page = try await database.fetchRawPacketsForReprocessing(tags: reprocessTags, afterId: scanAfterId, limit: pageSize)
                guard !page.isEmpty else { break }
                for record in page {
                    scanAfterId = record.id
                    if let ringTs = record.ringTimestampDecisec, ringTs >= bestRingTs {
                        bestRingTs = ringTs
                        bestReceivedMs = record.receivedTimestampMs
                    }
                }
                if page.count < pageSize { break }
            }
            if bestRingTs >= 0 {
                fallbackReprocessAnchor = (
                    ringDecisec: UInt32(clamping: bestRingTs),
                    unixSeconds: UInt32(clamping: max(0, bestReceivedMs / 1000))
                )
            }
        }

        // 3. Clear existing heuristic episodes & motion bin caches before clean replay
        try await database.deleteHeuristicSleepEpisodes()
        nocturnalAcmMotionBins.removeAll()
        nocturnalPeriodMotionBins.removeAll()

        var rawPacketsScanned = 0
        var biometricSamplesUpdated = 0
        var temperatureSamplesUpdated = 0

        var hardwareAccumulators: [SleepSessionAccumulator] = []
        var modifiedHardwareIndices: Set<Int> = []
        var allNocturnalBins: Set<Int64> = []
        var allHrvBins: Set<Int64> = []
        var allPeriodHrBins: [Int64: (sum: Double, count: Int)] = [:]

        // 4. Page through stored raw packets and replay decoders without writing back to raw_ingestion_log
        var afterId: Int64 = 0
        var anchorIdx = 0
        var activeAnchor: (ringDecisec: UInt32, unixSeconds: UInt32)? =
            timeSyncAnchors.first.map { ($0.ringDecisec, $0.unixSeconds) } ?? fallbackReprocessAnchor

        while true {
            let page = try await database.fetchRawPacketsForReprocessing(tags: reprocessTags, afterId: afterId, limit: pageSize)
            guard !page.isEmpty else { break }

            var pageBiometrics: [BiometricSampleRecord] = []
            var pageTemperatures: [TemperatureTelemetryRecord] = []

            for record in page {
                afterId = record.id
                guard let ringTs = record.ringTimestampDecisec else { continue }
                rawPacketsScanned += 1

                // Advance active 0x42 anchor to the latest anchor with anchor.id <= record.id
                while anchorIdx + 1 < timeSyncAnchors.count && timeSyncAnchors[anchorIdx + 1].id <= record.id {
                    anchorIdx += 1
                    activeAnchor = (timeSyncAnchors[anchorIdx].ringDecisec, timeSyncAnchors[anchorIdx].unixSeconds)
                }

                let ringDecisec = UInt32(clamping: ringTs)
                let (name, payload) = RingEvent.decodeEventBody(tag: record.packetType, body: record.framePayload)
                let event = RingEvent(
                    tag: record.packetType,
                    name: name,
                    timestampDeciseconds: ringDecisec,
                    rawBody: record.framePayload,
                    payload: payload
                )

                let baseTimestampMs: Int64
                if let anchor = activeAnchor {
                    baseTimestampMs = event.anchoredTimestampMs(
                        anchorRingDeciseconds: anchor.ringDecisec,
                        anchorUnixSeconds: anchor.unixSeconds
                    )
                } else {
                    baseTimestampMs = record.receivedTimestampMs
                }

                switch event.payload {
                case .hrv(let samples):
                    for (index, sample) in samples.enumerated() {
                        let sampleTimeMs = baseTimestampMs + Int64(index) * SleepSessionAccumulator.intervalMs
                        let binMs = Self.alignToFiveMinuteBin(sampleTimeMs)
                        allHrvBins.insert(binMs)
                        allNocturnalBins.insert(binMs)
                        pageBiometrics.append(BiometricSampleRecord(
                            timestamp: sampleTimeMs,
                            heartRateBpm: Double(sample.averageHeartRateBpm),
                            rmssdMs: Double(sample.averageRmssdMs),
                            motionIntensity: resolvedNocturnalMotion(forBin: binMs),
                            ppgSignalQuality: 1.0
                        ))
                    }

                case .interBeatIntervals(let ibiMs, let quality):
                    guard event.tag == 0x80 else { break }
                    if let sample = Self.makeBiometricSampleFromIBI(
                        baseTimestampMs: baseTimestampMs,
                        ibiMs: ibiMs,
                        quality: quality
                    ) {
                        pageBiometrics.append(sample)
                    }

                case .temperature(let temps):
                    let stepMs = Self.temperatureSampleIntervalMs(for: event.tag)
                    for (index, temp) in temps.enumerated() {
                        let sampleTimeMs = baseTimestampMs + Int64(index) * stepMs
                        let offset = round((temp - 33.0) * 100.0) / 100.0
                        pageTemperatures.append(TemperatureTelemetryRecord(
                            timestamp: sampleTimeMs,
                            rawCelsius: temp,
                            baselineOffsetCelsius: offset
                        ))
                    }

                case .sleepAcmPeriod(let acm):
                    let binMs = Self.alignToFiveMinuteBin(baseTimestampMs)
                    allNocturnalBins.insert(binMs)
                    recordNocturnalAcmMotion(binMs: binMs, intensity: acm.normalizedMotionIntensity)

                case .sleepPeriodInfo(let info):
                    let binMs = Self.alignToFiveMinuteBin(baseTimestampMs)
                    allNocturnalBins.insert(binMs)
                    let periodMotion = min(1.0, max(0.0, Double(info.motionCount) / 30.0))
                    recordNocturnalPeriodMotion(binMs: binMs, intensity: periodMotion)
                    if info.averageHeartRateBpm > 0 {
                        let existing = allPeriodHrBins[binMs] ?? (0.0, 0)
                        allPeriodHrBins[binMs] = (existing.sum + info.averageHeartRateBpm, existing.count + 1)
                    }

                case .sleepPhases(let stages):
                    guard !stages.isEmpty else { break }
                    if let matchIdx = hardwareAccumulators.lastIndex(where: {
                        $0.isContiguous(with: baseTimestampMs, stageCount: stages.count)
                    }) {
                        hardwareAccumulators[matchIdx].merge(baseTimestampMs: baseTimestampMs, stages: stages)
                        modifiedHardwareIndices.insert(matchIdx)
                    } else {
                        hardwareAccumulators.append(SleepSessionAccumulator(baseTimestampMs: baseTimestampMs, stages: stages))
                        modifiedHardwareIndices.insert(hardwareAccumulators.count - 1)
                    }

                default:
                    break
                }
            }

            if !pageBiometrics.isEmpty || !pageTemperatures.isEmpty {
                try await database.saveSyncBatch(
                    rawPackets: [],
                    biometrics: pageBiometrics,
                    temperatures: pageTemperatures,
                    sleepEpisodes: []
                )
                biometricSamplesUpdated += pageBiometrics.count
                temperatureSamplesUpdated += pageTemperatures.count
            }

            if page.count < pageSize { break }
        }

        // Fill 0x6A-only 5-min bins that had no 0x5D HRV sample
        var periodFallbackBiometrics: [BiometricSampleRecord] = []
        for (binMs, hrAgg) in allPeriodHrBins where !allHrvBins.contains(binMs) {
            let avgHr = round((hrAgg.sum / Double(hrAgg.count)) * 10.0) / 10.0
            periodFallbackBiometrics.append(BiometricSampleRecord(
                timestamp: binMs,
                heartRateBpm: avgHr,
                rmssdMs: 0.0,
                motionIntensity: resolvedNocturnalMotion(forBin: binMs),
                ppgSignalQuality: 1.0
            ))
        }
        if !periodFallbackBiometrics.isEmpty {
            try await database.saveBiometricSamples(periodFallbackBiometrics)
            biometricSamplesUpdated += periodFallbackBiometrics.count
        }

        // 5. Persist reconstructed hardware sleep episodes first (hardware-first priority)
        let hardwareEpisodes = modifiedHardwareIndices
            .sorted()
            .map { hardwareAccumulators[$0].toRecord() }
            .sorted { $0.startTime < $1.startTime }
        if !hardwareEpisodes.isEmpty {
            try await database.saveSleepEpisodes(hardwareEpisodes)
        }

        // Synthesize heuristic sleep episodes for nocturnal windows lacking hardware stages
        let synthesizedHeuristicEpisodes = try await synthesizeHeuristicSleepEpisodes(
            nocturnalBins: allNocturnalBins,
            periodHrBins: allPeriodHrBins,
            evaluateImmediately: false
        )

        let totalEpisodesSynthesized = hardwareEpisodes.count + synthesizedHeuristicEpisodes.count

        // 6. Cascade recompute daily evaluations (preserving existing AI coaching synthesis)
        var dailyEvaluationsUpdated = 0
        var latestEvaluationDate: String? = nil
        if recomputeEvaluations {
            let allEpisodes = try await database.fetchAllSleepEpisodes()
            let primaryDates = allEpisodes
                .filter { $0.durationSeconds >= DailyEvaluationEngine.minimumPrimarySleepSeconds }
                .map { DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: $0.endTime) }
                .sorted()
            if let earliestDate = primaryDates.first {
                let recomputed = try await evaluationEngine.recomputeEvaluations(from: earliestDate)
                dailyEvaluationsUpdated = recomputed.count
                latestEvaluationDate = recomputed.last?.evaluationDate
            }
        }

        let summary = RawReprocessSummary(
            rawPacketsScanned: rawPacketsScanned,
            biometricSamplesUpdated: biometricSamplesUpdated,
            temperatureSamplesUpdated: temperatureSamplesUpdated,
            sleepEpisodesSynthesized: totalEpisodesSynthesized,
            dailyEvaluationsUpdated: dailyEvaluationsUpdated
        )

        logger.logAsync(
            .sync,
            level: .info,
            "Reprocessed raw_ingestion_log: scanned=\(summary.rawPacketsScanned), biometrics=\(summary.biometricSamplesUpdated), temps=\(summary.temperatureSamplesUpdated), episodes=\(summary.sleepEpisodesSynthesized), evals=\(summary.dailyEvaluationsUpdated)"
        )

        syncCompletionContinuation.yield(
            SyncCompletionEvent(
                completedAt: Date(),
                eventsProcessed: summary.rawPacketsScanned,
                evaluationDate: latestEvaluationDate
            )
        )

        return summary
    }

    // MARK: - Gen 3 Heuristic Sleep Session Synthesis

    private static func isHeuristicSession(_ sessionId: String) -> Bool {
        return sessionId.hasPrefix(heuristicSessionPrefix)
    }

    private static func temperatureSampleIntervalMs(for tag: UInt8) -> Int64 {
        // Real Oura Gen 3 0x75 (sleep_temp) emits 7 readings per 3.5-minute packet (30s spacing);
        // 0x46 / 0x69 retain 5-minute spacing.
        return (tag == 0x75) ? 30_000 : SleepSessionAccumulator.intervalMs
    }

    private static func alignToFiveMinuteBin(_ timestampMs: Int64) -> Int64 {
        let interval = SleepSessionAccumulator.intervalMs
        let remainder = timestampMs % interval
        return remainder >= 0 ? (timestampMs - remainder) : (timestampMs - remainder - interval)
    }

    private func recordNocturnalAcmMotion(binMs: Int64, intensity: Double) {
        let clamped = min(1.0, max(0.0, intensity))
        let existing = nocturnalAcmMotionBins[binMs] ?? (0.0, 0)
        nocturnalAcmMotionBins[binMs] = (existing.sum + clamped, existing.count + 1)
        trimMotionBinCacheIfNeeded(&nocturnalAcmMotionBins)
    }

    private func recordNocturnalPeriodMotion(binMs: Int64, intensity: Double) {
        let clamped = min(1.0, max(0.0, intensity))
        let existing = nocturnalPeriodMotionBins[binMs] ?? (0.0, 0)
        nocturnalPeriodMotionBins[binMs] = (existing.sum + clamped, existing.count + 1)
        trimMotionBinCacheIfNeeded(&nocturnalPeriodMotionBins)
    }

    private func resolvedNocturnalMotion(forBin binMs: Int64) -> Double {
        if let acm = nocturnalAcmMotionBins[binMs], acm.count > 0 {
            return min(1.0, max(0.0, acm.sum / Double(acm.count)))
        }
        if let period = nocturnalPeriodMotionBins[binMs], period.count > 0 {
            return min(1.0, max(0.0, period.sum / Double(period.count)))
        }
        return 0.0
    }

    private func trimMotionBinCacheIfNeeded(_ cache: inout [Int64: (sum: Double, count: Int)]) {
        guard cache.count > Self.maxCachedMotionBins else { return }
        let sortedKeys = cache.keys.sorted()
        let dropCount = cache.count - (Self.maxCachedMotionBins / 2)
        for key in sortedKeys.prefix(dropCount) {
            cache.removeValue(forKey: key)
        }
    }

    /// Clusters contiguous 5-minute nocturnal bins (`gap <= 30 min`), merges with any existing overlapping
    /// `"heuristic_sleep_..."` episodes, skips any window covered by hardware `0x4B`/`0x4E`/`0x5A` stages,
    /// classifies 4-stage hypnograms using `SignalProcessor.classifySleepStageHeuristic` with nocturnal
    /// median (p50) HR, updates `biometric_samples.motionIntensity`, and persists the resulting episodes.
    private func synthesizeHeuristicSleepEpisodes(
        nocturnalBins: Set<Int64>,
        periodHrBins: [Int64: (sum: Double, count: Int)],
        evaluateImmediately: Bool
    ) async throws -> [SleepEpisodeRecord] {
        guard !nocturnalBins.isEmpty else { return [] }

        let sortedBins = nocturnalBins.sorted()
        let gapMs = SleepSessionAccumulator.contiguityGapMs
        let intervalMs = SleepSessionAccumulator.intervalMs

        // 1. Cluster incoming nocturnal bins into contiguous windows (gap <= 30 min)
        var clusters: [(start: Int64, end: Int64, bins: [Int64])] = []
        var curStart = sortedBins[0]
        var curEnd = sortedBins[0] + intervalMs
        var curBins: [Int64] = [sortedBins[0]]

        for bin in sortedBins.dropFirst() {
            if bin <= curEnd + gapMs {
                curEnd = max(curEnd, bin + intervalMs)
                curBins.append(bin)
            } else {
                clusters.append((start: curStart, end: curEnd, bins: curBins))
                curStart = bin
                curEnd = bin + intervalMs
                curBins = [bin]
            }
        }
        clusters.append((start: curStart, end: curEnd, bins: curBins))

        var persistedEpisodes: [SleepEpisodeRecord] = []

        for cluster in clusters {
            let overlapping = try await database.fetchSleepEpisodesOverlapping(
                from: cluster.start - gapMs,
                to: cluster.end + gapMs
            )

            // Hardware-first rule: if any hardware 0x4B/0x4E/0x5A episode overlaps this window, skip heuristic synthesis
            if overlapping.contains(where: { !Self.isHeuristicSession($0.sessionId) }) {
                continue
            }

            let overlappingHeuristic = overlapping.filter { Self.isHeuristicSession($0.sessionId) }
            var mergedStart = cluster.start
            var mergedEnd = cluster.end
            for existing in overlappingHeuristic {
                mergedStart = min(mergedStart, existing.startTime)
                mergedEnd = max(mergedEnd, existing.endTime)
            }

            // Fetch all biometric_samples across the merged nocturnal window
            let existingSamples = try await database.fetchBiometrics(from: mergedStart, to: max(mergedStart, mergedEnd - 1))

            // Build per-5-min bin aggregates & update persisted biometric_samples where real 0x72/0x6A motion arrived
            var binHr: [Int64: (sum: Double, count: Int)] = [:]
            var binMotion: [Int64: (sum: Double, count: Int)] = [:]
            var updatedMotionSamples: [BiometricSampleRecord] = []

            for sample in existingSamples {
                let bin = Self.alignToFiveMinuteBin(sample.timestamp)
                if sample.heartRateBpm > 0 {
                    let prev = binHr[bin] ?? (0.0, 0)
                    binHr[bin] = (prev.sum + sample.heartRateBpm, prev.count + 1)
                }
                let cachedMotion = resolvedNocturnalMotion(forBin: bin)
                let effectiveMotion = cachedMotion > 0 ? cachedMotion : sample.motionIntensity
                if effectiveMotion > 0 {
                    let prevM = binMotion[bin] ?? (0.0, 0)
                    binMotion[bin] = (prevM.sum + effectiveMotion, prevM.count + 1)
                }
                if cachedMotion > 0 && abs(sample.motionIntensity - cachedMotion) > 0.001 {
                    updatedMotionSamples.append(BiometricSampleRecord(
                        timestamp: sample.timestamp,
                        heartRateBpm: sample.heartRateBpm,
                        rmssdMs: sample.rmssdMs,
                        motionIntensity: cachedMotion,
                        ppgSignalQuality: sample.ppgSignalQuality
                    ))
                }
            }

            if !updatedMotionSamples.isEmpty {
                try await database.saveBiometricSamples(updatedMotionSamples)
            }

            // Incorporate any 0x6A HR bins & all nocturnal bin timestamps
            var allClusterBins = Set(binHr.keys)
            for bin in cluster.bins {
                allClusterBins.insert(bin)
            }
            for existing in overlappingHeuristic {
                let count = max(0, Int((existing.endTime - existing.startTime) / intervalMs))
                for idx in 0..<count {
                    allClusterBins.insert(existing.startTime + Int64(idx) * intervalMs)
                }
            }
            for (bin, agg) in periodHrBins where bin >= mergedStart && bin < mergedEnd {
                allClusterBins.insert(bin)
                if binHr[bin] == nil {
                    binHr[bin] = agg
                }
            }

            // Require at least 2 nocturnal 5-min epochs (10 min) so single stray packets don't create bogus episodes
            guard allClusterBins.count >= 2 else { continue }

            let orderedBins = allClusterBins.sorted()
            let validHrValues = orderedBins.compactMap { bin -> Double? in
                guard let agg = binHr[bin], agg.count > 0 else { return nil }
                return agg.sum / Double(agg.count)
            }

            // Use nocturnal median (p50) HR as reference baseline for SignalProcessor.classifySleepStageHeuristic
            // so Night 1 produces balanced Deep/Light/REM stages rather than 0% Deep.
            let sortedHrs = validHrValues.sorted()
            let medianHr: Double
            if sortedHrs.isEmpty {
                medianHr = 60.0
            } else if sortedHrs.count % 2 == 1 {
                medianHr = sortedHrs[sortedHrs.count / 2]
            } else {
                medianHr = (sortedHrs[sortedHrs.count / 2 - 1] + sortedHrs[sortedHrs.count / 2]) / 2.0
            }

            var stages: [SleepStage] = []
            stages.reserveCapacity(orderedBins.count)
            var deepSec = 0
            var remSec = 0
            var lightSec = 0
            var awakeSec = 0

            for bin in orderedBins {
                let hr: Double
                if let agg = binHr[bin], agg.count > 0 {
                    hr = agg.sum / Double(agg.count)
                } else {
                    hr = medianHr
                }

                let motion: Double
                let cached = resolvedNocturnalMotion(forBin: bin)
                if cached > 0 {
                    motion = cached
                } else if let mAgg = binMotion[bin], mAgg.count > 0 {
                    motion = mAgg.sum / Double(mAgg.count)
                } else {
                    motion = 0.0
                }

                let stage = SignalProcessor.classifySleepStageHeuristic(
                    heartRateBpm: hr,
                    baselineRhr: medianHr,
                    motionIntensity: motion
                )
                stages.append(stage)
                switch stage {
                case .deep: deepSec += SleepSessionAccumulator.intervalSeconds
                case .rem: remSec += SleepSessionAccumulator.intervalSeconds
                case .light, .unknown: lightSec += SleepSessionAccumulator.intervalSeconds
                case .awake: awakeSec += SleepSessionAccumulator.intervalSeconds
                }
            }

            let totalSec = deepSec + remSec + lightSec + awakeSec
            let efficiency = totalSec > 0 ? Double(totalSec - awakeSec) / Double(totalSec) : 1.0
            let episodeStart = orderedBins.first!
            let episodeEnd = orderedBins.last! + intervalMs
            let sessionId = "\(Self.heuristicSessionPrefix)\(episodeStart)"

            let episode = SleepEpisodeRecord(
                sessionId: sessionId,
                startTime: episodeStart,
                endTime: episodeEnd,
                durationSeconds: totalSec,
                efficiencyRatio: efficiency,
                deepSleepSeconds: deepSec,
                remSleepSeconds: remSec,
                lightSleepSeconds: lightSec,
                awakeSeconds: awakeSec,
                lowestHeartRate: 0,
                averageHeartRate: 0.0,
                averageRmssd: 0.0,
                temperatureDeviation: 0.0,
                sleepStages: stages
            )

            // Remove any obsolete heuristic fragment IDs merged into this session
            for existing in overlappingHeuristic where existing.sessionId != sessionId {
                try await database.deleteSleepEpisode(sessionId: existing.sessionId)
            }

            try await database.saveSleepEpisode(episode)
            if evaluateImmediately {
                _ = try await evaluationEngine.evaluateSleepSession(episode)
            }
            persistedEpisodes.append(episode)
        }

        return persistedEpisodes
    }

    /// Triggers an on-demand re-evaluation of the latest sleep session in the database.
    @discardableResult
    public func evaluateLatestSession() async throws -> DailyEvaluationRecord? {
        return try await evaluationEngine.evaluateLatestSession()
    }

    // MARK: - Timestamp Anchoring

    private func applyTimeSyncAnchor(ringDeciseconds: UInt32, unixSeconds: UInt32) {
        guard unixSeconds > 0 else {
            logger.logAsync(
                .sync,
                level: .warning,
                "Ignored 0x42 timeSync event with unixSeconds=0 (ringDecisec=\(ringDeciseconds))"
            )
            return
        }

        let changed = (anchorRingDeciseconds != ringDeciseconds || anchorUnixSeconds != unixSeconds)
        anchorRingDeciseconds = ringDeciseconds
        anchorUnixSeconds = unixSeconds

        if changed {
            let hostUnixSeconds = Int64(Date().timeIntervalSince1970)
            let driftSeconds = Int64(unixSeconds) - hostUnixSeconds
            logger.logAsync(
                .sync,
                level: .info,
                "Applied 0x42 timeSync anchor: ringDecisec=\(ringDeciseconds), unix=\(unixSeconds)s (deltaVsHost=\(driftSeconds)s)"
            )
        }
    }

    private func resolveTimestampMs(for event: RingEvent) -> Int64 {
        if let ringAnchor = anchorRingDeciseconds, let unixAnchor = anchorUnixSeconds {
            return event.anchoredTimestampMs(
                anchorRingDeciseconds: ringAnchor,
                anchorUnixSeconds: unixAnchor
            )
        }

        if fallbackAnchorRingDeciseconds == nil || fallbackAnchorUnixSeconds == nil {
            let hostUnix = UInt32(max(0, Int64(Date().timeIntervalSince1970)))
            fallbackAnchorRingDeciseconds = event.timestampDeciseconds
            fallbackAnchorUnixSeconds = hostUnix
            logger.logAsync(
                .sync,
                level: .warning,
                "No 0x42 timeSync anchor received yet; using host wall-clock fallback (ringDecisec=\(event.timestampDeciseconds), unix=\(hostUnix)s)"
            )
        }

        return event.anchoredTimestampMs(
            anchorRingDeciseconds: fallbackAnchorRingDeciseconds!,
            anchorUnixSeconds: fallbackAnchorUnixSeconds!
        )
    }

    // MARK: - Daytime IBI (0x80) Conversion

    /// Converts raw inter-beat intervals (`0x80` green_ibi_quality) into a single physiological `BiometricSampleRecord`.
    /// Filters out non-physiological beats outside `300...2000` ms (30–200 bpm) and computes rMSSD strictly across
    /// originally adjacent valid beat pairs so dropped outliers do not create artificial differences.
    internal static func makeBiometricSampleFromIBI(
        baseTimestampMs: Int64,
        ibiMs: [UInt16],
        quality: [UInt8]
    ) -> BiometricSampleRecord? {
        let validRange: ClosedRange<UInt16> = 300...2000

        var validIbiSum: Double = 0.0
        var validCount: Int = 0
        var qualitySum: Double = 0.0
        var qualityCount: Int = 0

        for (index, ibi) in ibiMs.enumerated() {
            guard validRange.contains(ibi) else { continue }
            validIbiSum += Double(ibi)
            validCount += 1
            if index < quality.count {
                let normalized = min(1.0, max(0.0, Double(quality[index]) / 3.0))
                qualitySum += normalized
                qualityCount += 1
            }
        }

        guard validCount > 0 else { return nil }

        let meanIbi = validIbiSum / Double(validCount)
        let heartRateBpm = round((60_000.0 / meanIbi) * 10.0) / 10.0

        var squaredDiffSum: Double = 0.0
        var adjacentPairCount: Int = 0
        if ibiMs.count >= 2 {
            for index in 0..<(ibiMs.count - 1) {
                let current = ibiMs[index]
                let next = ibiMs[index + 1]
                guard validRange.contains(current), validRange.contains(next) else { continue }
                let diff = Double(next) - Double(current)
                squaredDiffSum += diff * diff
                adjacentPairCount += 1
            }
        }

        let rmssdMs: Double
        if adjacentPairCount > 0 {
            rmssdMs = round(sqrt(squaredDiffSum / Double(adjacentPairCount)) * 10.0) / 10.0
        } else {
            rmssdMs = 0.0
        }

        let signalQuality: Double
        if qualityCount > 0 {
            signalQuality = min(1.0, max(0.0, qualitySum / Double(qualityCount)))
        } else {
            signalQuality = 1.0
        }

        return BiometricSampleRecord(
            timestamp: baseTimestampMs,
            heartRateBpm: heartRateBpm,
            rmssdMs: rmssdMs,
            motionIntensity: 0.0,
            ppgSignalQuality: signalQuality
        )
    }
}

// MARK: - Sleep Session Epoch Accumulator

/// Consolidates 4-stage-per-byte hardware sleep packets (`0x4B`/`0x4E`/`0x5A`) by 5-minute epoch timestamp,
/// providing idempotent merging, out-of-order resilience, and lossless stage array persistence.
private struct SleepSessionAccumulator {
    static let intervalSeconds: Int = 300
    static let intervalMs: Int64 = 300_000
    static let contiguityGapMs: Int64 = 1_800_000 // 30 minutes

    var sessionId: String
    var epochStages: [Int64: SleepStage]
    var lowestHeartRate: Int
    var averageHeartRate: Double
    var averageRmssd: Double
    var temperatureDeviation: Double

    /// Preserved only when extending a pre-v2 episode that had no persisted `sleepStages` array.
    private var legacyBase: (startTime: Int64, endTime: Int64, deep: Int, rem: Int, light: Int, awake: Int)?

    init(baseTimestampMs: Int64, stages: [SleepStage]) {
        self.sessionId = "sleep_\(baseTimestampMs)"
        self.epochStages = [:]
        self.lowestHeartRate = 0
        self.averageHeartRate = 0.0
        self.averageRmssd = 0.0
        self.temperatureDeviation = 0.0
        self.legacyBase = nil
        merge(baseTimestampMs: baseTimestampMs, stages: stages)
    }

    init(from episode: SleepEpisodeRecord) {
        self.sessionId = episode.sessionId
        self.epochStages = [:]
        self.lowestHeartRate = episode.lowestHeartRate
        self.averageHeartRate = episode.averageHeartRate
        self.averageRmssd = episode.averageRmssd
        self.temperatureDeviation = episode.temperatureDeviation

        if let stages = episode.sleepStages, !stages.isEmpty {
            for (index, stage) in stages.enumerated() {
                let epochMs = episode.startTime + Int64(index) * Self.intervalMs
                self.epochStages[epochMs] = stage
            }
            self.legacyBase = nil
        } else {
            self.legacyBase = (
                startTime: episode.startTime,
                endTime: episode.endTime,
                deep: episode.deepSleepSeconds,
                rem: episode.remSleepSeconds,
                light: episode.lightSleepSeconds,
                awake: episode.awakeSeconds
            )
        }
    }

    var startTime: Int64 {
        let epochMin = epochStages.keys.min()
        switch (epochMin, legacyBase?.startTime) {
        case let (a?, b?): return min(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return 0
        }
    }

    var endTime: Int64 {
        let epochMaxEnd = epochStages.keys.max().map { $0 + Self.intervalMs }
        switch (epochMaxEnd, legacyBase?.endTime) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return 0
        }
    }

    func isContiguous(with baseTimestampMs: Int64, stageCount: Int) -> Bool {
        let packetEndMs = baseTimestampMs + Int64(stageCount) * Self.intervalMs
        return baseTimestampMs <= (endTime + Self.contiguityGapMs) && packetEndMs >= (startTime - Self.contiguityGapMs)
    }

    mutating func merge(baseTimestampMs: Int64, stages: [SleepStage]) {
        for (index, stage) in stages.enumerated() {
            let epochMs = baseTimestampMs + Int64(index) * Self.intervalMs
            epochStages[epochMs] = stage
        }
    }

    func toRecord() -> SleepEpisodeRecord {
        let sortedEpochs = epochStages.sorted { $0.key < $1.key }

        var deepSec = legacyBase?.deep ?? 0
        var remSec = legacyBase?.rem ?? 0
        var lightSec = legacyBase?.light ?? 0
        var awakeSec = legacyBase?.awake ?? 0

        for (_, stage) in sortedEpochs {
            switch stage {
            case .deep: deepSec += Self.intervalSeconds
            case .rem: remSec += Self.intervalSeconds
            case .light, .unknown: lightSec += Self.intervalSeconds
            case .awake: awakeSec += Self.intervalSeconds
            }
        }

        let totalSec = deepSec + remSec + lightSec + awakeSec
        let efficiency = totalSec > 0 ? Double(totalSec - awakeSec) / Double(totalSec) : 1.0
        let orderedStages: [SleepStage]? = legacyBase == nil ? sortedEpochs.map(\.value) : nil

        return SleepEpisodeRecord(
            sessionId: sessionId,
            startTime: startTime,
            endTime: endTime,
            durationSeconds: totalSec,
            efficiencyRatio: efficiency,
            deepSleepSeconds: deepSec,
            remSleepSeconds: remSec,
            lightSleepSeconds: lightSec,
            awakeSeconds: awakeSec,
            lowestHeartRate: lowestHeartRate,
            averageHeartRate: averageHeartRate,
            averageRmssd: averageRmssd,
            temperatureDeviation: temperatureDeviation,
            sleepStages: orderedStages
        )
    }
}
