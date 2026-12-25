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

    /// `UserDefaults` key storing the last verified `0x42` ring decisecond counter.
    public static let clockAnchorRingDsDefaultsKey = "org.openring.lastClockAnchorRingDs"
    /// `UserDefaults` key storing the last verified `0x42` Unix epoch seconds.
    public static let clockAnchorUnixSecDefaultsKey = "org.openring.lastClockAnchorUnixSec"
    /// Physiologically valid nocturnal respiratory rate range in breaths/min (`0x6A` `breathRatePerMin`).
    public static let validRespiratoryRateRange: ClosedRange<Double> = 8.0...28.0

    private let clockAnchorDefaults: UserDefaults?
    private var fallbackAnchorRingDeciseconds: UInt32? = nil
    private var fallbackAnchorUnixSeconds: UInt32? = nil
    private var hasInitializedSequenceId: Bool = false

    /// Rolling 5-minute nocturnal motion bins (normalized `0.0...1.0`) from Gen 3 `0x72` (`sleep_acm_period`).
    private var nocturnalAcmMotionBins: [Int64: (sum: Double, count: Int)] = [:]
    /// Rolling 5-minute nocturnal motion fallback bins from Gen 3 `0x6A` (`sleep_period_info.motionCount`).
    private var nocturnalPeriodMotionBins: [Int64: (sum: Double, count: Int)] = [:]
    /// Raw 30-second nocturnal motion samples from Gen 3 `0x72` (`sleep_acm_period.normalizedMotionIntensity`).
    private var rawAcmMotionSamples: [(timestampMs: Int64, intensity: Double)] = []
    /// Raw 30-second nocturnal motion fallback samples from Gen 3 `0x6A` (`sleep_period_info.motionCount / 30.0`).
    private var rawPeriodMotionSamples: [(timestampMs: Int64, intensity: Double)] = []
    /// Timestamped nocturnal respiratory rate samples (brpm) from Gen 3 `0x6A` (`sleep_period_info.breathRatePerMin`).
    private var nocturnalRespiratorySamples: [(timestampMs: Int64, brpm: Double)] = []
    /// Maximum cached 5-minute motion bins retained in memory across live micro-batches.
    private static let maxCachedMotionBins = 600
    /// Maximum cached raw 30-second motion samples retained in memory across live micro-batches.
    private static let maxCachedRawMotionSamples = 8000
    /// Maximum cached 30-second respiratory rate samples retained in memory across live micro-batches (~33 hours).
    private static let maxCachedRespiratorySamples = 4000
    /// Heuristic episode session ID prefix (hardware `0x4B`/`0x4E`/`0x5A` episodes always use `"sleep_"`).
    public static let heuristicSessionPrefix = "heuristic_sleep_"
    /// Maximum physically plausible sleep duration (24 hours) guarding against malformed packets.
    private static let maxValidSleepDurationSeconds: Int = 24 * 3600
    /// Grouping tolerance (±60s) for Gen 3 `0x5A` chunks and `0x76` bedtime periods belonging to one finalization burst.
    private static let phaseSummaryGroupingWindowMs: Int64 = 60_000
    /// Grouping tolerance (±120s) for matching Gen 3 `0x58` contributors and `0x4C` Sleep Scores to a `0x5A` burst.
    private static let firmwareSummaryGroupingWindowMs: Int64 = 120_000

    private struct PendingSleepPhaseSummary {
        var summaryTimestampMs: Int64
        var chunksByIndex: [UInt8: SleepPhaseDataChunk] = [:]
        var bedtimeStartMs: Int64? = nil
        var bedtimeEndMs: Int64? = nil
        var firmwareSleepScore: Int? = nil
        var firmwareContributors: SleepContributors? = nil
        var persistedSessionId: String? = nil
    }

    private var pendingPhaseSummaries: [PendingSleepPhaseSummary] = []
    private var recentBedtimePeriods: [(summaryTimestampMs: Int64, startMs: Int64, endMs: Int64)] = []
    private var recentFirmwareContributors: [(summaryTimestampMs: Int64, contributors: SleepContributors)] = []
    private var recentFirmwareSleepScores: [(summaryTimestampMs: Int64, score: Int)] = []
    private static let maxCachedPhaseSummaries = 16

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
        streamBatchSize: Int = 64,
        userDefaults: UserDefaults? = nil
    ) {
        self.database = database
        self.evaluationEngine = evaluationEngine ?? DailyEvaluationEngine(database: database)
        self.logger = logger
        self.streamFlushDebounceNanoseconds = streamFlushDebounceNanoseconds
        self.streamBatchSize = max(1, streamBatchSize)
        if let injectedDefaults = userDefaults {
            self.clockAnchorDefaults = injectedDefaults
        } else if database.databasePath != ":memory:" {
            self.clockAnchorDefaults = .standard
        } else {
            self.clockAnchorDefaults = nil
        }

        if let defaults = self.clockAnchorDefaults,
           defaults.object(forKey: Self.clockAnchorRingDsDefaultsKey) != nil,
           defaults.object(forKey: Self.clockAnchorUnixSecDefaultsKey) != nil {
            let storedRingDs = defaults.integer(forKey: Self.clockAnchorRingDsDefaultsKey)
            let storedUnix = defaults.integer(forKey: Self.clockAnchorUnixSecDefaultsKey)
            if storedRingDs >= 0 && storedUnix > 0 {
                self.anchorRingDeciseconds = UInt32(clamping: storedRingDs)
                self.anchorUnixSeconds = UInt32(clamping: storedUnix)
            }
        }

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
                    ppgSignalQuality: 1.0,
                    source: "hrv_0x5D"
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
            recordNocturnalAcmMotion(timestampMs: baseTimestampMs, binMs: binMs, intensity: acm.normalizedMotionIntensity)

        case .sleepPeriodInfo(let info):
            let binMs = Self.alignToFiveMinuteBin(baseTimestampMs)
            let periodMotion = min(1.0, max(0.0, Double(info.motionCount) / 30.0))
            recordNocturnalPeriodMotion(timestampMs: baseTimestampMs, binMs: binMs, intensity: periodMotion)
            recordNocturnalRespiratoryRate(timestampMs: baseTimestampMs, brpm: info.breathRatePerMin)

        case .bedtimePeriod(let bedtime):
            if let dirtyIdx = recordBedtimePeriod(bedtime, event: event, baseTimestampMs: baseTimestampMs) {
                let finalized = try await finalizePhaseSummaries(
                    indices: [dirtyIdx],
                    fallbackNocturnalBins: [],
                    evaluateImmediately: evaluateImmediately
                )
                affectedSleepSessionId = finalized.last?.sessionId
            }

        case .sleepPhaseDataChunk(let chunk):
            let dirtyIdx = recordSleepPhaseDataChunk(chunk, summaryTimestampMs: baseTimestampMs)
            let finalized = try await finalizePhaseSummaries(
                indices: [dirtyIdx],
                fallbackNocturnalBins: [],
                evaluateImmediately: evaluateImmediately
            )
            affectedSleepSessionId = finalized.last?.sessionId

        case .sleepSummaryContributors(let contrib):
            if let dirtyIdx = recordSleepSummaryContributors(contrib, baseTimestampMs: baseTimestampMs) {
                let finalized = try await finalizePhaseSummaries(
                    indices: [dirtyIdx],
                    fallbackNocturnalBins: [],
                    evaluateImmediately: evaluateImmediately
                )
                affectedSleepSessionId = finalized.last?.sessionId
            }

        case .sleepSummary2(let summary2):
            if let dirtyIdx = recordSleepSummary2(summary2, baseTimestampMs: baseTimestampMs) {
                let finalized = try await finalizePhaseSummaries(
                    indices: [dirtyIdx],
                    fallbackNocturnalBins: [],
                    evaluateImmediately: evaluateImmediately
                )
                affectedSleepSessionId = finalized.last?.sessionId
            }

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

            let inheritedRespRate = overlappingHeuristic.compactMap(\.averageRespiratoryRate).first
            let episode = accumulator.toRecord(
                averageRespiratoryRate: computeMedianRespiratoryRate(from: accumulator.startTime, to: accumulator.endTime)
                    ?? accumulator.averageRespiratoryRate
                    ?? inheritedRespRate
            )
            guard episode.durationSeconds > 0 && episode.durationSeconds <= Self.maxValidSleepDurationSeconds else { break }
            affectedSleepSessionId = episode.sessionId
            try await database.saveSleepEpisode(episode)
            for heuristic in overlappingHeuristic {
                try await database.deleteSleepEpisode(sessionId: heuristic.sessionId)
            }

            if evaluateImmediately {
                _ = try await evaluationEngine.evaluateSleepSession(episode)
            }

        case .activityInfo(let info):
            let intervals = Self.makeActivityIntervals(from: info, baseTimestampMs: baseTimestampMs)
            if !intervals.isEmpty {
                try await database.saveActivityIntervals(intervals)
            }

        case .motionEvent(let motion):
            let minuteMs = Self.alignToMinuteBin(baseTimestampMs)
            var acc = MotionMinuteAccumulator()
            acc.add(motion)
            try await database.saveActivityIntervals([acc.toRecord(minuteMs: minuteMs)])

        case .spo2(let spo2Event):
            let samples = Self.makeSpO2Samples(from: spo2Event, tag: event.tag, baseTimestampMs: baseTimestampMs)
            if !samples.isEmpty {
                try await database.saveSpO2Samples(samples)
            }

        case .motionPeriod, .sleepSummary1, .sleepSummary3, .rawIBI:
            // Structurally decoded summary/diagnostic events archived losslessly in raw_ingestion_log
            break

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
        var supersededHeuristicEpisodes: [SleepEpisodeRecord] = []
        if let minTs = minSleepTs, let maxEnd = maxSleepEndTs {
            let overlappingEpisodes = try await database.fetchSleepEpisodesOverlapping(
                from: minTs - SleepSessionAccumulator.contiguityGapMs,
                to: maxEnd + SleepSessionAccumulator.contiguityGapMs
            )
            for ep in overlappingEpisodes {
                if Self.isHeuristicSession(ep.sessionId) {
                    heuristicIdsSupersededByHardware.insert(ep.sessionId)
                    supersededHeuristicEpisodes.append(ep)
                } else {
                    sleepAccumulators.append(SleepSessionAccumulator(from: ep))
                }
            }
        }

        var rawPackets: [RawIngestionRecord] = []
        rawPackets.reserveCapacity(events.count)
        var biometrics: [BiometricSampleRecord] = []
        var temperatures: [TemperatureTelemetryRecord] = []
        var spo2Samples: [SpO2SampleRecord] = []
        var activityByMinute: [Int64: ActivityIntervalRecord] = [:]
        var motionMinutesInBatch: [Int64: MotionMinuteAccumulator] = [:]
        var hrvSampleBinsInBatch: Set<Int64> = []
        var nocturnalEpochBins: Set<Int64> = []
        var periodHrBinsInBatch: [Int64: (sum: Double, count: Int)] = [:]
        var dirtyPhaseSummaryIndices: Set<Int> = []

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
                        ppgSignalQuality: 1.0,
                        source: "hrv_0x5D"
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
                recordNocturnalAcmMotion(timestampMs: baseTimestampMs, binMs: binMs, intensity: acm.normalizedMotionIntensity)

            case .sleepPeriodInfo(let info):
                recognizedCount += 1
                let binMs = Self.alignToFiveMinuteBin(baseTimestampMs)
                nocturnalEpochBins.insert(binMs)
                let periodMotion = min(1.0, max(0.0, Double(info.motionCount) / 30.0))
                recordNocturnalPeriodMotion(timestampMs: baseTimestampMs, binMs: binMs, intensity: periodMotion)
                recordNocturnalRespiratoryRate(timestampMs: baseTimestampMs, brpm: info.breathRatePerMin)
                if info.averageHeartRateBpm > 0 {
                    let existing = periodHrBinsInBatch[binMs] ?? (0.0, 0)
                    periodHrBinsInBatch[binMs] = (existing.sum + info.averageHeartRateBpm, existing.count + 1)
                }

            case .bedtimePeriod(let bedtime):
                recognizedCount += 1
                if let dirtyIdx = recordBedtimePeriod(bedtime, event: event, baseTimestampMs: baseTimestampMs) {
                    dirtyPhaseSummaryIndices.insert(dirtyIdx)
                }

            case .sleepPhaseDataChunk(let chunk):
                recognizedCount += 1
                let dirtyIdx = recordSleepPhaseDataChunk(chunk, summaryTimestampMs: baseTimestampMs)
                dirtyPhaseSummaryIndices.insert(dirtyIdx)

            case .sleepSummaryContributors(let contrib):
                recognizedCount += 1
                if let dirtyIdx = recordSleepSummaryContributors(contrib, baseTimestampMs: baseTimestampMs) {
                    dirtyPhaseSummaryIndices.insert(dirtyIdx)
                }

            case .sleepSummary2(let summary2):
                recognizedCount += 1
                if let dirtyIdx = recordSleepSummary2(summary2, baseTimestampMs: baseTimestampMs) {
                    dirtyPhaseSummaryIndices.insert(dirtyIdx)
                }

            case .activityInfo(let info):
                recognizedCount += 1
                for interval in Self.makeActivityIntervals(from: info, baseTimestampMs: baseTimestampMs) {
                    activityByMinute[interval.timestampMs] = interval
                }

            case .motionEvent(let motion):
                recognizedCount += 1
                let minuteMs = Self.alignToMinuteBin(baseTimestampMs)
                var acc = motionMinutesInBatch[minuteMs] ?? MotionMinuteAccumulator()
                acc.add(motion)
                motionMinutesInBatch[minuteMs] = acc

            case .spo2(let spo2Event):
                recognizedCount += 1
                spo2Samples.append(contentsOf: Self.makeSpO2Samples(from: spo2Event, tag: event.tag, baseTimestampMs: baseTimestampMs))

            case .motionPeriod, .sleepSummary1, .sleepSummary3, .rawIBI:
                recognizedCount += 1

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
                guard sample.source != "ibi_0x80" else { continue }
                let binMs = Self.alignToFiveMinuteBin(sample.timestamp)
                let motion = resolvedNocturnalMotion(forBin: binMs)
                if motion > 0 && sample.motionIntensity == 0 {
                    biometrics[idx] = BiometricSampleRecord(
                        timestamp: sample.timestamp,
                        heartRateBpm: sample.heartRateBpm,
                        rmssdMs: sample.rmssdMs,
                        motionIntensity: motion,
                        ppgSignalQuality: sample.ppgSignalQuality,
                        source: sample.source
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
                    ppgSignalQuality: 1.0,
                    source: "period_0x6A"
                ))
            }
        }

        let hardwareEpisodesToPersist = modifiedAccumulatorIndices
            .sorted()
            .map { idx -> SleepEpisodeRecord in
                let acc = sleepAccumulators[idx]
                let inheritedResp = supersededHeuristicEpisodes.first(where: { ep in
                    ep.endTime >= acc.startTime - SleepSessionAccumulator.contiguityGapMs &&
                    ep.startTime <= acc.endTime + SleepSessionAccumulator.contiguityGapMs &&
                    ep.averageRespiratoryRate != nil
                })?.averageRespiratoryRate
                let respRate = computeMedianRespiratoryRate(from: acc.startTime, to: acc.endTime)
                    ?? acc.averageRespiratoryRate
                    ?? inheritedResp
                return acc.toRecord(averageRespiratoryRate: respRate)
            }
            .filter { $0.durationSeconds > 0 && $0.durationSeconds <= Self.maxValidSleepDurationSeconds }
            .sorted { $0.startTime < $1.startTime }

        var activityIntervalsToPersist = Array(activityByMinute.values)
        for (minuteMs, acc) in motionMinutesInBatch where activityByMinute[minuteMs] == nil {
            activityIntervalsToPersist.append(acc.toRecord(minuteMs: minuteMs))
        }
        activityIntervalsToPersist.sort { $0.timestampMs < $1.timestampMs }

        // 4. Commit entire batch atomically in a single SQLite WAL transaction
        try await database.saveSyncBatch(
            rawPackets: rawPackets,
            biometrics: biometrics,
            temperatures: temperatures,
            sleepEpisodes: hardwareEpisodesToPersist,
            activityIntervals: activityIntervalsToPersist,
            spo2Samples: spo2Samples
        )

        // Delete any overlapping heuristic episodes superseded by hardware 0x4B/0x4E stages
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

        // 4a. Finalize Gen 3 0x5A + 0x76 hardware sleep phase summaries (anchoring to real bedtime, NEVER noon!)
        var phaseSummaryEpisodesPersisted: [SleepEpisodeRecord] = []
        if !dirtyPhaseSummaryIndices.isEmpty {
            phaseSummaryEpisodesPersisted = try await finalizePhaseSummaries(
                indices: dirtyPhaseSummaryIndices,
                fallbackNocturnalBins: nocturnalEpochBins,
                evaluateImmediately: false
            )
            trimPhaseSummaryCachesIfNeeded()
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

        let episodesToEvaluate = (hardwareEpisodesToPersist + phaseSummaryEpisodesPersisted + heuristicEpisodesPersisted)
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
        } else if !biometrics.isEmpty || !temperatures.isEmpty || !nocturnalRespiratorySamples.isEmpty {
            if let latestEpisode = try await database.fetchLatestSleepEpisode() {
                let updatedResp = computeMedianRespiratoryRate(from: latestEpisode.startTime, to: latestEpisode.endTime)
                if let updatedResp, updatedResp != latestEpisode.averageRespiratoryRate {
                    let enriched = SleepEpisodeRecord(
                        sessionId: latestEpisode.sessionId,
                        startTime: latestEpisode.startTime,
                        endTime: latestEpisode.endTime,
                        durationSeconds: latestEpisode.durationSeconds,
                        efficiencyRatio: latestEpisode.efficiencyRatio,
                        deepSleepSeconds: latestEpisode.deepSleepSeconds,
                        remSleepSeconds: latestEpisode.remSleepSeconds,
                        lightSleepSeconds: latestEpisode.lightSleepSeconds,
                        awakeSeconds: latestEpisode.awakeSeconds,
                        lowestHeartRate: latestEpisode.lowestHeartRate,
                        averageHeartRate: latestEpisode.averageHeartRate,
                        averageRmssd: latestEpisode.averageRmssd,
                        temperatureDeviation: latestEpisode.temperatureDeviation,
                        sleepStages: latestEpisode.sleepStages,
                        averageRespiratoryRate: updatedResp
                    )
                    try await database.saveSleepEpisode(enriched)
                    let (eval, _) = try await evaluationEngine.evaluateSleepSession(enriched)
                    latestEvaluation = eval
                } else if !biometrics.isEmpty || !temperatures.isEmpty {
                    latestEvaluation = try await evaluationEngine.evaluateLatestSession()
                }
            }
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
            "Batch synced: events=\(events.count) (recognized=\(recognizedCount), raw=\(rawFallbackCount)), biometrics=\(biometrics.count), temps=\(temperatures.count), activity=\(activityIntervalsToPersist.count), episodes=\(episodesToEvaluate.count), anchor=\(anchorSummary), eval=[\(evalSummary)]"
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
    ///
    /// Isolation invariant (`v9_workout_sessions`): NEVER modifies or purges `workout_sessions` / `workout_hr_samples`
    /// because live `0x22` Exercise HR sessions are not stored in the ring's `0x10` circular flash history.
    @discardableResult
    public func reprocessStoredRawPackets(recomputeEvaluations: Bool = true) async throws -> RawReprocessSummary {
        let reprocessTags: [UInt8] = [0x42, 0x46, 0x47, 0x49, 0x4B, 0x4C, 0x4E, 0x4F, 0x50, 0x58, 0x5A, 0x5D, 0x60, 0x69, 0x6A, 0x6B, 0x6F, 0x70, 0x72, 0x75, 0x76, 0x80]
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

        // 3. Reset in-memory caches before clean replay (only purge DB tables once raw packets are confirmed)
        nocturnalAcmMotionBins.removeAll()
        nocturnalPeriodMotionBins.removeAll()
        rawAcmMotionSamples.removeAll()
        rawPeriodMotionSamples.removeAll()
        nocturnalRespiratorySamples.removeAll()
        pendingPhaseSummaries.removeAll()
        recentBedtimePeriods.removeAll()
        recentFirmwareContributors.removeAll()
        recentFirmwareSleepScores.removeAll()

        // Purge biometric_samples before replay only when raw 0x80 (green_ibi_quality) packets exist
        // so pre-v8 untagged 0x80 rows are cleanly rebuilt with `source = "ibi_0x80"` (0x5D rows are
        // always re-tagged via INSERT OR REPLACE, and non-raw pre-seeded rows remain intact when no 0x80 exists).
        let hasRawIbiPackets = !(try await database.fetchRawPacketsForReprocessing(tags: [0x80], afterId: 0, limit: 1)).isEmpty
        let hasRawSpO2Packets = !(try await database.fetchRawPacketsForReprocessing(tags: [0x6F, 0x70], afterId: 0, limit: 1)).isEmpty

        var didClearStaleRecords = false
        var rawPacketsScanned = 0
        var biometricSamplesUpdated = 0
        var temperatureSamplesUpdated = 0
        var activityIntervalsUpdated = 0

        var hardwareAccumulators: [SleepSessionAccumulator] = []
        var modifiedHardwareIndices: Set<Int> = []
        var allNocturnalBins: Set<Int64> = []
        var allHrvBins: Set<Int64> = []
        var allPeriodHrBins: [Int64: (sum: Double, count: Int)] = [:]
        var reprocessDirtyPhaseIndices: Set<Int> = []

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
            var pageSpO2Samples: [SpO2SampleRecord] = []
            var pageActivityByMinute: [Int64: ActivityIntervalRecord] = [:]
            var pageMotionMinutes: [Int64: MotionMinuteAccumulator] = [:]

            for record in page {
                afterId = record.id
                guard let ringTs = record.ringTimestampDecisec else { continue }

                if !didClearStaleRecords {
                    try await database.deleteAllSleepEpisodes()
                    try await database.deleteAllActivityIntervals()
                    if hasRawIbiPackets {
                        try await database.deleteAllBiometricSamples()
                    }
                    if hasRawSpO2Packets {
                        try await database.deleteAllSpO2Samples()
                    }
                    try await database.healOutlierBiometricRmssd(maxValidRmssdMs: 300.0)
                    didClearStaleRecords = true
                }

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
                            ppgSignalQuality: 1.0,
                            source: "hrv_0x5D"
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
                    recordNocturnalAcmMotion(timestampMs: baseTimestampMs, binMs: binMs, intensity: acm.normalizedMotionIntensity)

                case .sleepPeriodInfo(let info):
                    let binMs = Self.alignToFiveMinuteBin(baseTimestampMs)
                    allNocturnalBins.insert(binMs)
                    let periodMotion = min(1.0, max(0.0, Double(info.motionCount) / 30.0))
                    recordNocturnalPeriodMotion(timestampMs: baseTimestampMs, binMs: binMs, intensity: periodMotion)
                    recordNocturnalRespiratoryRate(timestampMs: baseTimestampMs, brpm: info.breathRatePerMin)
                    if info.averageHeartRateBpm > 0 {
                        let existing = allPeriodHrBins[binMs] ?? (0.0, 0)
                        allPeriodHrBins[binMs] = (existing.sum + info.averageHeartRateBpm, existing.count + 1)
                    }

                case .bedtimePeriod(let bedtime):
                    if let dirtyIdx = recordBedtimePeriod(bedtime, event: event, baseTimestampMs: baseTimestampMs) {
                        reprocessDirtyPhaseIndices.insert(dirtyIdx)
                    }

                case .sleepPhaseDataChunk(let chunk):
                    let dirtyIdx = recordSleepPhaseDataChunk(chunk, summaryTimestampMs: baseTimestampMs)
                    reprocessDirtyPhaseIndices.insert(dirtyIdx)

                case .sleepSummaryContributors(let contrib):
                    if let dirtyIdx = recordSleepSummaryContributors(contrib, baseTimestampMs: baseTimestampMs) {
                        reprocessDirtyPhaseIndices.insert(dirtyIdx)
                    }

                case .sleepSummary2(let summary2):
                    if let dirtyIdx = recordSleepSummary2(summary2, baseTimestampMs: baseTimestampMs) {
                        reprocessDirtyPhaseIndices.insert(dirtyIdx)
                    }

                case .activityInfo(let info):
                    for interval in Self.makeActivityIntervals(from: info, baseTimestampMs: baseTimestampMs) {
                        pageActivityByMinute[interval.timestampMs] = interval
                    }

                case .motionEvent(let motion):
                    let minuteMs = Self.alignToMinuteBin(baseTimestampMs)
                    var acc = pageMotionMinutes[minuteMs] ?? MotionMinuteAccumulator()
                    acc.add(motion)
                    pageMotionMinutes[minuteMs] = acc

                case .spo2(let spo2Event):
                    pageSpO2Samples.append(contentsOf: Self.makeSpO2Samples(from: spo2Event, tag: event.tag, baseTimestampMs: baseTimestampMs))

                case .motionPeriod:
                    break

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

            var pageActivityIntervals = Array(pageActivityByMinute.values)
            for (minuteMs, acc) in pageMotionMinutes where pageActivityByMinute[minuteMs] == nil {
                pageActivityIntervals.append(acc.toRecord(minuteMs: minuteMs))
            }
            pageActivityIntervals.sort { $0.timestampMs < $1.timestampMs }

            if !pageBiometrics.isEmpty || !pageTemperatures.isEmpty || !pageActivityIntervals.isEmpty || !pageSpO2Samples.isEmpty {
                try await database.saveSyncBatch(
                    rawPackets: [],
                    biometrics: pageBiometrics,
                    temperatures: pageTemperatures,
                    sleepEpisodes: [],
                    activityIntervals: pageActivityIntervals,
                    spo2Samples: pageSpO2Samples
                )
                biometricSamplesUpdated += pageBiometrics.count
                temperatureSamplesUpdated += pageTemperatures.count
                activityIntervalsUpdated += pageActivityIntervals.count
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
                ppgSignalQuality: 1.0,
                source: "period_0x6A"
            ))
        }
        if !periodFallbackBiometrics.isEmpty {
            try await database.saveBiometricSamples(periodFallbackBiometrics)
            biometricSamplesUpdated += periodFallbackBiometrics.count
        }

        // 5. Persist reconstructed hardware sleep episodes first (hardware-first priority)
        let hardwareEpisodes = modifiedHardwareIndices
            .sorted()
            .map { idx -> SleepEpisodeRecord in
                let acc = hardwareAccumulators[idx]
                let respRate = computeMedianRespiratoryRate(from: acc.startTime, to: acc.endTime) ?? acc.averageRespiratoryRate
                return acc.toRecord(averageRespiratoryRate: respRate)
            }
            .filter { $0.durationSeconds > 0 && $0.durationSeconds <= Self.maxValidSleepDurationSeconds }
            .sorted { $0.startTime < $1.startTime }
        if !hardwareEpisodes.isEmpty {
            try await database.saveSleepEpisodes(hardwareEpisodes)
        }

        // Finalize Gen 3 0x5A + 0x76 hardware sleep phase episodes (anchored to real bedtime)
        let phaseSummaryEpisodes = try await finalizePhaseSummaries(
            indices: reprocessDirtyPhaseIndices,
            fallbackNocturnalBins: allNocturnalBins,
            evaluateImmediately: false
        )
        trimPhaseSummaryCachesIfNeeded()

        // Synthesize heuristic sleep episodes for nocturnal windows lacking hardware stages
        let synthesizedHeuristicEpisodes = try await synthesizeHeuristicSleepEpisodes(
            nocturnalBins: allNocturnalBins,
            periodHrBins: allPeriodHrBins,
            evaluateImmediately: false
        )

        let totalEpisodesSynthesized = hardwareEpisodes.count + phaseSummaryEpisodes.count + synthesizedHeuristicEpisodes.count

        // 6. Purge stale future/orphan daily_evaluations while preserving valid dates' AI synthesis,
        //    then cascade recompute daily evaluations chronologically.
        var dailyEvaluationsUpdated = 0
        var latestEvaluationDate: String? = nil
        if recomputeEvaluations && rawPacketsScanned > 0 {
            let allEpisodes = try await database.fetchAllSleepEpisodes()
            let primaryDates = allEpisodes
                .filter { $0.durationSeconds >= DailyEvaluationEngine.minimumPrimarySleepSeconds }
                .map { DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: $0.endTime) }
                .sorted()
            let validDateSet = Set(primaryDates)
            try await database.deleteDailyEvaluationsNotIn(dates: validDateSet)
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
            dailyEvaluationsUpdated: dailyEvaluationsUpdated,
            activityIntervalsUpdated: activityIntervalsUpdated
        )

        logger.logAsync(
            .sync,
            level: .info,
            "Reprocessed raw_ingestion_log: scanned=\(summary.rawPacketsScanned), biometrics=\(summary.biometricSamplesUpdated), temps=\(summary.temperatureSamplesUpdated), activity=\(summary.activityIntervalsUpdated), episodes=\(summary.sleepEpisodesSynthesized), evals=\(summary.dailyEvaluationsUpdated)"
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

    // MARK: - Gen 3 0x5A + 0x76 Hardware Sleep Phase Assembly

    /// Records a `0x76` (`BedtimePeriod`) anchored via exact ring-clock offset relative to the event timestamp.
    /// If matching `0x5A` chunks already arrived in an earlier micro-batch (±60s), attaches the bedtime window and
    /// returns the summary index so it can be re-anchored immediately.
    private func recordBedtimePeriod(
        _ bedtime: BedtimePeriod,
        event: RingEvent,
        baseTimestampMs: Int64
    ) -> Int? {
        let startMs = baseTimestampMs - (Int64(event.timestampDeciseconds) - Int64(bedtime.startRingDeciseconds)) * 100
        let endMs = baseTimestampMs - (Int64(event.timestampDeciseconds) - Int64(bedtime.endRingDeciseconds)) * 100
        let durationSec = Int((endMs - startMs) / 1000)
        guard durationSec > 0 && durationSec <= Self.maxValidSleepDurationSeconds else { return nil }

        if let existingIdx = recentBedtimePeriods.firstIndex(where: {
            abs($0.summaryTimestampMs - baseTimestampMs) <= Self.phaseSummaryGroupingWindowMs
        }) {
            recentBedtimePeriods[existingIdx] = (summaryTimestampMs: baseTimestampMs, startMs: startMs, endMs: endMs)
        } else {
            recentBedtimePeriods.append((summaryTimestampMs: baseTimestampMs, startMs: startMs, endMs: endMs))
        }

        if let summaryIdx = pendingPhaseSummaries.firstIndex(where: {
            abs($0.summaryTimestampMs - baseTimestampMs) <= Self.phaseSummaryGroupingWindowMs
        }) {
            pendingPhaseSummaries[summaryIdx].bedtimeStartMs = startMs
            pendingPhaseSummaries[summaryIdx].bedtimeEndMs = endMs
            return summaryIdx
        }
        return nil
    }

    /// Records a `0x5A` (`SleepPhaseDataChunk`), grouping with sibling chunks within ±60s and inheriting any
    /// matching `0x76` bedtime window, `0x58` firmware contributors, and `0x4C` firmware Sleep Score already received.
    private func recordSleepPhaseDataChunk(
        _ chunk: SleepPhaseDataChunk,
        summaryTimestampMs: Int64
    ) -> Int {
        if let existingIdx = pendingPhaseSummaries.firstIndex(where: {
            abs($0.summaryTimestampMs - summaryTimestampMs) <= Self.phaseSummaryGroupingWindowMs
        }) {
            pendingPhaseSummaries[existingIdx].chunksByIndex[chunk.packetIndex] = chunk
            if pendingPhaseSummaries[existingIdx].bedtimeStartMs == nil,
               let matchingBedtime = recentBedtimePeriods.last(where: {
                   abs($0.summaryTimestampMs - summaryTimestampMs) <= Self.phaseSummaryGroupingWindowMs
               }) {
                pendingPhaseSummaries[existingIdx].bedtimeStartMs = matchingBedtime.startMs
                pendingPhaseSummaries[existingIdx].bedtimeEndMs = matchingBedtime.endMs
            }
            if pendingPhaseSummaries[existingIdx].firmwareContributors == nil,
               let matchingContrib = recentFirmwareContributors.last(where: {
                   abs($0.summaryTimestampMs - summaryTimestampMs) <= Self.firmwareSummaryGroupingWindowMs
               }) {
                pendingPhaseSummaries[existingIdx].firmwareContributors = matchingContrib.contributors
            }
            if pendingPhaseSummaries[existingIdx].firmwareSleepScore == nil,
               let matchingScore = recentFirmwareSleepScores.last(where: {
                   abs($0.summaryTimestampMs - summaryTimestampMs) <= Self.firmwareSummaryGroupingWindowMs
               }) {
                pendingPhaseSummaries[existingIdx].firmwareSleepScore = matchingScore.score
            }
            return existingIdx
        }

        var summary = PendingSleepPhaseSummary(summaryTimestampMs: summaryTimestampMs)
        summary.chunksByIndex[chunk.packetIndex] = chunk
        if let matchingBedtime = recentBedtimePeriods.last(where: {
            abs($0.summaryTimestampMs - summaryTimestampMs) <= Self.phaseSummaryGroupingWindowMs
        }) {
            summary.bedtimeStartMs = matchingBedtime.startMs
            summary.bedtimeEndMs = matchingBedtime.endMs
        }
        if let matchingContrib = recentFirmwareContributors.last(where: {
            abs($0.summaryTimestampMs - summaryTimestampMs) <= Self.firmwareSummaryGroupingWindowMs
        }) {
            summary.firmwareContributors = matchingContrib.contributors
        }
        if let matchingScore = recentFirmwareSleepScores.last(where: {
            abs($0.summaryTimestampMs - summaryTimestampMs) <= Self.firmwareSummaryGroupingWindowMs
        }) {
            summary.firmwareSleepScore = matchingScore.score
        }
        pendingPhaseSummaries.append(summary)
        return pendingPhaseSummaries.count - 1
    }

    /// Records a `0x58` (`SleepSummaryContributors`) hardware contributor vector and attaches it to any
    /// matching `PendingSleepPhaseSummary` within `±120s` (DEC-030).
    private func recordSleepSummaryContributors(
        _ summary: SleepSummaryContributors,
        baseTimestampMs: Int64
    ) -> Int? {
        guard let contributors = summary.toSleepContributors() else { return nil }
        if let existingIdx = recentFirmwareContributors.firstIndex(where: {
            abs($0.summaryTimestampMs - baseTimestampMs) <= Self.firmwareSummaryGroupingWindowMs
        }) {
            recentFirmwareContributors[existingIdx] = (summaryTimestampMs: baseTimestampMs, contributors: contributors)
        } else {
            recentFirmwareContributors.append((summaryTimestampMs: baseTimestampMs, contributors: contributors))
        }

        if let summaryIdx = pendingPhaseSummaries.lastIndex(where: {
            abs($0.summaryTimestampMs - baseTimestampMs) <= Self.firmwareSummaryGroupingWindowMs
        }) {
            pendingPhaseSummaries[summaryIdx].firmwareContributors = contributors
            return summaryIdx
        }
        return nil
    }

    /// Records a `0x4C` (`SleepSummary2`) overall firmware Sleep Score and attaches it to any
    /// matching `PendingSleepPhaseSummary` within `±120s` (DEC-030).
    private func recordSleepSummary2(
        _ summary: SleepSummary2,
        baseTimestampMs: Int64
    ) -> Int? {
        let stageTotal = summary.stageEpochs30s.reduce(0) { $0 + Int($1) }
        guard summary.firmwareSleepScore > 0 && (summary.totalBedMinutes > 0 || stageTotal > 0) else { return nil }
        let score = Int(summary.firmwareSleepScore)

        if let existingIdx = recentFirmwareSleepScores.firstIndex(where: {
            abs($0.summaryTimestampMs - baseTimestampMs) <= Self.firmwareSummaryGroupingWindowMs
        }) {
            recentFirmwareSleepScores[existingIdx] = (summaryTimestampMs: baseTimestampMs, score: score)
        } else {
            recentFirmwareSleepScores.append((summaryTimestampMs: baseTimestampMs, score: score))
        }

        if let summaryIdx = pendingPhaseSummaries.lastIndex(where: {
            abs($0.summaryTimestampMs - baseTimestampMs) <= Self.firmwareSummaryGroupingWindowMs
        }) {
            pendingPhaseSummaries[summaryIdx].firmwareSleepScore = score
            return summaryIdx
        }
        return nil
    }

    private func trimPhaseSummaryCachesIfNeeded() {
        if pendingPhaseSummaries.count > Self.maxCachedPhaseSummaries {
            pendingPhaseSummaries.removeFirst(pendingPhaseSummaries.count - Self.maxCachedPhaseSummaries)
        }
        if recentBedtimePeriods.count > Self.maxCachedPhaseSummaries {
            recentBedtimePeriods.removeFirst(recentBedtimePeriods.count - Self.maxCachedPhaseSummaries)
        }
        if recentFirmwareContributors.count > Self.maxCachedPhaseSummaries {
            recentFirmwareContributors.removeFirst(recentFirmwareContributors.count - Self.maxCachedPhaseSummaries)
        }
        if recentFirmwareSleepScores.count > Self.maxCachedPhaseSummaries {
            recentFirmwareSleepScores.removeFirst(recentFirmwareSleepScores.count - Self.maxCachedPhaseSummaries)
        }
    }

    /// Assembles dirty Gen 3 `0x5A` chunk groups into `SleepEpisodeRecord`s anchored to real bedtime (`0x76` first,
    /// then preceding overnight window, never noon summary time), computing exact 30s stage durations and downsampling
    /// 10× 30s → 1× 5-min majority-vote epochs for `SleepViewModel` / `HypnogramChartView`.
    private func finalizePhaseSummaries(
        indices: Set<Int>,
        fallbackNocturnalBins: Set<Int64>,
        evaluateImmediately: Bool
    ) async throws -> [SleepEpisodeRecord] {
        guard !indices.isEmpty else { return [] }

        var persisted: [SleepEpisodeRecord] = []
        let sortedIndices = indices.sorted().filter { $0 >= 0 && $0 < pendingPhaseSummaries.count }

        for idx in sortedIndices {
            let summary = pendingPhaseSummaries[idx]
            guard !summary.chunksByIndex.isEmpty else { continue }

            let orderedPacketIndices = summary.chunksByIndex.keys.sorted()
            var assembled30s: [SleepStage] = []
            assembled30s.reserveCapacity(orderedPacketIndices.count * 52)

            for (pos, pktIdx) in orderedPacketIndices.enumerated() {
                guard let chunk = summary.chunksByIndex[pktIdx] else { continue }
                let isFinalChunk = (pos == orderedPacketIndices.count - 1)
                if isFinalChunk && chunk.trailingPaddingSlots > 0 {
                    let usableCount = max(0, chunk.stages30s.count - chunk.trailingPaddingSlots)
                    assembled30s.append(contentsOf: chunk.stages30s.prefix(usableCount))
                } else {
                    assembled30s.append(contentsOf: chunk.stages30s)
                }
            }

            guard !assembled30s.isEmpty else { continue }

            // Anchor bedtime (Priority 1: 0x76 BedtimePeriod, Priority 2: preceding overnight sleep/bins, Priority 3: end=summaryTs)
            var startTimeMs: Int64
            var endTimeMs: Int64

            if let bedtimeStart = summary.bedtimeStartMs, let bedtimeEnd = summary.bedtimeEndMs, bedtimeEnd > bedtimeStart {
                let maxSlots = max(1, Int((bedtimeEnd - bedtimeStart) / 30_000))
                if assembled30s.count > maxSlots {
                    assembled30s = Array(assembled30s.prefix(maxSlots))
                }
                startTimeMs = bedtimeStart
                endTimeMs = bedtimeStart + Int64(assembled30s.count) * 30_000
            } else {
                let rawDurationMs = Int64(assembled30s.count) * 30_000
                let lookbackLimitMs = summary.summaryTimestampMs - 24 * 3600 * 1000

                if let preceding = try await database.fetchLatestSleepEpisodeEnding(before: summary.summaryTimestampMs),
                   preceding.endTime >= lookbackLimitMs,
                   preceding.sessionId != summary.persistedSessionId {
                    let candidateEnd = min(summary.summaryTimestampMs, preceding.startTime + rawDurationMs)
                    startTimeMs = candidateEnd - rawDurationMs
                    endTimeMs = candidateEnd
                } else if let fallbackStart = Self.latestNocturnalClusterStart(
                    in: fallbackNocturnalBins,
                    endingBefore: summary.summaryTimestampMs,
                    notBefore: lookbackLimitMs
                ) {
                    let candidateEnd = min(summary.summaryTimestampMs, fallbackStart + rawDurationMs)
                    startTimeMs = candidateEnd - rawDurationMs
                    endTimeMs = candidateEnd
                } else {
                    endTimeMs = summary.summaryTimestampMs
                    startTimeMs = summary.summaryTimestampMs - rawDurationMs
                }
            }

            let durationSeconds = assembled30s.count * 30
            guard durationSeconds > 0 && durationSeconds <= Self.maxValidSleepDurationSeconds else { continue }

            var deepSec = 0
            var remSec = 0
            var lightSec = 0
            var awakeSec = 0
            for stage in assembled30s {
                switch stage {
                case .deep: deepSec += 30
                case .rem: remSec += 30
                case .light, .unknown: lightSec += 30
                case .awake: awakeSec += 30
                }
            }

            let efficiency = Double(durationSeconds - awakeSec) / Double(durationSeconds)
            let asleepSec = deepSec + remSec + lightSec
            let rawLatency = SignalProcessor.computeSleepLatencyMinutes(stages: assembled30s, epochSeconds: 30.0)
            let rawWakeRate = SignalProcessor.computeWakeTransitionsPerHour(
                stages: assembled30s,
                totalSleepSeconds: Double(asleepSec)
            )
            let rawMotionRatio = computeRawHighMotionBurstRatio(from: startTimeMs, to: endTimeMs)
            let stages5Min = Self.downsample30sStagesTo5Min(assembled30s)
            let sessionId = "sleep_\(startTimeMs)"

            // If an earlier micro-batch persisted this summary under a fallback startTime, replace it cleanly
            if let prevId = summary.persistedSessionId, prevId != sessionId {
                try await database.deleteSleepEpisode(sessionId: prevId)
            }

            // Delete overlapping heuristic episodes in [startTime - 30m, endTime + 30m] (hardware stages win),
            // carrying forward any persisted 0x6A respiratory rate if in-memory samples were cleared across restarts.
            let overlapping = try await database.fetchSleepEpisodesOverlapping(
                from: startTimeMs - SleepSessionAccumulator.contiguityGapMs,
                to: endTimeMs + SleepSessionAccumulator.contiguityGapMs
            )
            let inheritedRespRate = overlapping
                .filter { Self.isHeuristicSession($0.sessionId) }
                .compactMap(\.averageRespiratoryRate)
                .first
            for ep in overlapping where Self.isHeuristicSession(ep.sessionId) {
                try await database.deleteSleepEpisode(sessionId: ep.sessionId)
            }

            let respRate = computeMedianRespiratoryRate(from: startTimeMs, to: endTimeMs) ?? inheritedRespRate
            let episode = SleepEpisodeRecord(
                sessionId: sessionId,
                startTime: startTimeMs,
                endTime: endTimeMs,
                durationSeconds: durationSeconds,
                efficiencyRatio: efficiency,
                deepSleepSeconds: deepSec,
                remSleepSeconds: remSec,
                lightSleepSeconds: lightSec,
                awakeSeconds: awakeSec,
                lowestHeartRate: 0,
                averageHeartRate: 0.0,
                averageRmssd: 0.0,
                temperatureDeviation: 0.0,
                sleepStages: stages5Min,
                averageRespiratoryRate: respRate,
                firmwareSleepScore: summary.firmwareSleepScore,
                firmwareContributors: summary.firmwareContributors,
                rawWakeTransitionsPerHour: rawWakeRate,
                rawLatencyMinutes: rawLatency,
                rawHighMotionBurstRatio: rawMotionRatio
            )

            try await database.saveSleepEpisode(episode)
            pendingPhaseSummaries[idx].persistedSessionId = sessionId

            if evaluateImmediately {
                _ = try await evaluationEngine.evaluateSleepSession(episode)
            }
            persisted.append(episode)
        }

        return persisted
    }

    private static func latestNocturnalClusterStart(
        in bins: Set<Int64>,
        endingBefore summaryTs: Int64,
        notBefore minTs: Int64
    ) -> Int64? {
        let candidates = bins.filter { $0 >= minTs && $0 < summaryTs }.sorted()
        guard let lastBin = candidates.last else { return nil }
        let gapMs = SleepSessionAccumulator.contiguityGapMs
        let intervalMs = SleepSessionAccumulator.intervalMs
        var clusterStart = lastBin
        var prevBin = lastBin
        for bin in candidates.dropLast().reversed() {
            if prevBin <= bin + intervalMs + gapMs {
                clusterStart = bin
                prevBin = bin
            } else {
                break
            }
        }
        return clusterStart
    }

    /// Downsamples 30-second hardware stages (`0x5A`) into 5-minute bins (`10 × 30s`) via majority vote.
    internal static func downsample30sStagesTo5Min(_ stages30s: [SleepStage]) -> [SleepStage] {
        guard !stages30s.isEmpty else { return [] }
        let binSize = 10
        var result: [SleepStage] = []
        result.reserveCapacity((stages30s.count + binSize - 1) / binSize)

        var idx = 0
        while idx < stages30s.count {
            let end = min(idx + binSize, stages30s.count)
            var deep = 0
            var light = 0
            var rem = 0
            var awake = 0
            for j in idx..<end {
                switch stages30s[j] {
                case .deep: deep += 1
                case .light, .unknown: light += 1
                case .rem: rem += 1
                case .awake: awake += 1
                }
            }
            var winner: SleepStage = .light
            var bestCount = light
            if deep > bestCount { winner = .deep; bestCount = deep }
            if rem > bestCount { winner = .rem; bestCount = rem }
            if awake > bestCount { winner = .awake }
            result.append(winner)
            idx = end
        }
        return result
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

    private static func alignToMinuteBin(_ timestampMs: Int64) -> Int64 {
        let interval: Int64 = 60_000
        let remainder = timestampMs % interval
        return remainder >= 0 ? (timestampMs - remainder) : (timestampMs - remainder - interval)
    }

    private struct MotionMinuteAccumulator {
        var steps: Int = 0
        var activeSeconds: Int = 0
        var maxMet: Double = 0.0

        mutating func add(_ motion: MotionEvent) {
            steps += max(0, motion.estimatedSteps)
            activeSeconds = min(60, activeSeconds + Int(motion.motionSeconds))
            maxMet = max(maxMet, motion.estimatedMet)
        }

        func toRecord(minuteMs: Int64) -> ActivityIntervalRecord {
            let effectiveActiveSec = maxMet >= 1.5 ? activeSeconds : 0
            let calories = SignalProcessor.estimateActiveCalories(met: maxMet, durationSeconds: effectiveActiveSec)
            return ActivityIntervalRecord(
                timestampMs: minuteMs,
                metValue: maxMet,
                estimatedSteps: steps,
                activeSeconds: effectiveActiveSec,
                activeCalories: calories,
                source: "motion_0x47"
            )
        }
    }

    private static func makeSpO2Samples(
        from event: SpO2Event,
        tag: UInt8,
        baseTimestampMs: Int64
    ) -> [SpO2SampleRecord] {
        let validValues = event.spo2Values.filter { (70...100).contains($0) }
        if !validValues.isEmpty {
            return validValues.enumerated().map { idx, val in
                SpO2SampleRecord(
                    timestamp: baseTimestampMs + Int64(idx) * 1_000,
                    spo2Percent: Double(val),
                    qualityOrFlags: Int(event.headerFlags),
                    tag: Int(tag)
                )
            }
        }
        guard event.isValid else { return [] }
        return [
            SpO2SampleRecord(
                timestamp: baseTimestampMs,
                spo2Percent: Double(event.spo2Percent),
                qualityOrFlags: Int(event.headerFlags),
                tag: Int(tag)
            )
        ]
    }

    private static func makeActivityIntervals(
        from info: ActivityInfoEvent,
        baseTimestampMs: Int64
    ) -> [ActivityIntervalRecord] {
        let stepMs = Int64(max(1, info.intervalSeconds)) * 1000
        var records: [ActivityIntervalRecord] = []
        records.reserveCapacity(info.samples.count)
        for sample in info.samples where sample.metValue > 0 || sample.steps > 0 {
            let minuteMs = alignToMinuteBin(baseTimestampMs + Int64(sample.minuteOffset) * stepMs)
            let activeSec = sample.metValue >= 1.5 ? info.intervalSeconds : 0
            let calories = SignalProcessor.estimateActiveCalories(met: sample.metValue, durationSeconds: info.intervalSeconds)
            records.append(ActivityIntervalRecord(
                timestampMs: minuteMs,
                metValue: sample.metValue,
                estimatedSteps: max(0, sample.steps),
                activeSeconds: activeSec,
                activeCalories: calories,
                source: "activity_0x50"
            ))
        }
        return records
    }

    private func recordNocturnalAcmMotion(timestampMs: Int64, binMs: Int64, intensity: Double) {
        let clamped = min(1.0, max(0.0, intensity))
        let existing = nocturnalAcmMotionBins[binMs] ?? (0.0, 0)
        nocturnalAcmMotionBins[binMs] = (existing.sum + clamped, existing.count + 1)
        trimMotionBinCacheIfNeeded(&nocturnalAcmMotionBins)

        rawAcmMotionSamples.append((timestampMs: timestampMs, intensity: clamped))
        if rawAcmMotionSamples.count > Self.maxCachedRawMotionSamples {
            rawAcmMotionSamples.removeFirst(rawAcmMotionSamples.count - (Self.maxCachedRawMotionSamples / 2))
        }
    }

    private func recordNocturnalPeriodMotion(timestampMs: Int64, binMs: Int64, intensity: Double) {
        let clamped = min(1.0, max(0.0, intensity))
        let existing = nocturnalPeriodMotionBins[binMs] ?? (0.0, 0)
        nocturnalPeriodMotionBins[binMs] = (existing.sum + clamped, existing.count + 1)
        trimMotionBinCacheIfNeeded(&nocturnalPeriodMotionBins)

        rawPeriodMotionSamples.append((timestampMs: timestampMs, intensity: clamped))
        if rawPeriodMotionSamples.count > Self.maxCachedRawMotionSamples {
            rawPeriodMotionSamples.removeFirst(rawPeriodMotionSamples.count - (Self.maxCachedRawMotionSamples / 2))
        }
    }

    /// Computes raw 30-second high-motion burst ratio (`> 0.30`) inside `[startMs, endMs]`,
    /// preferring `0x72` (`sleep_acm_period`) over `0x6A` (`sleep_period_info`) fallback (DEC-030).
    private func computeRawHighMotionBurstRatio(from startMs: Int64, to endMs: Int64) -> Double? {
        let acmWindow = rawAcmMotionSamples.filter { $0.timestampMs >= startMs && $0.timestampMs <= endMs }
        if !acmWindow.isEmpty {
            let highCount = acmWindow.filter { $0.intensity > 0.30 }.count
            return Double(highCount) / Double(acmWindow.count)
        }
        let periodWindow = rawPeriodMotionSamples.filter { $0.timestampMs >= startMs && $0.timestampMs <= endMs }
        if !periodWindow.isEmpty {
            let highCount = periodWindow.filter { $0.intensity > 0.30 }.count
            return Double(highCount) / Double(periodWindow.count)
        }
        return nil
    }

    private func recordNocturnalRespiratoryRate(timestampMs: Int64, brpm: Double) {
        guard Self.validRespiratoryRateRange.contains(brpm) else { return }
        nocturnalRespiratorySamples.append((timestampMs: timestampMs, brpm: brpm))
        if nocturnalRespiratorySamples.count > Self.maxCachedRespiratorySamples {
            let dropCount = nocturnalRespiratorySamples.count - (Self.maxCachedRespiratorySamples / 2)
            nocturnalRespiratorySamples.removeFirst(dropCount)
        }
    }

    private func computeMedianRespiratoryRate(from startMs: Int64, to endMs: Int64) -> Double? {
        let values = nocturnalRespiratorySamples
            .filter { $0.timestampMs >= startMs && $0.timestampMs <= endMs && Self.validRespiratoryRateRange.contains($0.brpm) }
            .map(\.brpm)
            .sorted()
        guard !values.isEmpty else { return nil }
        let median: Double
        if values.count % 2 == 1 {
            median = values[values.count / 2]
        } else {
            median = (values[values.count / 2 - 1] + values[values.count / 2]) / 2.0
        }
        return round(median * 100.0) / 100.0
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

            // Fetch all biometric_samples across the merged nocturnal window (prefer non-0x80 nocturnal rows when present)
            let allWindowSamples = try await database.fetchBiometrics(from: mergedStart, to: max(mergedStart, mergedEnd - 1))
            let nonIbiSamples = allWindowSamples.filter { $0.source != "ibi_0x80" }
            let existingSamples = !nonIbiSamples.isEmpty ? nonIbiSamples : allWindowSamples

            // Build per-5-min bin aggregates & update persisted biometric_samples where real 0x72/0x6A motion arrived
            var binHr: [Int64: (sum: Double, count: Int)] = [:]
            var binRmssd: [Int64: (sum: Double, count: Int)] = [:]
            var binMotion: [Int64: (sum: Double, count: Int)] = [:]
            var updatedMotionSamples: [BiometricSampleRecord] = []

            for sample in existingSamples {
                let bin = Self.alignToFiveMinuteBin(sample.timestamp)
                if sample.heartRateBpm > 0 {
                    let prev = binHr[bin] ?? (0.0, 0)
                    binHr[bin] = (prev.sum + sample.heartRateBpm, prev.count + 1)
                }
                if sample.rmssdMs > 0 {
                    let prevR = binRmssd[bin] ?? (0.0, 0)
                    binRmssd[bin] = (prevR.sum + sample.rmssdMs, prevR.count + 1)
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
                        ppgSignalQuality: sample.ppgSignalQuality,
                        source: sample.source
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

            // Build nocturnal epochs and classify with v0.6 percentile + ultradian + smoothed classifier
            // so morning Raw Sensors staging closely aligns with Gen 3 0x5A hardware hypnograms.
            let sortedHrs = validHrValues.sorted()
            let medianHr: Double
            if sortedHrs.isEmpty {
                medianHr = 60.0
            } else if sortedHrs.count % 2 == 1 {
                medianHr = sortedHrs[sortedHrs.count / 2]
            } else {
                medianHr = (sortedHrs[sortedHrs.count / 2 - 1] + sortedHrs[sortedHrs.count / 2]) / 2.0
            }

            let rawEpochs: [SignalProcessor.NocturnalStagingEpoch] = orderedBins.map { bin in
                let hr: Double
                if let agg = binHr[bin], agg.count > 0 {
                    hr = agg.sum / Double(agg.count)
                } else {
                    hr = medianHr
                }

                let rmssd: Double
                if let rAgg = binRmssd[bin], rAgg.count > 0 {
                    rmssd = rAgg.sum / Double(rAgg.count)
                } else {
                    rmssd = 0.0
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

                return SignalProcessor.NocturnalStagingEpoch(
                    heartRateBpm: hr,
                    rmssdMs: rmssd,
                    motionIntensity: motion
                )
            }

            let stages = SignalProcessor.classifyNocturnalSleepStages(epochs: rawEpochs)

            var deepSec = 0
            var remSec = 0
            var lightSec = 0
            var awakeSec = 0
            for stage in stages {
                switch stage {
                case .deep: deepSec += SleepSessionAccumulator.intervalSeconds
                case .rem: remSec += SleepSessionAccumulator.intervalSeconds
                case .light, .unknown: lightSec += SleepSessionAccumulator.intervalSeconds
                case .awake: awakeSec += SleepSessionAccumulator.intervalSeconds
                }
            }

            let asleepSec = deepSec + remSec + lightSec
            // Reject zero-sleep / all-awake daytime motion bursts and <15m stillness fragments
            guard asleepSec >= 15 * 60 else { continue }

            let totalSec = asleepSec + awakeSec
            let efficiency = totalSec > 0 ? Double(asleepSec) / Double(totalSec) : 0.0
            let episodeStart = orderedBins.first!
            let episodeEnd = orderedBins.last! + intervalMs
            let sessionId = "\(Self.heuristicSessionPrefix)\(episodeStart)"

            let respRate = computeMedianRespiratoryRate(from: episodeStart, to: episodeEnd)
            let rawMotionRatio = computeRawHighMotionBurstRatio(from: episodeStart, to: episodeEnd)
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
                sleepStages: stages,
                averageRespiratoryRate: respRate,
                rawHighMotionBurstRatio: rawMotionRatio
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

    /// Clears both the in-memory and persisted `0x42` ring-clock anchor (call on `0x13` ring reboot or Full Re-Sync).
    public func clearPersistedClockAnchor() {
        anchorRingDeciseconds = nil
        anchorUnixSeconds = nil
        fallbackAnchorRingDeciseconds = nil
        fallbackAnchorUnixSeconds = nil
        clockAnchorDefaults?.removeObject(forKey: Self.clockAnchorRingDsDefaultsKey)
        clockAnchorDefaults?.removeObject(forKey: Self.clockAnchorUnixSecDefaultsKey)
        logger.logAsync(.sync, level: .info, "Cleared persisted 0x42 ring-clock anchor")
    }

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

        if let defaults = clockAnchorDefaults {
            defaults.set(Int(ringDeciseconds), forKey: Self.clockAnchorRingDsDefaultsKey)
            defaults.set(Int(unixSeconds), forKey: Self.clockAnchorUnixSecDefaultsKey)
        }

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
                guard abs(diff) <= 300.0 else { continue }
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
            ppgSignalQuality: signalQuality,
            source: "ibi_0x80"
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
    var averageRespiratoryRate: Double?

    /// Preserved only when extending a pre-v2 episode that had no persisted `sleepStages` array.
    private var legacyBase: (startTime: Int64, endTime: Int64, deep: Int, rem: Int, light: Int, awake: Int)?

    init(baseTimestampMs: Int64, stages: [SleepStage]) {
        self.sessionId = "sleep_\(baseTimestampMs)"
        self.epochStages = [:]
        self.lowestHeartRate = 0
        self.averageHeartRate = 0.0
        self.averageRmssd = 0.0
        self.temperatureDeviation = 0.0
        self.averageRespiratoryRate = nil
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
        self.averageRespiratoryRate = episode.averageRespiratoryRate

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

    func toRecord(averageRespiratoryRate overrideRespRate: Double? = nil) -> SleepEpisodeRecord {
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
            sleepStages: orderedStages,
            averageRespiratoryRate: overrideRespRate ?? averageRespiratoryRate
        )
    }
}
