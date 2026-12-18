import Testing
import Foundation
import SQLite3
import OpenRingCore
import OpenRingMock
@testable import OpenRingStorage

@Suite("OpenRingStorage SQLite, Evaluation & Sync Tests")
struct DatabaseServiceTests {

    // MARK: - Helpers

    private static func utcTimestampMs(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0) -> Int64 {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        let date = comps.date!
        return Int64(date.timeIntervalSince1970 * 1000.0)
    }

    // MARK: - Migrations & Persistence

    @Test("Database initialization in memory runs v1 and v2 migrations and logs diagnostics")
    func testDatabaseInitAndMigrations() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let dbService = try DatabaseService(inMemory: true, logger: logger)

        let evaluations = try await dbService.fetchLatestDailyEvaluations(limit: 10)
        #expect(evaluations.isEmpty)

        // Allow fire-and-forget logAsync tasks to flush
        try await Task.sleep(nanoseconds: 50_000_000)
        let dbLogs = await logger.entries(subsystem: .database)
        #expect(!dbLogs.isEmpty)
        #expect(dbLogs.contains { $0.message.contains("v1_initial_schema") })
        #expect(dbLogs.contains { $0.message.contains("v2_testable_columns") })
    }

    @Test("Migration v2 upgrades an existing v1-only disk database without losing existing rows")
    func testV1ToV2UpgradeOnDisk() async throws {
        let tempDir = FileManager.default.temporaryDirectory
        let dbPath = tempDir.appendingPathComponent("openring-v1-upgrade-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: "\(dbPath)-wal")
            try? FileManager.default.removeItem(atPath: "\(dbPath)-shm")
        }

        // Create a legacy v1-only database lacking temperatureBaseline & sleepStagesEncoded
        var rawDb: OpaquePointer?
        #expect(sqlite3_open_v2(dbPath, &rawDb, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let legacySQL = """
            CREATE TABLE schema_migrations (version TEXT PRIMARY KEY, applied_at INTEGER NOT NULL);
            CREATE TABLE raw_ingestion_log (id INTEGER PRIMARY KEY AUTOINCREMENT, receivedTimestamp INTEGER NOT NULL, packetType INTEGER NOT NULL, sequenceId INTEGER NOT NULL, framePayload BLOB NOT NULL);
            CREATE TABLE biometric_samples (timestamp INTEGER PRIMARY KEY, heartRateBpm REAL NOT NULL, rmssdMs REAL NOT NULL, motionIntensity REAL NOT NULL, ppgSignalQuality REAL NOT NULL);
            CREATE TABLE temperature_telemetry (timestamp INTEGER PRIMARY KEY, rawCelsius REAL NOT NULL, baselineOffsetCelsius REAL NOT NULL);
            CREATE TABLE sleep_episodes (sessionId TEXT PRIMARY KEY, startTime INTEGER NOT NULL, endTime INTEGER NOT NULL, durationSeconds INTEGER NOT NULL, efficiencyRatio REAL NOT NULL, deepSleepSeconds INTEGER NOT NULL, remSleepSeconds INTEGER NOT NULL, lightSleepSeconds INTEGER NOT NULL, awakeSeconds INTEGER NOT NULL, lowestHeartRate INTEGER NOT NULL, averageHeartRate REAL NOT NULL, averageRmssd REAL NOT NULL, temperatureDeviation REAL NOT NULL);
            CREATE TABLE daily_evaluations (evaluationDate TEXT PRIMARY KEY, readinessScore INTEGER NOT NULL, sleepScore INTEGER NOT NULL, rhrBaseline REAL NOT NULL, hrvBaseline REAL NOT NULL, aiSynthesisMarkdown TEXT, aiModelTag TEXT, generatedAt INTEGER NOT NULL);
            INSERT INTO schema_migrations (version, applied_at) VALUES ('v1_initial_schema', 1700000000000);
            INSERT INTO daily_evaluations (evaluationDate, readinessScore, sleepScore, rhrBaseline, hrvBaseline, aiSynthesisMarkdown, aiModelTag, generatedAt) VALUES ('2026-09-10', 81, 85, 53.0, 62.0, 'Legacy note', 'mock', 1700000000000);
        """
        #expect(sqlite3_exec(rawDb, legacySQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close_v2(rawDb)

        // Reopen with DatabaseService -> v2 migration must succeed and keep legacy row intact
        let dbService = try DatabaseService(customPath: dbPath)
        let legacyEval = try await dbService.fetchDailyEvaluation(for: "2026-09-10")
        #expect(legacyEval != nil)
        #expect(legacyEval?.readinessScore == 81)
        #expect(legacyEval?.temperatureBaseline == nil)
        #expect(legacyEval?.aiSynthesisMarkdown == "Legacy note")

        // Verify v2 columns are now writable and readable
        let upgradedEval = DailyEvaluationRecord(
            evaluationDate: "2026-09-11",
            readinessScore: 86,
            sleepScore: 89,
            rhrBaseline: 52.0,
            hrvBaseline: 65.0,
            temperatureBaseline: 33.42,
            aiSynthesisMarkdown: nil,
            aiModelTag: nil,
            generatedAt: 1700086400000
        )
        try await dbService.saveDailyEvaluation(upgradedEval)
        let fetchedUpgraded = try await dbService.fetchDailyEvaluation(for: "2026-09-11")
        #expect(fetchedUpgraded?.temperatureBaseline == 33.42)
    }

    @Test("Save and range query biometric samples")
    func testBiometricSamplePersistence() async throws {
        let dbService = try DatabaseService(inMemory: true)

        let sample1 = BiometricSampleRecord(
            timestamp: 1715000000000,
            heartRateBpm: 54.0,
            rmssdMs: 65.0,
            motionIntensity: 0.2,
            ppgSignalQuality: 0.95
        )
        let sample2 = BiometricSampleRecord(
            timestamp: 1715000300000,
            heartRateBpm: 52.0,
            rmssdMs: 70.0,
            motionIntensity: 0.1,
            ppgSignalQuality: 0.98
        )

        try await dbService.saveBiometricSamples([sample1, sample2])

        let fetched = try await dbService.fetchBiometrics(from: 1715000000000, to: 1715000500000)
        #expect(fetched.count == 2)
        #expect(fetched[0].heartRateBpm == 54.0)
        #expect(fetched[1].heartRateBpm == 52.0)
    }

    @Test("Round-trip persistence for temperatureBaseline and sleepStages")
    func testV2ColumnsRoundTrip() async throws {
        let dbService = try DatabaseService(inMemory: true)

        let eval = DailyEvaluationRecord(
            evaluationDate: "2026-09-16",
            readinessScore: 84,
            sleepScore: 88,
            rhrBaseline: 52.0,
            hrvBaseline: 64.0,
            temperatureBaseline: 33.58,
            aiSynthesisMarkdown: "Your autonomic recovery is optimal today.",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: 1715010000000
        )
        try await dbService.saveDailyEvaluation(eval)

        let fetchedEval = try await dbService.fetchDailyEvaluation(for: "2026-09-16")
        #expect(fetchedEval == eval)
        #expect(fetchedEval?.temperatureBaseline == 33.58)

        let stages: [SleepStage] = [.awake, .light, .deep, .deep, .light, .rem, .rem, .awake]
        let startMs = Self.utcTimestampMs(year: 2026, month: 9, day: 16, hour: 0)
        let endMs = startMs + Int64(stages.count * 300_000)
        let episode = SleepEpisodeRecord(
            sessionId: "sleep_\(startMs)",
            startTime: startMs,
            endTime: endMs,
            durationSeconds: stages.count * 300,
            efficiencyRatio: 0.75,
            deepSleepSeconds: 600,
            remSleepSeconds: 600,
            lightSleepSeconds: 600,
            awakeSeconds: 600,
            lowestHeartRate: 49,
            averageHeartRate: 53.5,
            averageRmssd: 66.0,
            temperatureDeviation: -0.05,
            sleepStages: stages
        )
        try await dbService.saveSleepEpisode(episode)

        let fetchedEpisode = try await dbService.fetchSleepEpisode(sessionId: episode.sessionId)
        #expect(fetchedEpisode == episode)
        #expect(fetchedEpisode?.sleepStages == stages)
    }

    @Test("Transaction rollback reverts partial writes on error")
    func testTransactionRollback() async throws {
        let dbService = try DatabaseService(inMemory: true)
        struct SimulatedFailure: Error {}

        let sample = BiometricSampleRecord(
            timestamp: 1715000000000,
            heartRateBpm: 55.0,
            rmssdMs: 60.0,
            motionIntensity: 0.1,
            ppgSignalQuality: 0.99
        )

        do {
            try await dbService.beginTransaction()
            try await dbService.saveBiometricSamples([sample])
            throw SimulatedFailure()
        } catch is SimulatedFailure {
            try await dbService.rollbackTransaction()
        }

        let fetched = try await dbService.fetchBiometrics(from: 0, to: Int64.max)
        #expect(fetched.isEmpty)
    }

    // MARK: - Date-Matched Sleep Episode Queries

    @Test("fetchSleepEpisode(forDate:) matches exact wake-up date and prefers primary sleep over daytime naps")
    func testFetchSleepEpisodeForDateAndNapPreference() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Primary night sleep waking on 2026-09-16 at 07:00 UTC (7h = 25,200s)
        let nightStart = Self.utcTimestampMs(year: 2026, month: 9, day: 16, hour: 0)
        let nightEnd = Self.utcTimestampMs(year: 2026, month: 9, day: 16, hour: 7)
        let primarySleep = SleepEpisodeRecord(
            sessionId: "sleep_primary_16",
            startTime: nightStart,
            endTime: nightEnd,
            durationSeconds: 25_200,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 6000,
            remSleepSeconds: 6000,
            lightSleepSeconds: 11_700,
            awakeSeconds: 1500,
            lowestHeartRate: 48,
            averageHeartRate: 52.0,
            averageRmssd: 68.0,
            temperatureDeviation: 0.0,
            sleepStages: [.light, .deep, .rem]
        )

        // Shorter afternoon nap on the same day 14:00–14:45 UTC (45m = 2,700s)
        let napStart = Self.utcTimestampMs(year: 2026, month: 9, day: 16, hour: 14, minute: 0)
        let napEnd = Self.utcTimestampMs(year: 2026, month: 9, day: 16, hour: 14, minute: 45)
        let afternoonNap = SleepEpisodeRecord(
            sessionId: "sleep_nap_16",
            startTime: napStart,
            endTime: napEnd,
            durationSeconds: 2_700,
            efficiencyRatio: 0.85,
            deepSleepSeconds: 0,
            remSleepSeconds: 0,
            lightSleepSeconds: 2_400,
            awakeSeconds: 300,
            lowestHeartRate: 58,
            averageHeartRate: 61.0,
            averageRmssd: 45.0,
            temperatureDeviation: 0.1
        )

        // Next day's sleep waking on 2026-09-17 at 06:30 UTC
        let nextStart = Self.utcTimestampMs(year: 2026, month: 9, day: 16, hour: 23, minute: 30)
        let nextEnd = Self.utcTimestampMs(year: 2026, month: 9, day: 17, hour: 6, minute: 30)
        let nextDaySleep = SleepEpisodeRecord(
            sessionId: "sleep_primary_17",
            startTime: nextStart,
            endTime: nextEnd,
            durationSeconds: 25_200,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 50,
            averageHeartRate: 54.0,
            averageRmssd: 64.0,
            temperatureDeviation: 0.05
        )

        try await dbService.saveSleepEpisodes([primarySleep, afternoonNap, nextDaySleep])

        // 2026-09-16 must select the 7h primary sleep, NOT the more recent 45m afternoon nap!
        let sep16 = try await dbService.fetchSleepEpisode(forDate: "2026-09-16", timeZone: utc)
        #expect(sep16?.sessionId == "sleep_primary_16")
        #expect(sep16?.durationSeconds == 25_200)

        // 2026-09-17 must select the next day's sleep
        let sep17 = try await dbService.fetchSleepEpisode(forDate: "2026-09-17", timeZone: utc)
        #expect(sep17?.sessionId == "sleep_primary_17")

        // Date with no sleep returns nil
        let sep15 = try await dbService.fetchSleepEpisode(forDate: "2026-09-15", timeZone: utc)
        #expect(sep15 == nil)
    }

    // MARK: - Raw Event Tag Inspector Queries

    @Test("fetchRawTagSummaries and fetchRecentRawEvents distinguish recognized vs unrecognized .raw tags")
    func testRawTagInspectorQueries() async throws {
        let dbService = try DatabaseService(inMemory: true)

        let longPayload = Data((0..<40).map { UInt8($0) })
        let records = [
            RawIngestionRecord(receivedTimestamp: 1_000, packetType: 0x42, sequenceId: 0, framePayload: Data([0x10, 0x20, 0x30, 0x40])),
            RawIngestionRecord(receivedTimestamp: 2_000, packetType: 0x5D, sequenceId: 1, framePayload: Data([52, 65])),
            RawIngestionRecord(receivedTimestamp: 3_000, packetType: 0x5D, sequenceId: 2, framePayload: Data([54, 62])),
            RawIngestionRecord(receivedTimestamp: 4_000, packetType: 0x44, sequenceId: 3, framePayload: Data([0xAA, 0xBB, 0xCC])),
            RawIngestionRecord(receivedTimestamp: 5_000, packetType: 0x6F, sequenceId: 4, framePayload: longPayload)
        ]
        try await dbService.saveRawPackets(records)

        let summaries = try await dbService.fetchRawTagSummaries()
        #expect(summaries.count == 4)

        let hrvSummary = summaries.first { $0.tag == 0x5D }
        #expect(hrvSummary?.count == 2)
        #expect(hrvSummary?.isRecognized == true)
        #expect(hrvSummary?.tagName == "hrv_event")
        #expect(hrvSummary?.latestReceivedMs == 3_000)
        #expect(hrvSummary?.latestHexPreview == "36 3e") // 54 = 0x36, 62 = 0x3e

        let timeSyncSummary = summaries.first { $0.tag == 0x42 }
        #expect(timeSyncSummary?.isRecognized == true)
        #expect(timeSyncSummary?.tagName == "time_sync")

        let ibiSummary = summaries.first { $0.tag == 0x44 }
        #expect(ibiSummary?.isRecognized == false)
        #expect(ibiSummary?.latestHexPreview == "aa bb cc")

        let spo2Summary = summaries.first { $0.tag == 0x6F }
        #expect(spo2Summary?.isRecognized == false)
        #expect(spo2Summary?.latestHexPreview.contains("… (40B)") == true)

        let recent = try await dbService.fetchRecentRawEvents(limit: 3)
        #expect(recent.count == 3)
        #expect(recent[0].packetType == 0x6F)
        #expect(recent[0].receivedTimestampMs == 5_000)
        #expect(recent[1].packetType == 0x44)
        #expect(recent[2].packetType == 0x5D)
    }

    // MARK: - SyncCoordinator Anchoring & 4-Stage-Per-Byte Consolidation

    @Test("SyncCoordinator anchors 0x42 timestamps to today and consolidates 21x4=84 sleep stages from MockDataGenerator")
    func testSyncCoordinatorFullNightStream() async throws {
        let logger = DiagnosticLogger(capacity: 100)
        let dbService = try DatabaseService(inMemory: true, logger: logger)
        let coordinator = SyncCoordinator(database: dbService, logger: logger)

        let generator = MockDataGenerator()
        let fullNightBytes = generator.generateFullNightStream()
        let reassembler = PacketReassemblyEngine()
        let events = await reassembler.ingestAndExtractEvents(fullNightBytes)

        #expect(events.count == 190)

        // Listen for SyncCompletionEvent emitted by processEvents
        let completionTask = Task<SyncCompletionEvent?, Never> {
            for await event in coordinator.syncCompletions {
                return event
            }
            return nil
        }

        try await coordinator.processEvents(events)

        let completion = await completionTask.value
        #expect(completion != nil)
        #expect(completion?.eventsProcessed == 190)
        #expect(completion?.evaluationDate != nil)

        // Verify counts in SQLite
        let biometrics = try await dbService.fetchBiometrics(from: 0, to: Int64.max)
        let temps = try await dbService.fetchTemperature(from: 0, to: Int64.max)
        let rawEvents = try await dbService.fetchRecentRawEvents(limit: 250)
        #expect(biometrics.count == 84)
        #expect(temps.count == 84)
        #expect(rawEvents.count == 190)

        // Verify timestamps are anchored to the current year (NOT 1970 or 1975!)
        let episode = try await dbService.fetchLatestSleepEpisode()
        #expect(episode != nil)
        let currentYear = Calendar.current.component(.year, from: Date())
        let episodeYear = Calendar.current.component(.year, from: Date(timeIntervalSince1970: Double(episode!.endTime) / 1000.0))
        #expect(episodeYear == currentYear)

        // Verify exact 4-stage-per-byte consolidation (zero spurious .deep padding, zero baseDeep truncation)
        let expectedStages = generator.generateRealisticNightSleepStages()
        #expect(episode?.sleepStages == expectedStages)
        #expect(episode?.durationSeconds == 84 * 300) // 25,200s = 7h
        #expect(episode?.awakeSeconds == 5 * 300)     // 1,500s
        #expect(episode?.lightSleepSeconds == 39 * 300) // 11,700s
        #expect(episode?.deepSleepSeconds == 20 * 300)  // 6,000s
        #expect(episode?.remSleepSeconds == 20 * 300)   // 6,000s

        // Verify evaluation was created for today's anchored wake date with rolling thermal baseline
        let evalDate = DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: episode!.endTime)
        let evaluation = try await dbService.fetchDailyEvaluation(for: evalDate)
        #expect(evaluation != nil)
        #expect(evaluation?.temperatureBaseline != nil)
        #expect(evaluation!.temperatureBaseline! > 33.0)
        #expect(evaluation?.aiSynthesisMarkdown == nil)

        // Verify date-matched lookup returns the same episode
        let matchedEpisode = try await dbService.fetchSleepEpisode(forDate: evalDate)
        #expect(matchedEpisode?.sessionId == episode?.sessionId)

        // Verify [SyncCoordinator] diagnostic logs were emitted
        try await Task.sleep(nanoseconds: 50_000_000)
        let syncLogs = await logger.entries(subsystem: .sync)
        #expect(!syncLogs.isEmpty)
        #expect(syncLogs.contains { $0.message.contains("0x42 timeSync anchor") })
        #expect(syncLogs.contains { $0.message.contains("Batch synced") })
    }

    @Test("SyncCoordinator pre-scans 0x42 anchor even when preceding events arrive first and falls back to host clock without 0x42")
    func testSyncCoordinatorAnchoringEdgeCases() async throws {
        // Case 1: Events precede 0x42 in the batch
        let db1 = try DatabaseService(inMemory: true)
        let coord1 = SyncCoordinator(database: db1)
        let anchorUnix = UInt32(Self.utcTimestampMs(year: 2026, month: 10, day: 1, hour: 0) / 1000)

        let hrvBeforeAnchor = RingEvent(
            tag: 0x5D,
            name: "hrv_event",
            timestampDeciseconds: 500_000,
            rawBody: Data([52, 66]),
            payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 52, averageRmssdMs: 66)])
        )
        let lateTimeSync = RingEvent(
            tag: 0x42,
            name: "time_sync",
            timestampDeciseconds: 500_000,
            rawBody: Data(count: 4),
            payload: .timeSync(unixSeconds: anchorUnix)
        )

        try await coord1.processEvents([hrvBeforeAnchor, lateTimeSync])
        let samples1 = try await db1.fetchBiometrics(from: 0, to: Int64.max)
        #expect(samples1.count == 1)
        #expect(samples1[0].timestamp == Int64(anchorUnix) * 1000)

        // Case 2: No 0x42 present -> host wall-clock fallback (never 1970/1975!)
        let db2 = try DatabaseService(inMemory: true)
        let coord2 = SyncCoordinator(database: db2)
        let unanchoredHrv = RingEvent(
            tag: 0x5D,
            name: "hrv_event",
            timestampDeciseconds: 12_345,
            rawBody: Data([55, 60]),
            payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 55, averageRmssdMs: 60)])
        )
        try await coord2.processEvents([unanchoredHrv])
        let samples2 = try await db2.fetchBiometrics(from: 0, to: Int64.max)
        #expect(samples2.count == 1)
        let year2 = Calendar.current.component(.year, from: Date(timeIntervalSince1970: Double(samples2[0].timestamp) / 1000.0))
        let currentYear = Calendar.current.component(.year, from: Date())
        #expect(year2 == currentYear)
    }

    @Test("SyncCoordinator startSync debounces streaming burst and emits SyncCompletionEvent")
    func testSyncCoordinatorStreamingDebounceFlush() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(
            database: dbService,
            streamFlushDebounceNanoseconds: 80_000_000 // 80ms for fast deterministic test
        )

        let (eventStream, eventContinuation) = AsyncStream.makeStream(of: RingEvent.self)
        await coordinator.startSync(from: eventStream)

        let completionTask = Task<SyncCompletionEvent?, Never> {
            for await event in coordinator.syncCompletions {
                return event
            }
            return nil
        }

        let generator = MockDataGenerator()
        let anchorUnix = MockDataGenerator.defaultNightStartUnixSeconds()
        let tsEvent = RingEvent.from(packet: generator.generateTimeSyncPacket(timestampDeciseconds: 1_000_000, unixSeconds: anchorUnix))
        // Emit 10x 4-stage packets = 40 stages (3h 20m >= 3h minimum primary sleep) to verify debounced evaluation
        var expectedStages: [SleepStage] = []
        let chunkPattern: [SleepStage] = [.light, .deep, .rem, .light]
        eventContinuation.yield(tsEvent)
        for chunkIdx in 0..<10 {
            let chunkTs: UInt32 = 1_000_000 + UInt32(chunkIdx) * 12_000 // 4 epochs * 300s * 10 ds/s
            let stages = (chunkIdx == 0) ? [.awake, .light, .deep, .deep] : chunkPattern
            expectedStages.append(contentsOf: stages)
            let packet = generator.generateSleepPhasePacket(timestampDeciseconds: chunkTs, stages: stages)
            eventContinuation.yield(RingEvent.from(packet: packet))
        }
        // Do NOT finish the stream yet — verify idle debounce flushes and emits SyncCompletionEvent!

        let completion = await completionTask.value
        #expect(completion != nil)
        #expect(completion?.eventsProcessed == 11)
        #expect(completion?.evaluationDate != nil)

        let episode = try await dbService.fetchLatestSleepEpisode()
        #expect(episode?.sleepStages == expectedStages)
        #expect(episode?.durationSeconds == 40 * 300)

        eventContinuation.finish()
        await coordinator.stopSync()
    }

    // MARK: - DailyEvaluationEngine: AI Isolation, Thermal EMA & Nap Guard

    @Test("DailyEvaluationEngine never copies yesterday's AI synthesis onto today, preserves today's synthesis, and updates rolling temperatureBaseline EMA")
    func testDailyEvaluationAIIsolationAndThermalEMA() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let engine = DailyEvaluationEngine(database: dbService)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Day 1: 2026-09-15 (mean nocturnal skin temp = 33.40 C)
        let day1Start = Self.utcTimestampMs(year: 2026, month: 9, day: 15, hour: 0)
        let day1End = Self.utcTimestampMs(year: 2026, month: 9, day: 15, hour: 7)
        try await dbService.saveBiometricSamples([
            BiometricSampleRecord(timestamp: day1Start + 300_000, heartRateBpm: 50.0, rmssdMs: 70.0, motionIntensity: 0.0, ppgSignalQuality: 1.0)
        ])
        try await dbService.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: day1Start + 300_000, rawCelsius: 33.40, baselineOffsetCelsius: 0.40)
        ])
        let day1Episode = SleepEpisodeRecord(
            sessionId: "sleep_day1",
            startTime: day1Start,
            endTime: day1End,
            durationSeconds: 25_200,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 0,
            averageHeartRate: 0,
            averageRmssd: 0,
            temperatureDeviation: 0,
            sleepStages: [.light, .deep, .rem]
        )

        let (day1EvalOpt, day1Updated) = try await engine.evaluateSleepSession(day1Episode, timeZone: utc)
        let day1Eval = try #require(day1EvalOpt)
        #expect(day1Eval.evaluationDate == "2026-09-15")
        #expect(day1Eval.temperatureBaseline == 33.40)
        #expect(day1Updated.temperatureDeviation == 0.0) // First night establishes baseline -> 0.0 deviation!
        #expect(day1Updated.sleepStages == [.light, .deep, .rem]) // Preserved!

        // Attach AI coaching markdown to Day 1
        let day1WithAI = DailyEvaluationRecord(
            evaluationDate: day1Eval.evaluationDate,
            readinessScore: day1Eval.readinessScore,
            sleepScore: day1Eval.sleepScore,
            rhrBaseline: day1Eval.rhrBaseline,
            hrvBaseline: day1Eval.hrvBaseline,
            temperatureBaseline: day1Eval.temperatureBaseline,
            aiSynthesisMarkdown: "Yesterday's Day 1 AI summary — must NEVER appear on Day 2!",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: day1Eval.generatedAt
        )
        try await dbService.saveDailyEvaluation(day1WithAI)

        // Day 2: 2026-09-16 (mean nocturnal skin temp = 34.00 C -> +0.60 C above Day 1 baseline 33.40 C)
        let day2Start = Self.utcTimestampMs(year: 2026, month: 9, day: 16, hour: 0)
        let day2End = Self.utcTimestampMs(year: 2026, month: 9, day: 16, hour: 7)
        try await dbService.saveBiometricSamples([
            BiometricSampleRecord(timestamp: day2Start + 300_000, heartRateBpm: 52.0, rmssdMs: 65.0, motionIntensity: 0.0, ppgSignalQuality: 1.0)
        ])
        try await dbService.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: day2Start + 300_000, rawCelsius: 34.00, baselineOffsetCelsius: 1.00)
        ])
        let day2Episode = SleepEpisodeRecord(
            sessionId: "sleep_day2",
            startTime: day2Start,
            endTime: day2End,
            durationSeconds: 25_200,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 0,
            averageHeartRate: 0,
            averageRmssd: 0,
            temperatureDeviation: 0
        )

        let (day2EvalOpt, day2Updated) = try await engine.evaluateSleepSession(day2Episode, timeZone: utc)
        let day2Eval = try #require(day2EvalOpt)
        #expect(day2Eval.evaluationDate == "2026-09-16")
        // Yesterday's AI text MUST NOT be copied onto Day 2
        #expect(day2Eval.aiSynthesisMarkdown == nil)
        #expect(day2Eval.aiModelTag == nil)
        // Deviation must reflect genuine +0.60 C delta against Day 1's 33.40 C baseline
        #expect(abs(day2Updated.temperatureDeviation - 0.60) < 0.01)
        // Rolling 14-day EMA: alpha = 2/15 => 33.40 + (2/15)*0.60 = 33.48
        let expectedEma = SignalProcessor.updateExponentialMovingAverage(currentBaseline: 33.40, newDailyValue: 34.00, windowDays: 14.0)
        #expect(day2Eval.temperatureBaseline != nil)
        #expect(abs(day2Eval.temperatureBaseline! - expectedEma) < 0.0001)

        // Now save Day 2's OWN AI synthesis and re-evaluate Day 2 -> Day 2's AI synthesis MUST be preserved!
        let day2WithAI = DailyEvaluationRecord(
            evaluationDate: day2Eval.evaluationDate,
            readinessScore: day2Eval.readinessScore,
            sleepScore: day2Eval.sleepScore,
            rhrBaseline: day2Eval.rhrBaseline,
            hrvBaseline: day2Eval.hrvBaseline,
            temperatureBaseline: day2Eval.temperatureBaseline,
            aiSynthesisMarkdown: "Today's Day 2 AI summary — must be preserved on re-eval!",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: day2Eval.generatedAt
        )
        try await dbService.saveDailyEvaluation(day2WithAI)

        let (day2ReEvalOpt, _) = try await engine.evaluateSleepSession(day2Episode, timeZone: utc)
        let day2ReEval = try #require(day2ReEvalOpt)
        #expect(day2ReEval.aiSynthesisMarkdown == "Today's Day 2 AI summary — must be preserved on re-eval!")
        #expect(day2ReEval.aiModelTag == "simulated-mock-v0.1")
    }

    @Test("DailyEvaluationEngine guards primary night evaluation from being overwritten by a shorter daytime nap")
    func testDailyEvaluationNapGuard() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let engine = DailyEvaluationEngine(database: dbService)
        let utc = TimeZone(secondsFromGMT: 0)!

        // 7-hour primary night sleep waking at 07:00 UTC
        let nightStart = Self.utcTimestampMs(year: 2026, month: 9, day: 20, hour: 0)
        let nightEnd = Self.utcTimestampMs(year: 2026, month: 9, day: 20, hour: 7)
        let primarySleep = SleepEpisodeRecord(
            sessionId: "sleep_primary_20",
            startTime: nightStart,
            endTime: nightEnd,
            durationSeconds: 25_200,
            efficiencyRatio: 0.94,
            deepSleepSeconds: 6000,
            remSleepSeconds: 6000,
            lightSleepSeconds: 11_700,
            awakeSeconds: 1500,
            lowestHeartRate: 48,
            averageHeartRate: 51.0,
            averageRmssd: 72.0,
            temperatureDeviation: 0.0
        )

        let (primaryEvalOpt, _) = try await engine.evaluateSleepSession(primarySleep, timeZone: utc)
        let primaryEval = try #require(primaryEvalOpt)
        #expect(primaryEval.sleepScore >= 90)

        // 45-minute afternoon nap waking at 15:00 UTC on the same date
        let napStart = Self.utcTimestampMs(year: 2026, month: 9, day: 20, hour: 14, minute: 15)
        let napEnd = Self.utcTimestampMs(year: 2026, month: 9, day: 20, hour: 15, minute: 0)
        let nap = SleepEpisodeRecord(
            sessionId: "sleep_nap_20",
            startTime: napStart,
            endTime: napEnd,
            durationSeconds: 2_700,
            efficiencyRatio: 0.80,
            deepSleepSeconds: 0,
            remSleepSeconds: 0,
            lightSleepSeconds: 2_160,
            awakeSeconds: 540,
            lowestHeartRate: 60,
            averageHeartRate: 64.0,
            averageRmssd: 40.0,
            temperatureDeviation: 0.2
        )

        let (afterNapEvalOpt, _) = try await engine.evaluateSleepSession(nap, timeZone: utc)
        let afterNapEval = try #require(afterNapEvalOpt)

        // Primary evaluation must NOT be overwritten by the short nap's low sleep score!
        #expect(afterNapEval.sleepScore == primaryEval.sleepScore)
        #expect(afterNapEval.readinessScore == primaryEval.readinessScore)

        let persistedEval = try await dbService.fetchDailyEvaluation(for: "2026-09-20")
        #expect(persistedEval?.sleepScore == primaryEval.sleepScore)

        // The nap record itself IS still persisted in sleep_episodes
        let persistedNap = try await dbService.fetchSleepEpisode(sessionId: "sleep_nap_20")
        #expect(persistedNap != nil)
    }

    // MARK: - Daytime 0x80 IBI Ingestion, DatabaseStats.temperatureCount & Gen 3 Raw Tag Labels

    @Test("Real captured 0x80 green_ibi_quality payload ingests into biometric_samples via batch and streaming sync and fires syncCompletions")
    func testGreenIBI0x80IngestionBatchAndStreaming() async throws {
        // Real captured Oura Gen 3 0x80 payload body: IBIs = [854, 829, 871, 879, 916, 877, 890] ms, quality = [1, 1, 1, 1, 1, 1, 1]
        let capturedIBIBody = Data([0x6a, 0x0e, 0x67, 0x0d, 0x6c, 0x0f, 0x6d, 0x0f, 0x72, 0x0c, 0x6d, 0x0d, 0x6f, 0x0a])
        let ringTs: UInt32 = 500_000
        let anchorUnix = UInt32(Self.utcTimestampMs(year: 2026, month: 12, day: 18, hour: 10) / 1000)

        var rawPacketPayload = Data(count: 4)
        rawPacketPayload.withUnsafeMutableBytes { ptr in
            ptr.storeBytes(of: ringTs.littleEndian, as: UInt32.self)
        }
        rawPacketPayload.append(capturedIBIBody)

        let ibiEvent = RingEvent.from(packet: Packet(tag: 0x80, payload: rawPacketPayload))
        #expect(ibiEvent.tag == 0x80)
        if case .interBeatIntervals(let ibis, let qualities) = ibiEvent.payload {
            #expect(ibis == [854, 829, 871, 879, 916, 877, 890])
            #expect(qualities == [1, 1, 1, 1, 1, 1, 1])
        } else {
            Issue.record("Expected .interBeatIntervals payload for 0x80 packet")
        }

        let timeSyncEvent = RingEvent(
            tag: 0x42,
            name: "time_sync",
            timestampDeciseconds: ringTs,
            rawBody: Data(count: 4),
            payload: .timeSync(unixSeconds: anchorUnix)
        )

        // 1. Batch ingestion (processEvents)
        let batchDb = try DatabaseService(inMemory: true)
        let batchCoord = SyncCoordinator(database: batchDb)

        let batchCompletionTask = Task<SyncCompletionEvent?, Never> {
            for await event in batchCoord.syncCompletions {
                return event
            }
            return nil
        }

        try await batchCoord.processEvents([timeSyncEvent, ibiEvent])
        let batchCompletion = await batchCompletionTask.value
        #expect(batchCompletion != nil)
        #expect(batchCompletion?.eventsProcessed == 2)

        let batchSamples = try await batchDb.fetchBiometrics(from: 0, to: Int64.max)
        #expect(batchSamples.count == 1)
        #expect(batchSamples[0].timestamp == Int64(anchorUnix) * 1000)
        #expect(batchSamples[0].heartRateBpm == 68.7) // 60_000 / (6116 / 7) = 68.67 -> 68.7 bpm
        #expect(batchSamples[0].rmssdMs == 30.3)      // sqrt(5512 / 6) = 30.31 -> 30.3 ms
        #expect(abs(batchSamples[0].ppgSignalQuality - (1.0 / 3.0)) < 0.001)
        #expect(batchSamples[0].motionIntensity == 0.0)

        // 2. Streaming ingestion (startSync) — must emit syncCompletions even with NO sleep episode
        let streamDb = try DatabaseService(inMemory: true)
        let streamCoord = SyncCoordinator(
            database: streamDb,
            streamFlushDebounceNanoseconds: 60_000_000
        )

        let (eventStream, eventContinuation) = AsyncStream.makeStream(of: RingEvent.self)
        await streamCoord.startSync(from: eventStream)

        let streamCompletionTask = Task<SyncCompletionEvent?, Never> {
            for await event in streamCoord.syncCompletions {
                return event
            }
            return nil
        }

        eventContinuation.yield(timeSyncEvent)
        eventContinuation.yield(ibiEvent)

        let streamCompletion = await streamCompletionTask.value
        #expect(streamCompletion != nil)
        #expect(streamCompletion?.eventsProcessed == 2)
        #expect(streamCompletion?.evaluationDate == nil)

        let streamSamples = try await streamDb.fetchBiometrics(from: 0, to: Int64.max)
        #expect(streamSamples.count == 1)
        #expect(streamSamples[0].heartRateBpm == 68.7)
        #expect(streamSamples[0].rmssdMs == 30.3)
        #expect(abs(streamSamples[0].ppgSignalQuality - (1.0 / 3.0)) < 0.001)

        eventContinuation.finish()
        await streamCoord.stopSync()
    }

    @Test("0x80 IBI outlier filtering does not create false adjacent diffs across dropped beats")
    func testGreenIBIOutlierFilteringAdjacency() async throws {
        // Case A: Only a dropped outlier separates two valid beats -> 0 adjacent valid pairs -> rmssdMs = 0.0
        let sampleSeparated = SyncCoordinator.makeBiometricSampleFromIBI(
            baseTimestampMs: 1_000_000,
            ibiMs: [800, 150, 1000],
            quality: [3, 0, 3]
        )
        #expect(sampleSeparated != nil)
        #expect(sampleSeparated?.heartRateBpm == 66.7) // 60_000 / 900 = 66.67 -> 66.7
        #expect(sampleSeparated?.rmssdMs == 0.0)       // Must NOT diff 1000 - 800 across dropped 150!
        #expect(sampleSeparated?.ppgSignalQuality == 1.0)

        // Case B: Two valid adjacent pairs separated by an outlier (>2000 ms)
        // Valid pairs: (800, 820) diff=20 (sq=400), (900, 930) diff=30 (sq=900)
        // Must NOT include (820, 900) diff=80!
        // Expected rMSSD = sqrt((400 + 900) / 2) = sqrt(650) = 25.495 -> 25.5 ms
        let sampleWithGap = SyncCoordinator.makeBiometricSampleFromIBI(
            baseTimestampMs: 2_000_000,
            ibiMs: [800, 820, 2500, 900, 930],
            quality: []
        )
        #expect(sampleWithGap != nil)
        #expect(sampleWithGap?.rmssdMs == 25.5)
        #expect(sampleWithGap?.ppgSignalQuality == 1.0) // Empty quality defaults to 1.0

        // Case C: All outliers -> returns nil (nothing persisted)
        let dbService = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: dbService)
        let allOutlierEvent = RingEvent(
            tag: 0x80,
            name: "green_ibi_quality",
            timestampDeciseconds: 100_000,
            rawBody: Data(),
            payload: .interBeatIntervals(ibiMs: [0, 250, 2001, 4000], quality: [0, 0, 0, 0])
        )
        try await coordinator.processEvents([allOutlierEvent])
        let samples = try await dbService.fetchBiometrics(from: 0, to: Int64.max)
        #expect(samples.isEmpty)
    }

    @Test("fetchDatabaseStats accurately reports temperatureCount for 0x46 temperature events")
    func testDatabaseStatsTemperatureCount() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: dbService)

        let initialStats = try await dbService.fetchDatabaseStats()
        #expect(initialStats.temperatureCount == 0)
        #expect(initialStats.biometricCount == 0)

        let anchorUnix = UInt32(Self.utcTimestampMs(year: 2026, month: 12, day: 18, hour: 11) / 1000)
        let timeSync = RingEvent(
            tag: 0x42,
            name: "time_sync",
            timestampDeciseconds: 600_000,
            rawBody: Data(count: 4),
            payload: .timeSync(unixSeconds: anchorUnix)
        )

        // Encode 3 temperatures (33.50 C, 33.75 C, 34.00 C) as Int16 LE centi-Celsius in a 0x46 packet
        var tempPayload = Data(count: 4)
        tempPayload.withUnsafeMutableBytes { ptr in
            ptr.storeBytes(of: UInt32(600_000).littleEndian, as: UInt32.self)
        }
        for centi: Int16 in [3350, 3375, 3400] {
            var le = centi.littleEndian
            withUnsafeBytes(of: &le) { tempPayload.append(contentsOf: $0) }
        }
        let tempEvent = RingEvent.from(packet: Packet(tag: 0x46, payload: tempPayload))

        try await coordinator.processEvents([timeSync, tempEvent])

        let stats = try await dbService.fetchDatabaseStats()
        #expect(stats.temperatureCount == 3)
        #expect(stats.biometricCount == 0)
    }

    @Test("RawTagSummary.tagMetadata labels real Gen 3 debug and BLE raw tags")
    func testGen3RawTagMetadataLabels() {
        let expected: [(UInt8, String)] = [
            (0x43, "debug_log (raw)"),
            (0x45, "debug_state (raw)"),
            (0x5B, "ble_connection (raw)"),
            (0x61, "debug_data (raw)")
        ]

        for (tag, expectedName) in expected {
            let meta = RawTagSummary.tagMetadata(for: tag)
            #expect(meta.name == expectedName)
            #expect(meta.isRecognized == false)
        }
    }

    @Test("SyncCoordinator micro-batched streaming flushes full 190-event stream in 64-event chunks and flushes tail on stream close")
    func testSyncCoordinatorMicroBatchedStreamingFullNight() async throws {
        let dbService = try DatabaseService(inMemory: true)
        // Use a long debounce (5s) so chunk flushes (64 + 64) prove threshold-triggered flushing
        // and the final 62-event tail proves immediate flush on stream close without waiting for debounce.
        let coordinator = SyncCoordinator(
            database: dbService,
            streamFlushDebounceNanoseconds: 5_000_000_000,
            streamBatchSize: 64
        )

        let generator = MockDataGenerator()
        let fullNightBytes = generator.generateFullNightStream()
        let reassembler = PacketReassemblyEngine()
        let events = await reassembler.ingestAndExtractEvents(fullNightBytes)
        #expect(events.count == 190)

        let (eventStream, eventContinuation) = AsyncStream.makeStream(of: RingEvent.self)
        await coordinator.startSync(from: eventStream)

        // Collect all 3 expected micro-batch completion events (64 + 64 + 62 = 190)
        let completionsTask = Task<[SyncCompletionEvent], Never> {
            var collected: [SyncCompletionEvent] = []
            for await completion in coordinator.syncCompletions {
                collected.append(completion)
                let totalProcessed = collected.reduce(0) { $0 + $1.eventsProcessed }
                if totalProcessed >= 190 {
                    break
                }
            }
            return collected
        }

        for event in events {
            eventContinuation.yield(event)
        }
        eventContinuation.finish()

        let completions = await completionsTask.value
        #expect(completions.count == 3)
        #expect(completions.map(\.eventsProcessed) == [64, 64, 62])
        #expect(completions.last?.evaluationDate != nil)

        // Verify 100% of events persisted across all 5 tables
        let rawEvents = try await dbService.fetchRecentRawEvents(limit: 250)
        let biometrics = try await dbService.fetchBiometrics(from: 0, to: Int64.max)
        let temps = try await dbService.fetchTemperature(from: 0, to: Int64.max)
        let episode = try await dbService.fetchLatestSleepEpisode()
        let stats = try await dbService.fetchDatabaseStats()

        #expect(rawEvents.count == 190)
        #expect(biometrics.count == 84)
        #expect(temps.count == 84)
        #expect(stats.biometricCount == 84)
        #expect(stats.temperatureCount == 84)
        #expect(stats.sleepCount == 1)
        #expect(stats.evalCount == 1)

        // Verify 0x42 anchor persisted across all 3 micro-batches & sleep stages consolidated losslessly
        #expect(episode != nil)
        let expectedStages = generator.generateRealisticNightSleepStages()
        #expect(episode?.sleepStages == expectedStages)
        #expect(episode?.durationSeconds == 84 * 300)
        let currentYear = Calendar.current.component(.year, from: Date())
        let episodeYear = Calendar.current.component(.year, from: Date(timeIntervalSince1970: Double(episode!.endTime) / 1000.0))
        #expect(episodeYear == currentYear)

        let evalDate = DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: episode!.endTime)
        let evaluation = try await dbService.fetchDailyEvaluation(for: evalDate)
        #expect(evaluation != nil)
        #expect(evaluation?.temperatureBaseline != nil)
        #expect(evaluation!.temperatureBaseline! > 33.0)

        let processedCount = await coordinator.eventsProcessedCount
        #expect(processedCount == 190)

        await coordinator.stopSync()
    }

    @Test("SyncCoordinator stopSync flushes buffered streaming events before returning")
    func testSyncCoordinatorStopSyncFlushesPendingBuffer() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(
            database: dbService,
            streamFlushDebounceNanoseconds: 10_000_000_000, // 10s so idle timer will NOT fire
            streamBatchSize: 64
        )

        let (eventStream, eventContinuation) = AsyncStream.makeStream(of: RingEvent.self)
        await coordinator.startSync(from: eventStream)

        let anchorUnix = UInt32(Self.utcTimestampMs(year: 2026, month: 12, day: 18, hour: 12) / 1000)
        let tsEvent = RingEvent(
            tag: 0x42,
            name: "time_sync",
            timestampDeciseconds: 700_000,
            rawBody: Data(count: 4),
            payload: .timeSync(unixSeconds: anchorUnix)
        )
        let ibiEvent = RingEvent(
            tag: 0x80,
            name: "green_ibi_quality",
            timestampDeciseconds: 700_000,
            rawBody: Data([0x6a, 0x0e, 0x67, 0x0d]),
            payload: .interBeatIntervals(ibiMs: [854, 829], quality: [1, 1])
        )

        eventContinuation.yield(tsEvent)
        eventContinuation.yield(ibiEvent)

        // Allow syncTask to pull both events into pendingStreamEvents without closing the stream
        try await Task.sleep(nanoseconds: 50_000_000)

        // stopSync() must flush the buffered events immediately before returning
        await coordinator.stopSync()
        eventContinuation.finish()

        let stats = try await dbService.fetchDatabaseStats()
        #expect(stats.biometricCount == 1)
        let processedCount = await coordinator.eventsProcessedCount
        #expect(processedCount == 2)
    }

    // MARK: - Phase A Hardening: Minimum Primary Sleep Guard & Missing-Vitals EMA Protection

    @Test("DailyEvaluationEngine skips DailyEvaluationRecord and EMA updates for <3h daytime nap synced before primary sleep")
    func testDailyEvaluationNapBeforePrimarySleepSkipped() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let engine = DailyEvaluationEngine(database: dbService)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Day 1 (2026-09-21): Establish clean primary sleep baselines (RHR=50, HRV=70, Temp=33.50 C)
        let day1Start = Self.utcTimestampMs(year: 2026, month: 9, day: 21, hour: 0)
        let day1End = Self.utcTimestampMs(year: 2026, month: 9, day: 21, hour: 7)
        try await dbService.saveBiometricSamples([
            BiometricSampleRecord(timestamp: day1Start + 300_000, heartRateBpm: 50.0, rmssdMs: 70.0, motionIntensity: 0.0, ppgSignalQuality: 1.0)
        ])
        try await dbService.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: day1Start + 300_000, rawCelsius: 33.50, baselineOffsetCelsius: 0.50)
        ])
        let day1Episode = SleepEpisodeRecord(
            sessionId: "sleep_day1_21",
            startTime: day1Start,
            endTime: day1End,
            durationSeconds: 25_200,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 0,
            averageHeartRate: 0,
            averageRmssd: 0,
            temperatureDeviation: 0
        )
        let (day1EvalOpt, _) = try await engine.evaluateSleepSession(day1Episode, timeZone: utc)
        let day1Eval = try #require(day1EvalOpt)
        #expect(day1Eval.rhrBaseline == 50.0)
        #expect(day1Eval.hrvBaseline == 70.0)
        #expect(day1Eval.temperatureBaseline == 33.50)

        // Day 2 (2026-09-22): 45-minute nap (2,700s < 3h) synced BEFORE any primary sleep, with noisy daytime vitals
        let napStart = Self.utcTimestampMs(year: 2026, month: 9, day: 22, hour: 13, minute: 0)
        let napEnd = Self.utcTimestampMs(year: 2026, month: 9, day: 22, hour: 13, minute: 45)
        try await dbService.saveBiometricSamples([
            BiometricSampleRecord(timestamp: napStart + 300_000, heartRateBpm: 72.0, rmssdMs: 28.0, motionIntensity: 0.0, ppgSignalQuality: 1.0)
        ])
        try await dbService.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: napStart + 300_000, rawCelsius: 35.00, baselineOffsetCelsius: 2.00)
        ])
        let napEpisode = SleepEpisodeRecord(
            sessionId: "sleep_nap_22",
            startTime: napStart,
            endTime: napEnd,
            durationSeconds: 2_700,
            efficiencyRatio: 0.80,
            deepSleepSeconds: 0,
            remSleepSeconds: 0,
            lightSleepSeconds: 2_160,
            awakeSeconds: 540,
            lowestHeartRate: 0,
            averageHeartRate: 0,
            averageRmssd: 0,
            temperatureDeviation: 0
        )

        let (napEval, updatedNap) = try await engine.evaluateSleepSession(napEpisode, timeZone: utc)
        // Nap must NOT create a DailyEvaluationRecord
        #expect(napEval == nil)
        #expect(try await dbService.fetchDailyEvaluation(for: "2026-09-22") == nil)
        // Nap's own correlated vitals ARE persisted on sleep_episodes
        #expect(updatedNap.lowestHeartRate == 72)
        #expect(updatedNap.averageRmssd == 28.0)
        #expect(abs(updatedNap.temperatureDeviation - 1.50) < 0.01)
        let persistedNap = try await dbService.fetchSleepEpisode(sessionId: "sleep_nap_22")
        #expect(persistedNap?.lowestHeartRate == 72)

        // Now sync Day 2's actual 7-hour primary sleep (25,200s >= 3h) -> must create DailyEvaluationRecord using Day 1's untainted baselines
        let night2Start = Self.utcTimestampMs(year: 2026, month: 9, day: 22, hour: 0)
        let night2End = Self.utcTimestampMs(year: 2026, month: 9, day: 22, hour: 7)
        try await dbService.saveBiometricSamples([
            BiometricSampleRecord(timestamp: night2Start + 300_000, heartRateBpm: 52.0, rmssdMs: 68.0, motionIntensity: 0.0, ppgSignalQuality: 1.0)
        ])
        try await dbService.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: night2Start + 300_000, rawCelsius: 33.50, baselineOffsetCelsius: 0.50)
        ])
        let primary2Episode = SleepEpisodeRecord(
            sessionId: "sleep_primary_22",
            startTime: night2Start,
            endTime: night2End,
            durationSeconds: 25_200,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 0,
            averageHeartRate: 0,
            averageRmssd: 0,
            temperatureDeviation: 0
        )

        let (day2EvalOpt, _) = try await engine.evaluateSleepSession(primary2Episode, timeZone: utc)
        let day2Eval = try #require(day2EvalOpt)
        #expect(day2Eval.evaluationDate == "2026-09-22")
        let expectedRhr = SignalProcessor.updateExponentialMovingAverage(currentBaseline: 50.0, newDailyValue: 52.0, windowDays: 14.0)
        let expectedHrv = SignalProcessor.updateExponentialMovingAverage(currentBaseline: 70.0, newDailyValue: 68.0, windowDays: 14.0)
        #expect(abs(day2Eval.rhrBaseline - expectedRhr) < 0.0001)
        #expect(abs(day2Eval.hrvBaseline - expectedHrv) < 0.0001)
        #expect(day2Eval.temperatureBaseline == 33.50)
    }

    @Test("DailyEvaluationEngine carries forward prior 14-day EMA baselines unchanged when nocturnal biometrics/temps are empty")
    func testDailyEvaluationEmptyBiometricsPreservesPriorBaselines() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let engine = DailyEvaluationEngine(database: dbService)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Case A: First-ever night with zero temps must NOT synthesize fake 33.0 temperatureBaseline
        let day0Start = Self.utcTimestampMs(year: 2026, month: 9, day: 24, hour: 0)
        let day0End = Self.utcTimestampMs(year: 2026, month: 9, day: 24, hour: 7)
        let day0Episode = SleepEpisodeRecord(
            sessionId: "sleep_day0_no_vitals",
            startTime: day0Start,
            endTime: day0End,
            durationSeconds: 25_200,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 0,
            averageHeartRate: 0,
            averageRmssd: 0,
            temperatureDeviation: 0
        )
        let (day0EvalOpt, _) = try await engine.evaluateSleepSession(day0Episode, timeZone: utc)
        let day0Eval = try #require(day0EvalOpt)
        #expect(day0Eval.temperatureBaseline == nil)

        // Case B: Day 1 establishes real baselines (RHR=49, HRV=74, Temp=33.62 C)
        let day1Start = Self.utcTimestampMs(year: 2026, month: 9, day: 25, hour: 0)
        let day1End = Self.utcTimestampMs(year: 2026, month: 9, day: 25, hour: 7)
        try await dbService.saveBiometricSamples([
            BiometricSampleRecord(timestamp: day1Start + 300_000, heartRateBpm: 49.0, rmssdMs: 74.0, motionIntensity: 0.0, ppgSignalQuality: 1.0)
        ])
        try await dbService.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: day1Start + 300_000, rawCelsius: 33.62, baselineOffsetCelsius: 0.62)
        ])
        let day1Episode = SleepEpisodeRecord(
            sessionId: "sleep_day1_real",
            startTime: day1Start,
            endTime: day1End,
            durationSeconds: 25_200,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 0,
            averageHeartRate: 0,
            averageRmssd: 0,
            temperatureDeviation: 0
        )
        let (day1EvalOpt, _) = try await engine.evaluateSleepSession(day1Episode, timeZone: utc)
        let day1Eval = try #require(day1EvalOpt)
        let day1RhrBase = day1Eval.rhrBaseline
        let day1HrvBase = day1Eval.hrvBaseline
        let day1TempBase = try #require(day1Eval.temperatureBaseline)
        #expect(abs(day1TempBase - 33.62) < 0.0001)

        // Day 2: Primary sleep episode arrives with ZERO nocturnal biometrics and ZERO temperatures in DB
        let day2Start = Self.utcTimestampMs(year: 2026, month: 9, day: 26, hour: 0)
        let day2End = Self.utcTimestampMs(year: 2026, month: 9, day: 26, hour: 7)
        let day2Episode = SleepEpisodeRecord(
            sessionId: "sleep_day2_empty_vitals",
            startTime: day2Start,
            endTime: day2End,
            durationSeconds: 25_200,
            efficiencyRatio: 0.91,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 0,
            averageHeartRate: 0,
            averageRmssd: 0,
            temperatureDeviation: 0
        )
        let (day2EvalOpt, _) = try await engine.evaluateSleepSession(day2Episode, timeZone: utc)
        let day2Eval = try #require(day2EvalOpt)

        // All three 14-day baselines MUST carry forward unchanged (never pulled toward 60.0 / 45.0 / 33.0!)
        #expect(day2Eval.rhrBaseline == day1RhrBase)
        #expect(day2Eval.hrvBaseline == day1HrvBase)
        #expect(day2Eval.temperatureBaseline == day1TempBase)
    }
}
