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

    private let streamFlushDebounceNanoseconds: UInt64
    private var syncTask: Task<Void, Never>?
    private var idleFlushTask: Task<Void, Never>?
    private var pendingStreamEventsCount: Int = 0
    private var pendingStreamRecognizedCount: Int = 0
    private var pendingStreamRawCount: Int = 0
    private var dirtySleepSessionIds: [String] = []

    // MARK: - Initialization

    public init(
        database: DatabaseService,
        evaluationEngine: DailyEvaluationEngine? = nil,
        logger: DiagnosticLogger = .shared,
        streamFlushDebounceNanoseconds: UInt64 = 500_000_000
    ) {
        self.database = database
        self.evaluationEngine = evaluationEngine ?? DailyEvaluationEngine(database: database)
        self.logger = logger
        self.streamFlushDebounceNanoseconds = streamFlushDebounceNanoseconds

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
    /// Live events are persisted immediately and sleep evaluation is debounced until the stream idles
    /// (`streamFlushDebounceNanoseconds`, default 500ms) or completes, emitting `SyncCompletionEvent`.
    public func startSync(from stream: AsyncStream<RingEvent>) {
        guard !isSyncing else { return }
        isSyncing = true
        logger.logAsync(.sync, level: .info, "Started continuous event stream synchronization")

        syncTask = Task { [weak self] in
            for await event in stream {
                guard let self = self else { break }
                do {
                    try await self.ingestStreamingEvent(event)
                } catch {
                    await self.logStreamingError(tag: event.tag, error: error)
                }
            }
            await self?.markSyncFinished()
        }
    }

    /// Stops continuous synchronization and cancels listening and debounce tasks.
    public func stopSync() {
        syncTask?.cancel()
        syncTask = nil
        idleFlushTask?.cancel()
        idleFlushTask = nil
        isSyncing = false
        logger.logAsync(.sync, level: .info, "Stopped continuous event stream synchronization")
    }

    private func logStreamingError(tag: UInt8, error: Error) {
        logger.logAsync(
            .sync,
            level: .error,
            "Failed to persist streamed event 0x\(String(format: "%02X", tag)): \(error.localizedDescription)"
        )
    }

    private func ingestStreamingEvent(_ event: RingEvent) async throws {
        let affectedSessionId = try await ingestSingleEvent(event, evaluateImmediately: false)
        pendingStreamEventsCount += 1
        if case .raw = event.payload {
            pendingStreamRawCount += 1
        } else {
            pendingStreamRecognizedCount += 1
        }

        if let sessionId = affectedSessionId, !dirtySleepSessionIds.contains(sessionId) {
            dirtySleepSessionIds.append(sessionId)
        }

        scheduleIdleFlush()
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
        guard pendingStreamEventsCount > 0 || !dirtySleepSessionIds.isEmpty else { return }

        let burstCount = pendingStreamEventsCount
        let recognizedCount = pendingStreamRecognizedCount
        let rawCount = pendingStreamRawCount
        let sessionIds = dirtySleepSessionIds

        pendingStreamEventsCount = 0
        pendingStreamRecognizedCount = 0
        pendingStreamRawCount = 0
        dirtySleepSessionIds = []

        var latestEvalDate: String? = nil

        if !sessionIds.isEmpty {
            var episodesToEvaluate: [SleepEpisodeRecord] = []
            for sessionId in sessionIds {
                if let ep = try? await database.fetchSleepEpisode(sessionId: sessionId) {
                    episodesToEvaluate.append(ep)
                }
            }
            episodesToEvaluate.sort { $0.startTime < $1.startTime }

            for episode in episodesToEvaluate {
                do {
                    let (eval, _) = try await evaluationEngine.evaluateSleepSession(episode)
                    latestEvalDate = eval.evaluationDate
                } catch {
                    logger.logAsync(
                        .sync,
                        level: .error,
                        "Failed to evaluate streamed sleep session '\(episode.sessionId)': \(error.localizedDescription)"
                    )
                }
            }
        } else {
            // Biometrics/temperatures arrived without new sleep packets; refresh latest episode if present
            if let eval = try? await evaluationEngine.evaluateLatestSession() {
                latestEvalDate = eval.evaluationDate
            }
        }

        logger.logAsync(
            .sync,
            level: .info,
            "Stream burst flushed: events=\(burstCount) (recognized=\(recognizedCount), raw=\(rawCount)), sessionsEvaluated=\(sessionIds.count), evaluationDate=\(latestEvalDate ?? "none")"
        )

        syncCompletionContinuation.yield(
            SyncCompletionEvent(
                completedAt: Date(),
                eventsProcessed: burstCount,
                evaluationDate: latestEvalDate
            )
        )
    }

    // MARK: - Single-Event Ingestion

    /// Ingests a single `RingEvent`, saving the raw packet audit and transforming typed payloads into SQLite records.
    public func processEvent(_ event: RingEvent) async throws {
        _ = try await ingestSingleEvent(event, evaluateImmediately: true)
    }

    private func ingestSingleEvent(_ event: RingEvent, evaluateImmediately: Bool) async throws -> String? {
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
            framePayload: event.rawBody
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
            for (index, sample) in samples.enumerated() {
                let sampleTimeMs = baseTimestampMs + Int64(index) * SleepSessionAccumulator.intervalMs
                biometricRecords.append(BiometricSampleRecord(
                    timestamp: sampleTimeMs,
                    heartRateBpm: Double(sample.averageHeartRateBpm),
                    rmssdMs: Double(sample.averageRmssdMs),
                    motionIntensity: 0.0,
                    ppgSignalQuality: 1.0
                ))
            }
            if !biometricRecords.isEmpty {
                try await database.saveBiometricSamples(biometricRecords)
            }

        case .interBeatIntervals(let ibiMs, let quality):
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
            for (index, temp) in temps.enumerated() {
                let sampleTimeMs = baseTimestampMs + Int64(index) * SleepSessionAccumulator.intervalMs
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

        case .sleepPhases(let stages):
            guard !stages.isEmpty else { break }
            let existing = try await database.fetchLatestSleepEpisode()
            var accumulator: SleepSessionAccumulator

            if let existing = existing {
                let existingAcc = SleepSessionAccumulator(from: existing)
                if existingAcc.isContiguous(with: baseTimestampMs, stageCount: stages.count) {
                    accumulator = existingAcc
                    accumulator.merge(baseTimestampMs: baseTimestampMs, stages: stages)
                } else {
                    accumulator = SleepSessionAccumulator(baseTimestampMs: baseTimestampMs, stages: stages)
                }
            } else {
                accumulator = SleepSessionAccumulator(baseTimestampMs: baseTimestampMs, stages: stages)
            }

            let episode = accumulator.toRecord()
            affectedSleepSessionId = episode.sessionId
            try await database.saveSleepEpisode(episode)

            if evaluateImmediately {
                _ = try await evaluationEngine.evaluateSleepSession(episode)
            }

        default:
            // Other payloads (timeSync, ringStart, motion, IBI, raw) are preserved losslessly in raw_ingestion_log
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

        // 1. Pre-scan batch for the earliest valid 0x42 timeSync anchor so even preceding events get accurate dates
        for event in events {
            if case .timeSync(let unixSeconds) = event.payload, unixSeconds > 0 {
                applyTimeSyncAnchor(ringDeciseconds: event.timestampDeciseconds, unixSeconds: unixSeconds)
                break
            }
        }

        // 2. Seed sleep session accumulator from latest persisted episode (supports paginated 0x10 syncs)
        let latestExistingEpisode = try await database.fetchLatestSleepEpisode()
        var sleepAccumulators: [SleepSessionAccumulator] = []
        var modifiedAccumulatorIndices: Set<Int> = []
        if let existing = latestExistingEpisode {
            sleepAccumulators.append(SleepSessionAccumulator(from: existing))
        }

        var rawPackets: [RawIngestionRecord] = []
        rawPackets.reserveCapacity(events.count)
        var biometrics: [BiometricSampleRecord] = []
        var temperatures: [TemperatureTelemetryRecord] = []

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
                framePayload: event.rawBody
            ))
            sequenceCounter += 1

            switch event.payload {
            case .hrv(let samples):
                recognizedCount += 1
                for (index, sample) in samples.enumerated() {
                    let sampleTimeMs = baseTimestampMs + Int64(index) * SleepSessionAccumulator.intervalMs
                    biometrics.append(BiometricSampleRecord(
                        timestamp: sampleTimeMs,
                        heartRateBpm: Double(sample.averageHeartRateBpm),
                        rmssdMs: Double(sample.averageRmssdMs),
                        motionIntensity: 0.0,
                        ppgSignalQuality: 1.0
                    ))
                }

            case .interBeatIntervals(let ibiMs, let quality):
                recognizedCount += 1
                if let sample = Self.makeBiometricSampleFromIBI(
                    baseTimestampMs: baseTimestampMs,
                    ibiMs: ibiMs,
                    quality: quality
                ) {
                    biometrics.append(sample)
                }

            case .temperature(let temps):
                recognizedCount += 1
                for (index, temp) in temps.enumerated() {
                    let sampleTimeMs = baseTimestampMs + Int64(index) * SleepSessionAccumulator.intervalMs
                    let offset = round((temp - 33.0) * 100.0) / 100.0
                    temperatures.append(TemperatureTelemetryRecord(
                        timestamp: sampleTimeMs,
                        rawCelsius: temp,
                        baselineOffsetCelsius: offset
                    ))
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

        let episodesToPersist = modifiedAccumulatorIndices
            .sorted()
            .map { sleepAccumulators[$0].toRecord() }
            .sorted { $0.startTime < $1.startTime }

        // 4. Commit entire batch atomically in a single SQLite WAL transaction
        try await database.saveSyncBatch(
            rawPackets: rawPackets,
            biometrics: biometrics,
            temperatures: temperatures,
            sleepEpisodes: episodesToPersist
        )

        // Update coordinator progress counters after verified commit
        eventsProcessedCount = sequenceCounter
        if maxTimestampMs > 0 {
            lastSyncedTimestamp = maxTimestampMs
        }

        // 5. Evaluate each persisted sleep session ONCE in chronological order
        var latestEvaluation: DailyEvaluationRecord? = nil
        if !episodesToPersist.isEmpty {
            for episode in episodesToPersist {
                let (eval, _) = try await evaluationEngine.evaluateSleepSession(episode)
                latestEvaluation = eval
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
            "Batch synced: events=\(events.count) (recognized=\(recognizedCount), raw=\(rawFallbackCount)), biometrics=\(biometrics.count), temps=\(temperatures.count), episodes=\(episodesToPersist.count), anchor=\(anchorSummary), eval=[\(evalSummary)]"
        )

        syncCompletionContinuation.yield(
            SyncCompletionEvent(
                completedAt: Date(),
                eventsProcessed: events.count,
                evaluationDate: latestEvaluation?.evaluationDate
            )
        )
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
