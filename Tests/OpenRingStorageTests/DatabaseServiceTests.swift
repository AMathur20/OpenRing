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
        #expect(dbLogs.contains { $0.message.contains("v3_storage_hardening") })
        #expect(dbLogs.contains { $0.message.contains("v4_dec024_scoring_v2") })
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
            RawIngestionRecord(receivedTimestamp: 5_000, packetType: 0x6F, sequenceId: 4, framePayload: longPayload),
            RawIngestionRecord(receivedTimestamp: 6_000, packetType: 0x43, sequenceId: 5, framePayload: Data([0xDE, 0xAD]))
        ]
        try await dbService.saveRawPackets(records)

        let summaries = try await dbService.fetchRawTagSummaries()
        #expect(summaries.count == 5)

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
        #expect(ibiSummary?.isRecognized == true)
        #expect(ibiSummary?.tagName == "ibi_event")
        #expect(ibiSummary?.latestHexPreview == "aa bb cc")

        let spo2Summary = summaries.first { $0.tag == 0x6F }
        #expect(spo2Summary?.isRecognized == true)
        #expect(spo2Summary?.tagName == "spo2_event")
        #expect(spo2Summary?.latestHexPreview.contains("… (40B)") == true)

        let debugSummary = summaries.first { $0.tag == 0x43 }
        #expect(debugSummary?.isRecognized == true)
        #expect(debugSummary?.tagName == "debug_log")

        let recent = try await dbService.fetchRecentRawEvents(limit: 3)
        #expect(recent.count == 3)
        #expect(recent[0].packetType == 0x43)
        #expect(recent[0].receivedTimestampMs == 6_000)
        #expect(recent[1].packetType == 0x6F)
        #expect(recent[2].packetType == 0x44)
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
        #expect(primaryEval.sleepScore >= 80)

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

    @Test("RawTagSummary.tagMetadata labels real Gen 3 debug (recognized in v0.9) and remaining BLE raw tags")
    func testGen3RawTagMetadataLabels() {
        let recognizedDebug: [(UInt8, String)] = [
            (0x43, "debug_log"),
            (0x45, "debug_state"),
            (0x61, "debug_data")
        ]
        for (tag, expectedName) in recognizedDebug {
            let meta = RawTagSummary.tagMetadata(for: tag)
            #expect(meta.name == expectedName)
            #expect(meta.isRecognized == true)
        }

        let bleMeta = RawTagSummary.tagMetadata(for: 0x5B)
        #expect(bleMeta.name == "ble_connection (raw)")
        #expect(bleMeta.isRecognized == false)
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

    // MARK: - Phase B: Storage Hardening, Benchmarks, Multi-Night Seeding, Cascade Recompute & Daytime Summary

    @Test("On-disk DatabaseService configures WAL journal mode and applies v3_storage_hardening index cleanup")
    func testOnDiskWALPragmaAndV3Indexes() async throws {
        let tempDir = FileManager.default.temporaryDirectory
        let dbPath = tempDir.appendingPathComponent("openring-wal-v3-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: "\(dbPath)-wal")
            try? FileManager.default.removeItem(atPath: "\(dbPath)-shm")
        }

        let dbService = try DatabaseService(customPath: dbPath)
        let actualPath = await dbService.databasePath
        #expect(actualPath == dbPath)
        #expect(FileManager.default.fileExists(atPath: dbPath))
        try await dbService.checkpointWAL()

        // Inspect SQLite PRAGMA journal_mode and sqlite_master indexes directly
        var rawDb: OpaquePointer?
        #expect(sqlite3_open_v2(dbPath, &rawDb, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close_v2(rawDb) }

        var pragmaStmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(rawDb, "PRAGMA journal_mode;", -1, &pragmaStmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(pragmaStmt) }
        #expect(sqlite3_step(pragmaStmt) == SQLITE_ROW)
        let journalMode = sqlite3_column_text(pragmaStmt, 0).map { String(cString: $0).lowercased() }
        #expect(journalMode == "wal")

        var idxStmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(rawDb, "SELECT name FROM sqlite_master WHERE type = 'index';", -1, &idxStmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(idxStmt) }
        var indexNames: Set<String> = []
        while sqlite3_step(idxStmt) == SQLITE_ROW {
            if let ptr = sqlite3_column_text(idxStmt, 0) {
                indexNames.insert(String(cString: ptr))
            }
        }
        #expect(!indexNames.contains("idx_samples_timestamp"))
        #expect(!indexNames.contains("idx_temp_timestamp"))
        #expect(indexNames.contains("idx_raw_tag_id"))
        #expect(indexNames.contains("idx_raw_dedupe"))
    }

    @Test("INSERT OR REPLACE idempotency updates biometric and temperature records without duplication")
    func testInsertOrReplaceIdempotency() async throws {
        let dbService = try DatabaseService(inMemory: true)

        try await dbService.saveBiometricSamples([
            BiometricSampleRecord(timestamp: 50_000, heartRateBpm: 55.0, rmssdMs: 60.0, motionIntensity: 0.1, ppgSignalQuality: 0.9)
        ])
        try await dbService.saveBiometricSamples([
            BiometricSampleRecord(timestamp: 50_000, heartRateBpm: 52.0, rmssdMs: 65.0, motionIntensity: 0.2, ppgSignalQuality: 0.98)
        ])

        let fetchedBio = try await dbService.fetchBiometrics(from: 40_000, to: 60_000)
        #expect(fetchedBio.count == 1)
        #expect(fetchedBio[0].heartRateBpm == 52.0)
        #expect(fetchedBio[0].rmssdMs == 65.0)

        try await dbService.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: 50_000, rawCelsius: 33.4, baselineOffsetCelsius: 0.4)
        ])
        try await dbService.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: 50_000, rawCelsius: 33.7, baselineOffsetCelsius: 0.7)
        ])
        let fetchedTemp = try await dbService.fetchAllTemperatureRecords()
        #expect(fetchedTemp.count == 1)
        #expect(fetchedTemp[0].rawCelsius == 33.7)
    }

    @Test("Performance Benchmark: 30-day 8,640-sample biometric range query completes under 10 ms")
    func testThirtyDayRangeQueryBenchmark() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let sampleCount = 8_640 // 30 days * 24h * 12 five-minute intervals/hr
        let baseTime: Int64 = 1_700_000_000_000

        var samples: [BiometricSampleRecord] = []
        samples.reserveCapacity(sampleCount)
        for i in 0..<sampleCount {
            samples.append(BiometricSampleRecord(
                timestamp: baseTime + Int64(i * 300_000),
                heartRateBpm: 50.0 + Double(i % 30),
                rmssdMs: 60.0 + Double(i % 40),
                motionIntensity: 0.1,
                ppgSignalQuality: 0.98
            ))
        }
        try await dbService.saveBiometricSamples(samples)

        let start = DispatchTime.now()
        let fetched = try await dbService.fetchBiometrics(
            from: baseTime,
            to: baseTime + Int64(sampleCount * 300_000)
        )
        let end = DispatchTime.now()

        let elapsedMs = Double(end.uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
        #expect(fetched.count == sampleCount)
        #expect(elapsedMs < 10.0)
    }

    @Test("SyncCoordinator multi-night accumulator seeding merges older night without splitting when newer night exists")
    func testMultiNightAccumulatorSeedingDoesNotSplitOlderNight() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: dbService)
        let generator = MockDataGenerator()

        // 1. Persist a NEWER night first (2026-09-12 00:00–07:00 UTC)
        let newerStart = Self.utcTimestampMs(year: 2026, month: 9, day: 12, hour: 0)
        let newerEnd = Self.utcTimestampMs(year: 2026, month: 9, day: 12, hour: 7)
        let newerEpisode = SleepEpisodeRecord(
            sessionId: "sleep_\(newerStart)",
            startTime: newerStart,
            endTime: newerEnd,
            durationSeconds: 25_200,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 50,
            averageHeartRate: 53.0,
            averageRmssd: 65.0,
            temperatureDeviation: 0.0,
            sleepStages: Array(repeating: .light, count: 84)
        )
        try await dbService.saveSleepEpisode(newerEpisode)

        // 2. Sync an OLDER night (2026-09-10 00:00–03:20 UTC, 40 stages) split across TWO separate processEvents batches
        let olderAnchorUnix = UInt32(Self.utcTimestampMs(year: 2026, month: 9, day: 10, hour: 0) / 1000)
        let baseRingDs: UInt32 = 100_000
        let tsEvent = RingEvent.from(packet: generator.generateTimeSyncPacket(timestampDeciseconds: baseRingDs, unixSeconds: olderAnchorUnix))

        var batch1Events: [RingEvent] = [tsEvent]
        var batch2Events: [RingEvent] = []
        var expectedStages: [SleepStage] = []

        for chunkIdx in 0..<10 {
            let chunkDs = baseRingDs + UInt32(chunkIdx) * 12_000
            let stages: [SleepStage] = (chunkIdx < 5) ? [.light, .deep, .deep, .light] : [.light, .rem, .rem, .awake]
            expectedStages.append(contentsOf: stages)
            let event = RingEvent.from(packet: generator.generateSleepPhasePacket(timestampDeciseconds: chunkDs, stages: stages))
            if chunkIdx < 5 {
                batch1Events.append(event)
            } else {
                batch2Events.append(event)
            }
        }

        try await coordinator.processEvents(batch1Events)
        try await coordinator.processEvents(batch2Events)

        // Must have exactly 2 episodes total (Sept 12 + ONE consolidated Sept 10, NOT two split Sept 10 fragments!)
        let allEpisodes = try await dbService.fetchAllSleepEpisodes()
        #expect(allEpisodes.count == 2)
        #expect(allEpisodes[0].sessionId == newerEpisode.sessionId) // Ordered DESC by endTime

        let olderConsolidated = allEpisodes[1]
        #expect(olderConsolidated.sleepStages == expectedStages)
        #expect(olderConsolidated.durationSeconds == 40 * 300)
    }

    @Test("DailyEvaluationEngine.recomputeEvaluations cascades 14-day EMAs chronologically while preserving AI synthesis")
    func testRecomputeEvaluationsCascadesEMAsAndPreservesAI() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let engine = DailyEvaluationEngine(database: dbService)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Helper to seed a night's biometrics, temperature, and primary sleep episode
        func seedNight(day: Int, hr: Double, rmssd: Double, tempC: Double) async throws -> SleepEpisodeRecord {
            let start = Self.utcTimestampMs(year: 2026, month: 10, day: day, hour: 0)
            let end = Self.utcTimestampMs(year: 2026, month: 10, day: day, hour: 7)
            try await dbService.saveBiometricSamples([
                BiometricSampleRecord(timestamp: start + 300_000, heartRateBpm: hr, rmssdMs: rmssd, motionIntensity: 0.0, ppgSignalQuality: 1.0)
            ])
            try await dbService.saveTemperatureRecords([
                TemperatureTelemetryRecord(timestamp: start + 300_000, rawCelsius: tempC, baselineOffsetCelsius: tempC - 33.0)
            ])
            let episode = SleepEpisodeRecord(
                sessionId: "sleep_oct_\(day)",
                startTime: start,
                endTime: end,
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
            try await dbService.saveSleepEpisode(episode)
            return episode
        }

        // Initially only Day 2 (Oct 2) and Day 3 (Oct 3) exist and get evaluated + receive AI synthesis
        let day2Ep = try await seedNight(day: 2, hr: 56.0, rmssd: 60.0, tempC: 33.80)
        let day3Ep = try await seedNight(day: 3, hr: 58.0, rmssd: 55.0, tempC: 34.00)

        let (initialDay2Opt, _) = try await engine.evaluateSleepSession(day2Ep, timeZone: utc)
        let initialDay2 = try #require(initialDay2Opt)
        try await dbService.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: initialDay2.evaluationDate,
            readinessScore: initialDay2.readinessScore,
            sleepScore: initialDay2.sleepScore,
            rhrBaseline: initialDay2.rhrBaseline,
            hrvBaseline: initialDay2.hrvBaseline,
            temperatureBaseline: initialDay2.temperatureBaseline,
            aiSynthesisMarkdown: "Day 2 preserved coaching summary.",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: initialDay2.generatedAt
        ))

        let (initialDay3Opt, _) = try await engine.evaluateSleepSession(day3Ep, timeZone: utc)
        let initialDay3 = try #require(initialDay3Opt)
        try await dbService.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: initialDay3.evaluationDate,
            readinessScore: initialDay3.readinessScore,
            sleepScore: initialDay3.sleepScore,
            rhrBaseline: initialDay3.rhrBaseline,
            hrvBaseline: initialDay3.hrvBaseline,
            temperatureBaseline: initialDay3.temperatureBaseline,
            aiSynthesisMarkdown: "Day 3 preserved coaching summary.",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: initialDay3.generatedAt
        ))

        // Now backfill Day 1 (Oct 1) with significantly different baseline vitals (RHR=48, HRV=80, Temp=33.20)
        _ = try await seedNight(day: 1, hr: 48.0, rmssd: 80.0, tempC: 33.20)

        // Cascade recompute from 2026-10-01
        let recomputed = try await engine.recomputeEvaluations(from: "2026-10-01", timeZone: utc)
        #expect(recomputed.count == 3)
        #expect(recomputed.map(\.evaluationDate) == ["2026-10-01", "2026-10-02", "2026-10-03"])

        // Verify exact cascading 14-day EMAs across all 3 days
        let expectedRhr2 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: 48.0, newDailyValue: 56.0, windowDays: 14.0)
        let expectedRhr3 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: expectedRhr2, newDailyValue: 58.0, windowDays: 14.0)
        let expectedHrv2 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: 80.0, newDailyValue: 60.0, windowDays: 14.0)
        let expectedHrv3 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: expectedHrv2, newDailyValue: 55.0, windowDays: 14.0)
        let expectedTemp2 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: 33.20, newDailyValue: 33.80, windowDays: 14.0)
        let expectedTemp3 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: expectedTemp2, newDailyValue: 34.00, windowDays: 14.0)

        #expect(recomputed[0].rhrBaseline == 48.0)
        #expect(abs(recomputed[1].rhrBaseline - expectedRhr2) < 0.0001)
        #expect(abs(recomputed[2].rhrBaseline - expectedRhr3) < 0.0001)
        #expect(abs(recomputed[1].hrvBaseline - expectedHrv2) < 0.0001)
        #expect(abs(recomputed[2].hrvBaseline - expectedHrv3) < 0.0001)
        #expect(abs((recomputed[1].temperatureBaseline ?? 0) - expectedTemp2) < 0.0001)
        #expect(abs((recomputed[2].temperatureBaseline ?? 0) - expectedTemp3) < 0.0001)

        // Verify Day 2 & Day 3 AI synthesis survived cascade recomputation untouched
        #expect(recomputed[0].aiSynthesisMarkdown == nil)
        #expect(recomputed[1].aiSynthesisMarkdown == "Day 2 preserved coaching summary.")
        #expect(recomputed[1].aiModelTag == "simulated-mock-v0.1")
        #expect(recomputed[2].aiSynthesisMarkdown == "Day 3 preserved coaching summary.")
        #expect(recomputed[2].aiModelTag == "simulated-mock-v0.1")

        // Verify inclusive ASC range query & unbounded fetchAllDailyEvaluations
        let rangeEvals = try await dbService.fetchDailyEvaluations(from: "2026-10-01", to: "2026-10-02")
        #expect(rangeEvals.map(\.evaluationDate) == ["2026-10-01", "2026-10-02"])
        let allEvals = try await dbService.fetchAllDailyEvaluations()
        #expect(allEvals.map(\.evaluationDate) == ["2026-10-03", "2026-10-02", "2026-10-01"])
    }

    @Test("raw_ingestion_log deduplicates overlapping sync packets, restores monotonic sequenceId across restarts, and prunes old rows")
    func testRawDedupeMonotonicSequenceIdAndPruning() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let coordinator1 = SyncCoordinator(database: dbService)

        let anchorUnix = UInt32(Self.utcTimestampMs(year: 2026, month: 10, day: 18, hour: 8) / 1000)
        let timeSync = RingEvent(
            tag: 0x42,
            name: "time_sync",
            timestampDeciseconds: 200_000,
            rawBody: Data([0x01, 0x02, 0x03, 0x04]),
            payload: .timeSync(unixSeconds: anchorUnix)
        )
        let event1 = RingEvent(
            tag: 0x5D,
            name: "hrv_event",
            timestampDeciseconds: 200_000,
            rawBody: Data([52, 68]),
            payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 52, averageRmssdMs: 68)])
        )
        let event2 = RingEvent(
            tag: 0x5D,
            name: "hrv_event",
            timestampDeciseconds: 203_000,
            rawBody: Data([54, 64]),
            payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 54, averageRmssdMs: 64)])
        )

        // First sync persists 3 unique raw packets (sequenceIds 0, 1, 2)
        try await coordinator1.processEvents([timeSync, event1, event2])
        let stats1 = try await dbService.fetchDatabaseStats()
        #expect(stats1.rawPacketCount == 3)
        #expect(try await dbService.fetchMaxRawSequenceId() == 2)

        // Re-syncing overlapping timeSync + event2 + new event3 via a fresh SyncCoordinator (simulating app restart):
        // - timeSync & event2 must be deduplicated (still 4 rows total, not 6!)
        // - sequenceId must continue monotonically from maxSeq + 1 (= 3), NOT reset to 0!
        let coordinator2 = SyncCoordinator(database: dbService)
        let event3 = RingEvent(
            tag: 0x5D,
            name: "hrv_event",
            timestampDeciseconds: 206_000,
            rawBody: Data([50, 72]),
            payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 50, averageRmssdMs: 72)])
        )
        try await coordinator2.processEvents([timeSync, event2, event3])

        let stats2 = try await dbService.fetchDatabaseStats()
        #expect(stats2.rawPacketCount == 4)
        let newestPackets = try await dbService.fetchRawPackets(limit: 10)
        #expect(newestPackets.count == 4)
        #expect(newestPackets[0].ringTimestampDecisec == 206_000)
        #expect(newestPackets[0].sequenceId >= 3)

        // Insert a 45-day-old raw packet and verify pruneRawPackets(olderThanDays: 30) deletes ONLY the old one
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fortyFiveDaysAgoMs = Int64(now.timeIntervalSince1970 * 1000) - 45 * 86_400_000
        let fiveDaysAgoMs = Int64(now.timeIntervalSince1970 * 1000) - 5 * 86_400_000
        try await dbService.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: fortyFiveDaysAgoMs, packetType: 0x43, sequenceId: 100, framePayload: Data([0xAA]), ringTimestampDecisec: 10),
            RawIngestionRecord(receivedTimestamp: fiveDaysAgoMs, packetType: 0x43, sequenceId: 101, framePayload: Data([0xBB]), ringTimestampDecisec: 20)
        ])
        #expect(try await dbService.fetchDatabaseStats().rawPacketCount == 6)

        let deleted = try await dbService.pruneRawPackets(olderThanDays: 30, now: now)
        #expect(deleted == 1)
        let statsAfterPrune = try await dbService.fetchDatabaseStats()
        #expect(statsAfterPrune.rawPacketCount == 5)
        // Decoded biometric samples remain intact after raw pruning
        #expect(statsAfterPrune.biometricCount == 3)
    }

    @Test("fetchDaytimeBiometricsSummary excludes overnight sleep and daytime naps, summarizing awake vitals")
    func testFetchDaytimeBiometricsSummaryExcludesSleepWindows() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Overnight sleep starting previous evening 2026-10-14 23:00 UTC -> 2026-10-15 07:00 UTC
        let nightStart = Self.utcTimestampMs(year: 2026, month: 10, day: 14, hour: 23)
        let nightEnd = Self.utcTimestampMs(year: 2026, month: 10, day: 15, hour: 7)
        let overnightSleep = SleepEpisodeRecord(
            sessionId: "sleep_night_15",
            startTime: nightStart,
            endTime: nightEnd,
            durationSeconds: 28_800,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 16_200,
            awakeSeconds: 1800,
            lowestHeartRate: 48,
            averageHeartRate: 51.0,
            averageRmssd: 72.0,
            temperatureDeviation: 0.0
        )

        // Afternoon nap on 2026-10-15 14:00 -> 14:45 UTC
        let napStart = Self.utcTimestampMs(year: 2026, month: 10, day: 15, hour: 14, minute: 0)
        let napEnd = Self.utcTimestampMs(year: 2026, month: 10, day: 15, hour: 14, minute: 45)
        let afternoonNap = SleepEpisodeRecord(
            sessionId: "sleep_nap_15",
            startTime: napStart,
            endTime: napEnd,
            durationSeconds: 2_700,
            efficiencyRatio: 0.85,
            deepSleepSeconds: 0,
            remSleepSeconds: 0,
            lightSleepSeconds: 2_400,
            awakeSeconds: 300,
            lowestHeartRate: 56,
            averageHeartRate: 58.0,
            averageRmssd: 50.0,
            temperatureDeviation: 0.0
        )
        try await dbService.saveSleepEpisodes([overnightSleep, afternoonNap])

        // Insert biometrics: 2 inside sleep/nap (must be excluded), 3 during daytime awake hours
        let sleepSampleTs = Self.utcTimestampMs(year: 2026, month: 10, day: 15, hour: 3, minute: 0)
        let morningTs = Self.utcTimestampMs(year: 2026, month: 10, day: 15, hour: 9, minute: 30)
        let napSampleTs = Self.utcTimestampMs(year: 2026, month: 10, day: 15, hour: 14, minute: 20)
        let afternoonTs = Self.utcTimestampMs(year: 2026, month: 10, day: 15, hour: 16, minute: 0)
        let eveningTs = Self.utcTimestampMs(year: 2026, month: 10, day: 15, hour: 19, minute: 15)

        try await dbService.saveBiometricSamples([
            BiometricSampleRecord(timestamp: sleepSampleTs, heartRateBpm: 48.0, rmssdMs: 80.0, motionIntensity: 0.0, ppgSignalQuality: 1.0),
            BiometricSampleRecord(timestamp: morningTs, heartRateBpm: 66.0, rmssdMs: 42.0, motionIntensity: 0.0, ppgSignalQuality: 0.8),
            BiometricSampleRecord(timestamp: napSampleTs, heartRateBpm: 56.0, rmssdMs: 55.0, motionIntensity: 0.0, ppgSignalQuality: 0.9),
            BiometricSampleRecord(timestamp: afternoonTs, heartRateBpm: 78.0, rmssdMs: 30.0, motionIntensity: 0.0, ppgSignalQuality: 0.8),
            BiometricSampleRecord(timestamp: eveningTs, heartRateBpm: 72.0, rmssdMs: 36.0, motionIntensity: 0.0, ppgSignalQuality: 0.9)
        ])

        // Insert temperatures: 1 during sleep (excluded), 2 during daytime
        let eveningTempTs = Self.utcTimestampMs(year: 2026, month: 10, day: 15, hour: 20, minute: 0)
        try await dbService.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: sleepSampleTs, rawCelsius: 33.4, baselineOffsetCelsius: 0.4),
            TemperatureTelemetryRecord(timestamp: morningTs, rawCelsius: 34.1, baselineOffsetCelsius: 1.1),
            TemperatureTelemetryRecord(timestamp: eveningTempTs, rawCelsius: 34.6, baselineOffsetCelsius: 1.6)
        ])

        let summary = try await dbService.fetchDaytimeBiometricsSummary(forDate: "2026-10-15", timeZone: utc)
        #expect(summary.dateString == "2026-10-15")
        #expect(summary.sampleCount == 3)
        #expect(summary.samples.map(\.timestamp) == [morningTs, afternoonTs, eveningTs])
        #expect(summary.latestHeartRateBpm == 72.0)
        #expect(summary.averageHeartRateBpm == 72.0) // (66 + 78 + 72) / 3 = 72.0
        #expect(summary.minHeartRateBpm == 66.0)
        #expect(summary.maxHeartRateBpm == 78.0)
        #expect(summary.averageRmssdMs == 36.0)      // (42 + 30 + 36) / 3 = 36.0
        #expect(summary.temperatureSampleCount == 2)
        #expect(summary.latestTemperatureCelsius == 34.6)
        #expect(summary.latestSampleTimestampMs == eveningTempTs)

        // Empty date returns clean zero/nil summary
        let emptySummary = try await dbService.fetchDaytimeBiometricsSummary(forDate: "2026-10-20", timeZone: utc)
        #expect(emptySummary.sampleCount == 0)
        #expect(emptySummary.temperatureSampleCount == 0)
        #expect(emptySummary.latestHeartRateBpm == nil)
        #expect(emptySummary.latestTemperatureCelsius == nil)
        #expect(emptySummary.latestSampleTimestampMs == nil)
    }

    // MARK: - v0.3.1: Gen 3 Overnight Heuristic Sleep Synthesis, 0x75 30s Spacing & Raw Reprocessing

    @Test("Gen 3 fw 2.10.4 overnight capture (0x5D/0x6A/0x72/0x75/0x60, zero 0x4B) synthesizes heuristic sleep, fixes 0x75 30s spacing, excludes overnight from daytime vitals, and reprocesses cleanly")
    func testGen3OvernightHeuristicSleepSynthesisAndReprocess() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(
            database: dbService,
            streamFlushDebounceNanoseconds: 50_000_000,
            streamBatchSize: 64
        )

        let utc = TimeZone(secondsFromGMT: 0)!
        // Anchor a 6-hour overnight sleep window: 2026-12-19 01:00:00 UTC -> 07:00:00 UTC (72 five-minute epochs)
        let nightStartMs = Self.utcTimestampMs(year: 2026, month: 12, day: 19, hour: 1, minute: 0)
        let nightStartUnix = UInt32(nightStartMs / 1000)
        let baseRingDs: UInt32 = 1_000_000

        func makePacket(tag: UInt8, ringDs: UInt32, body: Data) -> RingEvent {
            var payload = Data(count: 4)
            payload.withUnsafeMutableBytes { ptr in
                ptr.storeBytes(of: ringDs.littleEndian, as: UInt32.self)
            }
            payload.append(body)
            return RingEvent.from(packet: Packet(tag: tag, payload: payload))
        }

        // Real captured Gen 3 fw 2.10.4 hex bodies
        let acmMovingBody = Data([0xc1, 0x00, 0xe8, 0x01, 0xd8, 0x01, 0x2e, 0x00, 0x5c, 0x00, 0x2b, 0x00]) // madTmean=193 -> 0.965
        let acmStillBody = Data([0x04, 0x00, 0x06, 0x00, 0x02, 0x00, 0x1b, 0x00, 0x20, 0x00, 0x03, 0x00])  // madTmean=4 -> 0.020
        let periodMovingBody = Data([0x97, 0x7f, 0x3d, 0x2a, 0x76, 0x21, 0x1b, 0x01, 0x71, 0x3e]) // HR 75.5, motion 27
        let periodStillBody = Data([0x7f, 0xd7, 0x46, 0x21, 0x6a, 0x0f, 0x00, 0x01, 0xc4, 0x4b])  // HR 63.5, motion 0
        let ibi60Body = Data([0x5e, 0x61, 0x67, 0x6c, 0x69, 0x5f, 0xb9, 0xc4, 0xd5, 0xc7, 0xa8, 0xb1, 0x0c, 0x74])
        let daytime80Body = Data([0x6a, 0x0e, 0x67, 0x0d, 0x6c, 0x0f, 0x6d, 0x0f, 0x72, 0x0c, 0x6d, 0x0d, 0x6f, 0x0a])

        var timeSyncBody = Data(count: 4)
        timeSyncBody.withUnsafeMutableBytes { $0.storeBytes(of: nightStartUnix.littleEndian, as: UInt32.self) }

        var events: [RingEvent] = [
            makePacket(tag: 0x42, ringDs: baseRingDs, body: timeSyncBody)
        ]

        // 12x 0x5D hrv_event packets = 72 five-minute epochs (6 hours) with balanced Deep (59-61), Light (65-67), REM (72-75), Awake
        let epochCycleHR: [UInt8] = [74, 66, 60, 59, 60, 66, 67, 73, 74, 65, 61, 66]
        let epochCycleRmssd: [UInt8] = [28, 42, 54, 58, 52, 44, 40, 34, 30, 45, 50, 42]
        for pktIdx in 0..<12 {
            let pktRingDs = baseRingDs + UInt32(pktIdx * 6 * 300 * 10)
            var hrvBody = Data(capacity: 12)
            for sub in 0..<6 {
                let epIdx = pktIdx * 6 + sub
                hrvBody.append(epochCycleHR[epIdx % epochCycleHR.count])
                hrvBody.append(epochCycleRmssd[epIdx % epochCycleRmssd.count])
            }
            events.append(makePacket(tag: 0x5D, ringDs: pktRingDs, body: hrvBody))
        }

        // 72x 0x72 sleep_acm_period + 72x 0x6A sleep_period_info (1 per 5-min bin; first 3 and last 3 bins moving -> Awake, rest still)
        for epIdx in 0..<72 {
            let epRingDs = baseRingDs + UInt32(epIdx * 300 * 10)
            let isMoving = (epIdx < 3 || epIdx >= 69)
            events.append(makePacket(tag: 0x72, ringDs: epRingDs, body: isMoving ? acmMovingBody : acmStillBody))
            events.append(makePacket(tag: 0x6A, ringDs: epRingDs, body: isMoving ? periodMovingBody : periodStillBody))
        }

        // 4x consecutive 0x75 sleep_temp packets (7x Int16 LE centi-C each, 210s = 2100 ds apart -> 28 distinct 30s samples!)
        for tempPktIdx in 0..<4 {
            let tempRingDs = baseRingDs + UInt32(tempPktIdx * 210 * 10)
            var tempBody = Data(capacity: 14)
            for s in 0..<7 {
                let centi: Int16 = Int16(3610 + tempPktIdx * 2 + s)
                var le = centi.littleEndian
                withUnsafeBytes(of: &le) { tempBody.append(contentsOf: $0) }
            }
            events.append(makePacket(tag: 0x75, ringDs: tempRingDs, body: tempBody))
        }

        // 10x nocturnal 0x60 ibi_and_amplitude packets (must be raw-archived only, NOT written to biometric_samples!)
        for i in 0..<10 {
            let ibiRingDs = baseRingDs + UInt32(i * 60 * 10)
            events.append(makePacket(tag: 0x60, ringDs: ibiRingDs, body: ibi60Body))
        }

        // 1x daytime 0x80 green_ibi_quality packet at 10:00 UTC (3h after wake) — MUST appear in Live Daytime Vitals!
        let daytimeRingDs = baseRingDs + UInt32(9 * 3600 * 10) // 01:00 + 9h = 10:00 UTC
        events.append(makePacket(tag: 0x80, ringDs: daytimeRingDs, body: daytime80Body))

        // Stream all 172 events through micro-batched SyncCoordinator (64 + 64 + 44)
        let (stream, continuation) = AsyncStream.makeStream(of: RingEvent.self)
        await coordinator.startSync(from: stream)

        let totalExpected = events.count
        let doneTask = Task<Int, Never> {
            var processed = 0
            for await completion in coordinator.syncCompletions {
                processed += completion.eventsProcessed
                if processed >= totalExpected { break }
            }
            return processed
        }

        for event in events {
            continuation.yield(event)
        }
        continuation.finish()
        let streamedTotal = await doneTask.value
        #expect(streamedTotal == totalExpected)
        await coordinator.stopSync()

        // 1. Verify 0x75 30-second spacing: 4x7 = 28 distinct temperature records with 30,000ms steps (zero overwrites!)
        let temps = try await dbService.fetchAllTemperatureRecords()
        #expect(temps.count == 28)
        #expect(temps[1].timestamp - temps[0].timestamp == 30_000)
        #expect(temps[7].timestamp - temps[6].timestamp == 30_000)

        // 2. Verify 0x60 did NOT bloat biometric_samples (only 72x 0x5D + 1x daytime 0x80 = 73 samples!)
        let allBiometrics = try await dbService.fetchBiometrics(from: 0, to: Int64.max)
        #expect(allBiometrics.count == 73)

        // 3. Verify single heuristic_sleep_ episode synthesized with all 4 stages & DailyEvaluationRecord created
        let episodes = try await dbService.fetchAllSleepEpisodes()
        #expect(episodes.count == 1)
        let ep = try #require(episodes.first)
        #expect(ep.sessionId.hasPrefix("heuristic_sleep_"))
        #expect(ep.durationSeconds == 72 * 300) // 6 hours
        #expect(ep.sleepStages?.count == 72)
        #expect(ep.awakeSeconds > 0)
        #expect(ep.deepSleepSeconds > 0)
        #expect(ep.remSleepSeconds > 0)
        #expect(ep.lightSleepSeconds > 0)
        #expect(ep.lowestHeartRate == 59)

        let wakeDate = DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: ep.endTime)
        let evaluation = try #require(try await dbService.fetchDailyEvaluation(for: wakeDate))
        #expect(evaluation.sleepScore > 0)
        #expect(evaluation.readinessScore > 0)

        // 4. Verify Live Daytime Vitals excludes all 72 overnight 0x5D samples and keeps ONLY the 10:00 UTC 0x80 sample!
        let daytime = try await dbService.fetchDaytimeBiometricsSummary(forDate: "2026-12-19", timeZone: utc)
        #expect(daytime.sampleCount == 1)
        #expect(daytime.latestHeartRateBpm == 68.7)
        #expect(daytime.temperatureSampleCount == 0) // all 28x 0x75 temps fell inside the overnight sleep window

        // 5. Attach AI synthesis, run reprocessStoredRawPackets(), verify exact reproduction without duplicating raw rows & preserving AI!
        let evalWithAI = DailyEvaluationRecord(
            evaluationDate: evaluation.evaluationDate,
            readinessScore: evaluation.readinessScore,
            sleepScore: evaluation.sleepScore,
            rhrBaseline: evaluation.rhrBaseline,
            hrvBaseline: evaluation.hrvBaseline,
            temperatureBaseline: evaluation.temperatureBaseline,
            aiSynthesisMarkdown: "Preserved overnight Gen 3 recovery insight.",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: evaluation.generatedAt
        )
        try await dbService.saveDailyEvaluation(evalWithAI)
        let rawCountBefore = try await dbService.fetchDatabaseStats().rawPacketCount

        let reprocessSummary = try await coordinator.reprocessStoredRawPackets()
        #expect(reprocessSummary.rawPacketsScanned == totalExpected)
        #expect(reprocessSummary.temperatureSamplesUpdated == 28)
        #expect(reprocessSummary.sleepEpisodesSynthesized == 1)
        #expect(reprocessSummary.dailyEvaluationsUpdated == 1)

        // Raw packet count must NOT increase on reprocess
        let rawCountAfter = try await dbService.fetchDatabaseStats().rawPacketCount
        #expect(rawCountAfter == rawCountBefore)

        // Sleep episode and AI synthesis must remain intact
        let reprocessedEpisodes = try await dbService.fetchAllSleepEpisodes()
        #expect(reprocessedEpisodes.count == 1)
        #expect(reprocessedEpisodes[0].sessionId == ep.sessionId)
        #expect(reprocessedEpisodes[0].durationSeconds == 72 * 300)

        let reprocessedEval = try #require(try await dbService.fetchDailyEvaluation(for: wakeDate))
        #expect(reprocessedEval.aiSynthesisMarkdown == "Preserved overnight Gen 3 recovery insight.")
        #expect(reprocessedEval.aiModelTag == "simulated-mock-v0.1")
    }

    @Test("Hardware 0x4B sleep phases supersede overlapping heuristic_sleep_ episode")
    func testHardwareSleepPhasesSupersedeHeuristicEpisode() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: dbService)
        let generator = MockDataGenerator()

        let anchorUnix = UInt32(Self.utcTimestampMs(year: 2026, month: 12, day: 19, hour: 1) / 1000)
        let baseRingDs: UInt32 = 500_000
        let tsEvent = RingEvent.from(packet: generator.generateTimeSyncPacket(timestampDeciseconds: baseRingDs, unixSeconds: anchorUnix))

        // Step 1: Ingest 0x5D HRV only (no 0x4B) -> creates heuristic_sleep_ episode
        var hrvEvents: [RingEvent] = [tsEvent]
        for i in 0..<4 {
            let ds = baseRingDs + UInt32(i * 300 * 10)
            hrvEvents.append(RingEvent(
                tag: 0x5D,
                name: "hrv_event",
                timestampDeciseconds: ds,
                rawBody: Data([62, 50]),
                payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 62, averageRmssdMs: 50)])
            ))
        }
        try await coordinator.processEvents(hrvEvents)

        let episodesBefore = try await dbService.fetchAllSleepEpisodes()
        #expect(episodesBefore.count == 1)
        #expect(episodesBefore[0].sessionId.hasPrefix("heuristic_sleep_"))

        // Step 2: Hardware 0x4B packet arrives for the same window -> MUST delete heuristic row and store hardware "sleep_..." row
        let hwPacket = generator.generateSleepPhasePacket(timestampDeciseconds: baseRingDs, stages: [.awake, .light, .deep, .rem])
        try await coordinator.processEvents([RingEvent.from(packet: hwPacket)])

        let episodesAfter = try await dbService.fetchAllSleepEpisodes()
        #expect(episodesAfter.count == 1)
        #expect(episodesAfter[0].sessionId.hasPrefix("sleep_"))
        #expect(!episodesAfter[0].sessionId.hasPrefix("heuristic_sleep_"))
        #expect(episodesAfter[0].sleepStages == [.awake, .light, .deep, .rem])
    }

    @Test("RawTagSummary.tagMetadata reflects v0.3.1 Gen 3 recognized and raw tags")
    func testGen3V031TagMetadata() {
        #expect(RawTagSummary.tagMetadata(for: 0x58) == ("sleep_summary_4", true))
        #expect(RawTagSummary.tagMetadata(for: 0x6A) == ("sleep_period_info", true))
        #expect(RawTagSummary.tagMetadata(for: 0x60) == ("ibi_and_amplitude", true))
        #expect(RawTagSummary.tagMetadata(for: 0x76) == ("bedtime_period", true))
        #expect(RawTagSummary.tagMetadata(for: 0x4A) == ("ppg_amplitude", true))
        #expect(RawTagSummary.tagMetadata(for: 0x50) == ("activity_info", true))
        #expect(RawTagSummary.tagMetadata(for: 0x5C) == ("sleep_session_meta", true))
        #expect(RawTagSummary.tagMetadata(for: 0x67) == ("raw_ppg_summary (raw)", false))
        #expect(RawTagSummary.tagMetadata(for: 0x68) == ("raw_ppg_data (raw)", false))
        #expect(RawTagSummary.tagMetadata(for: 0x6C) == ("feature_session_event", true))
        #expect(RawTagSummary.tagMetadata(for: 0x6D) == ("signed_sensor_block", true))
        #expect(RawTagSummary.tagMetadata(for: 0x77) == ("spo2_dc_event", true))
        #expect(RawTagSummary.tagMetadata(for: 0x7E) == ("real_steps_features_1 (raw)", false))
        #expect(RawTagSummary.tagMetadata(for: 0x7F) == ("real_steps_features_2 (raw)", false))
    }

    // MARK: - v0.3.2: Gen 3 0x5A + 0x76 Bedtime Assembly, 0x80 Jump Filter & Stale Reprocess Healing

    @Test("0x80 IBI adjacent-jump filter rejects >300 ms PPG glitches so daytime HRV never spikes to 589 ms")
    func testGreenIBI0x80RejectsAdjacentJumpOver300ms() {
        // Single noisy beat jump [450, 1050] ms (diff = 600 ms > 300 ms) must yield rmssdMs = 0.0
        let glitchSample = SyncCoordinator.makeBiometricSampleFromIBI(
            baseTimestampMs: 1_700_000_000_000,
            ibiMs: [450, 1050],
            quality: [1, 1]
        )
        #expect(glitchSample != nil)
        #expect(glitchSample?.rmssdMs == 0.0)

        // Mixed stream: valid pairs (800, 825) diff=+25 (625) and (800, 820) diff=+20 (400);
        // noisy jumps across 450 & 1150 (-375, +700, -350) are all rejected -> sqrt(1025 / 2) = 22.6 ms
        let mixedSample = SyncCoordinator.makeBiometricSampleFromIBI(
            baseTimestampMs: 1_700_000_000_000,
            ibiMs: [800, 825, 450, 1150, 800, 820],
            quality: [1, 1, 1, 1, 1, 1]
        )
        #expect(mixedSample != nil)
        #expect(mixedSample?.rmssdMs == 22.6)
    }

    @Test("Gen 3 19x 0x5A + 0x76 split across micro-batches at noon produces 8h 02m bedtime-anchored hardware episode (not 88h 40m)")
    func testGen3SleepPhaseData0x5AAndBedtime0x76SplitMicroBatches() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: dbService)

        // Exact 2026-12-19 ring clock anchor: 1,008,000 ds = 2026-12-19 01:00:00 UTC
        let bedtimeStartMs = Self.utcTimestampMs(year: 2026, month: 12, day: 19, hour: 1, minute: 0)
        let bedtimeStartUnix = UInt32(bedtimeStartMs / 1000)
        let bedtimeStartDs: UInt32 = 1_008_000
        let noonSummaryDs: UInt32 = 1_444_280 // ~12h 07m after bedtimeStartDs

        func makePacket(tag: UInt8, ringDs: UInt32, body: Data) -> RingEvent {
            var payload = Data(count: 4)
            payload.withUnsafeMutableBytes { $0.storeBytes(of: ringDs.littleEndian, as: UInt32.self) }
            payload.append(body)
            return RingEvent.from(packet: Packet(tag: tag, payload: payload))
        }

        var timeSyncBody = Data(count: 4)
        timeSyncBody.withUnsafeMutableBytes { $0.storeBytes(of: bedtimeStartUnix.littleEndian, as: UInt32.self) }
        let tsEvent = makePacket(tag: 0x42, ringDs: bedtimeStartDs, body: timeSyncBody)

        // Step 1: Overnight 0x5D (16x 6 = 96 five-min epochs = 8h) + 0x75 establishes heuristic_sleep_ first
        var overnightEvents: [RingEvent] = [tsEvent]
        for pktIdx in 0..<16 {
            let ds = bedtimeStartDs + UInt32(pktIdx * 6 * 300 * 10)
            var hrvBody = Data(capacity: 12)
            for s in 0..<6 {
                hrvBody.append(UInt8(59 + ((pktIdx + s) % 8)))
                hrvBody.append(UInt8(36 + ((pktIdx + s) % 10)))
            }
            overnightEvents.append(makePacket(tag: 0x5D, ringDs: ds, body: hrvBody))
        }
        try await coordinator.processEvents(overnightEvents)
        let heuristicCheck = try await dbService.fetchAllSleepEpisodes()
        #expect(heuristicCheck.count == 1)
        #expect(heuristicCheck[0].sessionId.hasPrefix("heuristic_sleep_"))

        // Step 2: Build 19x 0x5A chunks (0..18) + 0x76 bedtime_period all stamped at noon (1,444,280 ds)
        // Chunk 5 contains a mid-night 0xFF byte (2 min Awake) which MUST be preserved;
        // Chunk 18 is the exact real fw 2.10.4 hex payload with 6 trailing 0xFF padding bytes (stripped!).
        var chunkEvents: [RingEvent] = []
        for idx in UInt8(0)..<18 {
            var body = Data([idx])
            if idx == 5 {
                body.append(contentsOf: [0x00, 0x00, 0x55, 0x55, 0xFF, 0x55, 0x55, 0x55, 0xAA, 0xAA, 0x55, 0x55, 0x00])
            } else if idx % 3 == 0 {
                body.append(contentsOf: Array(repeating: UInt8(0x00), count: 13)) // Deep
            } else if idx % 3 == 1 {
                body.append(contentsOf: Array(repeating: UInt8(0x55), count: 13)) // Light
            } else {
                body.append(contentsOf: Array(repeating: UInt8(0xAA), count: 13)) // REM
            }
            chunkEvents.append(makePacket(tag: 0x5A, ringDs: noonSummaryDs, body: body))
        }
        let finalChunkBody = Data([0x12, 0x55, 0x55, 0x55, 0x5a, 0xaa, 0xaa, 0xaa, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])
        chunkEvents.append(makePacket(tag: 0x5A, ringDs: noonSummaryDs, body: finalChunkBody))

        // Real fw 2.10.4 0x76 bedtime_period: start=1,008,000 ds, end=1,300,800 ds (8h 08m)
        let bedtime76Event = makePacket(tag: 0x76, ringDs: noonSummaryDs, body: Data([0x80, 0x61, 0x0f, 0x00, 0x40, 0xd9, 0x13, 0x00]))

        // Split across TWO micro-batches with 0x76 arriving in Batch B (after chunks 0..11 in Batch A!)
        try await coordinator.processEvents(Array(chunkEvents[0..<12]))
        try await coordinator.processEvents(Array(chunkEvents[12..<19]) + [bedtime76Event])

        // Verify single hardware "sleep_" episode anchored to bedtime (01:00 UTC), 8h 02m (NOT 88h 40m, NOT noon!)
        let episodes = try await dbService.fetchAllSleepEpisodes()
        #expect(episodes.count == 1)
        let ep = try #require(episodes.first)
        #expect(ep.sessionId == "sleep_\(bedtimeStartMs)")
        #expect(!ep.sessionId.hasPrefix("heuristic_sleep_"))
        #expect(ep.startTime == bedtimeStartMs)
        #expect(ep.durationSeconds == (18 * 52 + 28) * 30) // 964 * 30s = 28,920s = 8h 02m
        #expect(ep.endTime == bedtimeStartMs + Int64(28_920) * 1000)
        #expect(ep.awakeSeconds == 120) // Mid-night 0xFF byte in chunk 5 preserved (4 * 30s = 120s), final chunk 0xFF stripped!
        #expect(ep.deepSleepSeconds > 0)
        #expect(ep.lightSleepSeconds > 0)
        #expect(ep.remSleepSeconds > 0)
        #expect(ep.sleepStages?.count == 97) // ceil(964 / 10) 5-minute downsampled bins
        #expect(ep.lowestHeartRate == 59)
        #expect(ep.averageRmssd >= 36.0 && ep.averageRmssd <= 46.0)

        let eval = try #require(try await dbService.fetchDailyEvaluation(for: DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: ep.endTime)))
        #expect(eval.sleepScore > 0)
        #expect(eval.readinessScore > 0)
    }

    @Test("reprocessStoredRawPackets purges bogus 88h 40m noon episode, stale future evaluation, and 589 ms outlier while preserving AI synthesis")
    func testReprocessPurgesBogus88hNoonEpisodeAndStaleFutureEvalWhilePreservingAI() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: dbService)

        let bedtimeStartMs = Self.utcTimestampMs(year: 2026, month: 12, day: 19, hour: 1, minute: 0)
        let bedtimeStartUnix = UInt32(bedtimeStartMs / 1000)
        let bedtimeStartDs: UInt32 = 1_008_000
        let noonSummaryDs: UInt32 = 1_444_280
        let noonMs = bedtimeStartMs + Int64(noonSummaryDs - bedtimeStartDs) * 100

        // Seed valid raw_ingestion_log packets (0x42, overnight 0x5D, noon 0x76 + 19x 0x5A)
        var timeSyncBody = Data(count: 4)
        timeSyncBody.withUnsafeMutableBytes { $0.storeBytes(of: bedtimeStartUnix.littleEndian, as: UInt32.self) }

        var rawRows: [RawIngestionRecord] = [
            RawIngestionRecord(receivedTimestamp: noonMs, packetType: 0x42, sequenceId: 0, framePayload: timeSyncBody, ringTimestampDecisec: Int64(bedtimeStartDs))
        ]
        var seq = 1
        for pktIdx in 0..<16 {
            let ds = bedtimeStartDs + UInt32(pktIdx * 6 * 300 * 10)
            var hrvBody = Data(capacity: 12)
            for _ in 0..<6 {
                hrvBody.append(60)
                hrvBody.append(40)
            }
            rawRows.append(RawIngestionRecord(receivedTimestamp: noonMs, packetType: 0x5D, sequenceId: seq, framePayload: hrvBody, ringTimestampDecisec: Int64(ds)))
            seq += 1
        }
        rawRows.append(RawIngestionRecord(
            receivedTimestamp: noonMs,
            packetType: 0x76,
            sequenceId: seq,
            framePayload: Data([0x80, 0x61, 0x0f, 0x00, 0x40, 0xd9, 0x13, 0x00]),
            ringTimestampDecisec: Int64(noonSummaryDs)
        ))
        seq += 1
        for idx in UInt8(0)..<18 {
            var body = Data([idx])
            body.append(contentsOf: Array(repeating: UInt8(idx % 2 == 0 ? 0x55 : 0x00), count: 13))
            rawRows.append(RawIngestionRecord(receivedTimestamp: noonMs, packetType: 0x5A, sequenceId: seq, framePayload: body, ringTimestampDecisec: Int64(noonSummaryDs)))
            seq += 1
        }
        rawRows.append(RawIngestionRecord(
            receivedTimestamp: noonMs,
            packetType: 0x5A,
            sequenceId: seq,
            framePayload: Data([0x12, 0x55, 0x55, 0x55, 0x5a, 0xaa, 0xaa, 0xaa, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff]),
            ringTimestampDecisec: Int64(noonSummaryDs)
        ))
        try await dbService.saveRawPackets(rawRows)

        // Pre-seed the exact corruption left by v0.3.1:
        // 1. Bogus 88h 40m episode anchored at noon ending on 2026-12-23
        let bogus88hEpisode = SleepEpisodeRecord(
            sessionId: "sleep_\(noonMs)",
            startTime: noonMs,
            endTime: noonMs + Int64(88 * 3600 + 40 * 60) * 1000,
            durationSeconds: 88 * 3600 + 40 * 60,
            efficiencyRatio: 0.72,
            deepSleepSeconds: 50_000,
            remSleepSeconds: 50_000,
            lightSleepSeconds: 130_000,
            awakeSeconds: 89_200,
            lowestHeartRate: 60,
            averageHeartRate: 70.0,
            averageRmssd: 589.0,
            temperatureDeviation: 0.0
        )
        try await dbService.saveSleepEpisode(bogus88hEpisode)

        // 2. Corrupted 589 ms biometric sample at noon
        try await dbService.saveBiometricSamples([
            BiometricSampleRecord(timestamp: noonMs, heartRateBpm: 72.0, rmssdMs: 589.0, motionIntensity: 0.0, ppgSignalQuality: 0.33)
        ])

        // 3. Stale future evaluation on 2026-12-23 AND valid evaluation on actual wake date with AI synthesis
        let validWakeDate = DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: bedtimeStartMs + Int64(28_920) * 1000)
        try await dbService.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: "2026-12-23",
            readinessScore: 80,
            sleepScore: 80,
            rhrBaseline: 60.0,
            hrvBaseline: 589.0,
            temperatureBaseline: nil,
            aiSynthesisMarkdown: "Bogus future eval",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: noonMs
        ))
        try await dbService.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: validWakeDate,
            readinessScore: 85,
            sleepScore: 85,
            rhrBaseline: 60.0,
            hrvBaseline: 40.0,
            temperatureBaseline: nil,
            aiSynthesisMarkdown: "Preserved valid date AI synthesis.",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: noonMs
        ))

        // Run reprocessStoredRawPackets() -> must purge bogus 88h episode, heal 589 ms, purge 2026-12-23, keep valid AI!
        let summary = try await coordinator.reprocessStoredRawPackets()
        #expect(summary.sleepEpisodesSynthesized == 1)
        #expect(summary.dailyEvaluationsUpdated == 1)

        let episodesAfter = try await dbService.fetchAllSleepEpisodes()
        #expect(episodesAfter.count == 1)
        #expect(episodesAfter[0].sessionId == "sleep_\(bedtimeStartMs)")
        #expect(episodesAfter[0].durationSeconds == 28_920) // 8h 02m, NOT 88h 40m!

        // Bogus future evaluation 2026-12-23 must be purged
        #expect(try await dbService.fetchDailyEvaluation(for: "2026-12-23") == nil)

        // Valid date evaluation preserved its AI synthesis and has clean 40 ms HRV baseline (NOT 589 ms!)
        let healedEval = try #require(try await dbService.fetchDailyEvaluation(for: validWakeDate))
        #expect(healedEval.aiSynthesisMarkdown == "Preserved valid date AI synthesis.")
        #expect(healedEval.hrvBaseline == 40.0)

        // Corrupted 589 ms biometric sample at noon was healed to 0.0
        let noonBio = try await dbService.fetchBiometrics(from: noonMs, to: noonMs)
        #expect(noonBio.count == 1)
        #expect(noonBio[0].rmssdMs == 0.0)
    }

    // MARK: - v0.3.2 / DEC-024: v4 Migration, Contributors Persistence, Recovery Index & Dual-Window 14d/60d EMA

    @Test("Migration v4 upgrades an existing v3-only disk database without losing existing rows and persists all 7 DEC-024 columns")
    func testV3ToV4UpgradeAndContributorJSONPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
        let dbPath = tempDir.appendingPathComponent("openring-v3-to-v4-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: "\(dbPath)-wal")
            try? FileManager.default.removeItem(atPath: "\(dbPath)-shm")
        }

        // Seed a realistic v3-only SQLite database (v1 + v2 + v3 applied, lacking v4 columns)
        var rawDb: OpaquePointer?
        #expect(sqlite3_open_v2(dbPath, &rawDb, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let v3SQL = """
            CREATE TABLE schema_migrations (version TEXT PRIMARY KEY, applied_at INTEGER NOT NULL);
            CREATE TABLE raw_ingestion_log (id INTEGER PRIMARY KEY AUTOINCREMENT, receivedTimestamp INTEGER NOT NULL, packetType INTEGER NOT NULL, sequenceId INTEGER NOT NULL, framePayload BLOB NOT NULL, ringTimestampDecisec INTEGER);
            CREATE TABLE biometric_samples (timestamp INTEGER PRIMARY KEY, heartRateBpm REAL NOT NULL, rmssdMs REAL NOT NULL, motionIntensity REAL NOT NULL, ppgSignalQuality REAL NOT NULL);
            CREATE TABLE temperature_telemetry (timestamp INTEGER PRIMARY KEY, rawCelsius REAL NOT NULL, baselineOffsetCelsius REAL NOT NULL);
            CREATE TABLE sleep_episodes (sessionId TEXT PRIMARY KEY, startTime INTEGER NOT NULL, endTime INTEGER NOT NULL, durationSeconds INTEGER NOT NULL, efficiencyRatio REAL NOT NULL, deepSleepSeconds INTEGER NOT NULL, remSleepSeconds INTEGER NOT NULL, lightSleepSeconds INTEGER NOT NULL, awakeSeconds INTEGER NOT NULL, lowestHeartRate INTEGER NOT NULL, averageHeartRate REAL NOT NULL, averageRmssd REAL NOT NULL, temperatureDeviation REAL NOT NULL, sleepStagesEncoded TEXT);
            CREATE TABLE daily_evaluations (evaluationDate TEXT PRIMARY KEY, readinessScore INTEGER NOT NULL, sleepScore INTEGER NOT NULL, rhrBaseline REAL NOT NULL, hrvBaseline REAL NOT NULL, temperatureBaseline REAL, aiSynthesisMarkdown TEXT, aiModelTag TEXT, generatedAt INTEGER NOT NULL);
            INSERT INTO schema_migrations VALUES ('v1_initial_schema', 1700000000000);
            INSERT INTO schema_migrations VALUES ('v2_testable_columns', 1700000000000);
            INSERT INTO schema_migrations VALUES ('v3_storage_hardening', 1700000000000);
            INSERT INTO daily_evaluations VALUES ('2026-12-18', 84, 88, 52.0, 62.0, 33.45, 'Existing v3 AI note', 'simulated-mock-v0.1', 1700000000000);
        """
        #expect(sqlite3_exec(rawDb, v3SQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close_v2(rawDb)

        // Open via DatabaseService -> runs v4_dec024_scoring_v2 losslessly
        let dbService = try DatabaseService(customPath: dbPath)

        // Legacy v3 row stays intact with nil v4 fields
        let legacy = try #require(try await dbService.fetchDailyEvaluation(for: "2026-12-18"))
        #expect(legacy.readinessScore == 84)
        #expect(legacy.aiSynthesisMarkdown == "Existing v3 AI note")
        #expect(legacy.rhrBaseline60d == nil)
        #expect(legacy.sleepContributors == nil)
        #expect(legacy.readinessContributors == nil)

        // Round-trip all 7 new DEC-024 fields including JSON-encoded contributors
        let sleepContrib = SleepContributors(
            totalSleep: 98,
            efficiency: 100,
            deepSleep: 92,
            remSleep: 95,
            latency: 100,
            timing: 94,
            restfulness: 88
        )
        let readinessContrib = ReadinessContributors(
            rhrScore: 100,
            hrvBalanceScore: 93,
            recoveryIndexScore: 96,
            recoveryIndexHours: 6.2,
            previousNightSleepScore: sleepContrib.compositeScore,
            sleepBalanceScore: 95,
            temperatureScore: 100,
            respiratoryRateScore: 98
        )
        let upgraded = DailyEvaluationRecord(
            evaluationDate: "2026-12-19",
            readinessScore: readinessContrib.compositeScore,
            sleepScore: sleepContrib.compositeScore,
            rhrBaseline: 51.5,
            hrvBaseline: 64.0,
            temperatureBaseline: 33.50,
            rhrBaseline60d: 52.2,
            hrvBaseline60d: 61.8,
            sleepDurationBaseline14d: 462.0,
            sleepDurationBaseline60d: 455.0,
            recoveryIndexHours: 6.2,
            sleepContributors: sleepContrib,
            readinessContributors: readinessContrib,
            aiSynthesisMarkdown: "v4 AI note",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: 1700086400000
        )
        try await dbService.saveDailyEvaluation(upgraded)

        let hydrated = try #require(try await dbService.fetchDailyEvaluation(for: "2026-12-19"))
        #expect(hydrated == upgraded)
        #expect(hydrated.rhrBaseline60d == 52.2)
        #expect(hydrated.hrvBaseline60d == 61.8)
        #expect(hydrated.sleepDurationBaseline14d == 462.0)
        #expect(hydrated.sleepDurationBaseline60d == 455.0)
        #expect(hydrated.recoveryIndexHours == 6.2)
        #expect(hydrated.sleepContributors == sleepContrib)
        #expect(hydrated.readinessContributors == readinessContrib)
    }

    @Test("DailyEvaluationEngine scores Hammock HR curve (early nadir -> Recovery Index >= 6h) higher than Downward-Slope HR curve (late nadir)")
    func testRecoveryIndexHammockVsDownwardSlope() async throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let startMs = Self.utcTimestampMs(year: 2026, month: 12, day: 19, hour: 0, minute: 0)
        let endMs = Self.utcTimestampMs(year: 2026, month: 12, day: 19, hour: 8, minute: 0) // 8h = 96 5-min epochs

        func evaluateCurve(hrAtHour: (Double) -> Double) async throws -> DailyEvaluationRecord {
            let db = try DatabaseService(inMemory: true)
            let engine = DailyEvaluationEngine(database: db)
            var samples: [BiometricSampleRecord] = []
            for idx in 0..<96 {
                let ts = startMs + Int64(idx * 300_000)
                let hoursIn = Double(idx) * 5.0 / 60.0
                samples.append(BiometricSampleRecord(
                    timestamp: ts,
                    heartRateBpm: hrAtHour(hoursIn),
                    rmssdMs: 65.0,
                    motionIntensity: 0.02,
                    ppgSignalQuality: 1.0
                ))
            }
            try await db.saveBiometricSamples(samples)
            let stages = [SleepStage.awake, .awake, .awake] + Array(repeating: .deep, count: 20) + Array(repeating: .light, count: 50) + Array(repeating: .rem, count: 23)
            let episode = SleepEpisodeRecord(
                sessionId: "sleep_curve",
                startTime: startMs,
                endTime: endMs,
                durationSeconds: 28_800,
                efficiencyRatio: 0.96,
                deepSleepSeconds: 6000,
                remSleepSeconds: 6900,
                lightSleepSeconds: 15_000,
                awakeSeconds: 900,
                lowestHeartRate: 0,
                averageHeartRate: 0,
                averageRmssd: 0,
                temperatureDeviation: 0,
                sleepStages: stages
            )
            let (evalOpt, _) = try await engine.evaluateSleepSession(episode, timeZone: utc)
            return try #require(evalOpt)
        }

        // Hammock curve: HR dips to lowest (50 bpm) at 1.5h into sleep -> ~6.5h remaining -> Recovery Index = 100
        let hammockEval = try await evaluateCurve { hour in
            50.0 + abs(hour - 1.5) * 2.0
        }
        // Downward-slope curve: HR stays elevated and only hits lowest (50 bpm) at 7.5h -> ~0.5h remaining -> Recovery Index = 40
        let downwardEval = try await evaluateCurve { hour in
            50.0 + max(0.0, 7.5 - hour) * 2.0
        }

        let hammockHours = try #require(hammockEval.recoveryIndexHours)
        let downwardHours = try #require(downwardEval.recoveryIndexHours)
        #expect(hammockHours >= 6.0)
        #expect(downwardHours <= 1.0)
        #expect(hammockEval.readinessContributors?.recoveryIndexScore == 100)
        #expect((downwardEval.readinessContributors?.recoveryIndexScore ?? 100) < 55)
        #expect(hammockEval.readinessScore > downwardEval.readinessScore)
    }

    @Test("DailyEvaluationEngine cascades dual-window 14d vs 60d EMAs accurately and carries forward 60d baselines when vitals are missing")
    func testDualWindow14dVs60dEMACascadeAndMissingVitalsProtection() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let engine = DailyEvaluationEngine(database: dbService)
        let utc = TimeZone(secondsFromGMT: 0)!

        func runNight(day: Int, hr: Double?, rmssd: Double?, sleepHours: Int) async throws -> DailyEvaluationRecord {
            let start = Self.utcTimestampMs(year: 2026, month: 11, day: day, hour: 0)
            let durSec = sleepHours * 3600
            let end = start + Int64(durSec) * 1000
            if let hr, let rmssd {
                try await dbService.saveBiometricSamples([
                    BiometricSampleRecord(timestamp: start + 300_000, heartRateBpm: hr, rmssdMs: rmssd, motionIntensity: 0.02, ppgSignalQuality: 1.0)
                ])
            }
            let episode = SleepEpisodeRecord(
                sessionId: "sleep_nov_\(day)",
                startTime: start,
                endTime: end,
                durationSeconds: durSec,
                efficiencyRatio: 0.92,
                deepSleepSeconds: 5400,
                remSleepSeconds: 5400,
                lightSleepSeconds: max(0, durSec - 12_000),
                awakeSeconds: 1200,
                lowestHeartRate: 0,
                averageHeartRate: 0,
                averageRmssd: 0,
                temperatureDeviation: 0
            )
            let (evalOpt, _) = try await engine.evaluateSleepSession(episode, timeZone: utc)
            return try #require(evalOpt)
        }

        // Day 1: RHR=50, HRV=70, 8h (asleep=460 min)
        let day1 = try await runNight(day: 1, hr: 50.0, rmssd: 70.0, sleepHours: 8)
        #expect(day1.rhrBaseline == 50.0)
        #expect(day1.rhrBaseline60d == 50.0)
        #expect(day1.hrvBaseline == 70.0)
        #expect(day1.hrvBaseline60d == 70.0)
        #expect(day1.sleepDurationBaseline14d == 460.0)
        #expect(day1.sleepDurationBaseline60d == 460.0)

        // Day 2: RHR=60, HRV=50, 6h (asleep=340 min) -> 14d moves faster than 60d!
        let day2 = try await runNight(day: 2, hr: 60.0, rmssd: 50.0, sleepHours: 6)
        let expectedRhr14 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: 50.0, newDailyValue: 60.0, windowDays: 14.0)
        let expectedRhr60 = SignalProcessor.updateEMA60d(current: 60.0, previous: 50.0)
        let expectedHrv14 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: 70.0, newDailyValue: 50.0, windowDays: 14.0)
        let expectedHrv60 = SignalProcessor.updateEMA60d(current: 50.0, previous: 70.0)
        let expectedSleep14 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: 460.0, newDailyValue: 340.0, windowDays: 14.0)
        let expectedSleep60 = SignalProcessor.updateEMA60d(current: 340.0, previous: 460.0)

        #expect(abs(day2.rhrBaseline - expectedRhr14) < 0.0001)
        #expect(abs((day2.rhrBaseline60d ?? 0) - expectedRhr60) < 0.0001)
        #expect(day2.rhrBaseline > (day2.rhrBaseline60d ?? 0)) // 14d rises faster than 60d
        #expect(abs(day2.hrvBaseline - expectedHrv14) < 0.0001)
        #expect(abs((day2.hrvBaseline60d ?? 0) - expectedHrv60) < 0.0001)
        #expect(day2.hrvBaseline < (day2.hrvBaseline60d ?? 0)) // 14d drops faster than 60d
        #expect(abs((day2.sleepDurationBaseline14d ?? 0) - expectedSleep14) < 0.0001)
        #expect(abs((day2.sleepDurationBaseline60d ?? 0) - expectedSleep60) < 0.0001)

        // Day 3: Missing biometrics -> BOTH 14d and 60d RHR/HRV baselines carry forward unchanged!
        let day3 = try await runNight(day: 3, hr: nil, rmssd: nil, sleepHours: 8)
        #expect(day3.rhrBaseline == day2.rhrBaseline)
        #expect(day3.rhrBaseline60d == day2.rhrBaseline60d)
        #expect(day3.hrvBaseline == day2.hrvBaseline)
        #expect(day3.hrvBaseline60d == day2.hrvBaseline60d)
    }

    // MARK: - v0.5 Respiratory Rate (v5 Migration), Persistent Clock Anchor & Recognized Tags

    @Test("v4 to v5 SQLite migration adds respiratory rate columns idempotently and supports fetchPreviousDailyEvaluation")
    func testV4ToV5RespiratoryRateMigrationAndPersistence() async throws {
        let tempPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("openring-v4-to-v5-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: tempPath)
            try? FileManager.default.removeItem(atPath: "\(tempPath)-wal")
            try? FileManager.default.removeItem(atPath: "\(tempPath)-shm")
        }

        // 1. Seed a legacy v4 SQLite schema (without v5 respiratory columns) directly via sqlite3
        var rawDb: OpaquePointer?
        #expect(sqlite3_open(tempPath, &rawDb) == SQLITE_OK)
        let setupSQL = """
            CREATE TABLE schema_migrations (version TEXT PRIMARY KEY, applied_at INTEGER NOT NULL);
            INSERT INTO schema_migrations VALUES ('v1_initial_schema', 1000);
            INSERT INTO schema_migrations VALUES ('v2_testable_columns', 2000);
            INSERT INTO schema_migrations VALUES ('v3_storage_hardening', 3000);
            INSERT INTO schema_migrations VALUES ('v4_dec024_scoring_v2', 4000);
            CREATE TABLE raw_ingestion_log (id INTEGER PRIMARY KEY AUTOINCREMENT, receivedTimestamp INTEGER NOT NULL, packetType INTEGER NOT NULL, sequenceId INTEGER NOT NULL, framePayload BLOB NOT NULL, ringTimestampDecisec INTEGER);
            CREATE TABLE biometric_samples (timestamp INTEGER PRIMARY KEY, heartRateBpm REAL NOT NULL, rmssdMs REAL NOT NULL, motionIntensity REAL NOT NULL, ppgSignalQuality REAL NOT NULL);
            CREATE TABLE temperature_telemetry (timestamp INTEGER PRIMARY KEY, rawCelsius REAL NOT NULL, baselineOffsetCelsius REAL NOT NULL);
            CREATE TABLE sleep_episodes (sessionId TEXT PRIMARY KEY, startTime INTEGER NOT NULL, endTime INTEGER NOT NULL, durationSeconds INTEGER NOT NULL, efficiencyRatio REAL NOT NULL, deepSleepSeconds INTEGER NOT NULL, remSleepSeconds INTEGER NOT NULL, lightSleepSeconds INTEGER NOT NULL, awakeSeconds INTEGER NOT NULL, lowestHeartRate INTEGER NOT NULL, averageHeartRate REAL NOT NULL, averageRmssd REAL NOT NULL, temperatureDeviation REAL NOT NULL, sleepStagesEncoded TEXT);
            CREATE TABLE daily_evaluations (evaluationDate TEXT PRIMARY KEY, readinessScore INTEGER NOT NULL, sleepScore INTEGER NOT NULL, rhrBaseline REAL NOT NULL, hrvBaseline REAL NOT NULL, temperatureBaseline REAL, aiSynthesisMarkdown TEXT, aiModelTag TEXT, generatedAt INTEGER NOT NULL, rhr_baseline_60d REAL, hrv_baseline_60d REAL, sleep_duration_baseline_14d REAL, sleep_duration_baseline_60d REAL, recovery_index_hours REAL, sleep_contributors_json TEXT, readiness_contributors_json TEXT);
            INSERT INTO sleep_episodes VALUES ('legacy_ep', 1000, 29000, 28000, 0.90, 5400, 5400, 14400, 2800, 50, 54.0, 62.0, 0.0, NULL);
            INSERT INTO daily_evaluations VALUES ('2026-12-18', 85, 88, 50.0, 62.0, 33.4, 'Legacy AI', 'mock', 5000, 50.0, 62.0, 450.0, 450.0, 6.0, NULL, NULL);
        """
        #expect(sqlite3_exec(rawDb, setupSQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDb)

        // 2. Open with DatabaseService -> must apply v5_respiratory_rate preserving legacy rows
        let db1 = try DatabaseService(inMemory: false, customPath: tempPath)
        let legacyEp = try #require(try await db1.fetchSleepEpisode(sessionId: "legacy_ep"))
        #expect(legacyEp.averageRespiratoryRate == nil)
        let legacyEval = try #require(try await db1.fetchDailyEvaluation(for: "2026-12-18"))
        #expect(legacyEval.nocturnalRespiratoryRate == nil)
        #expect(legacyEval.respiratoryRateBaseline == nil)
        #expect(legacyEval.aiSynthesisMarkdown == "Legacy AI")

        // 3. Persist v5 respiratory columns and verify round-trip + fetchPreviousDailyEvaluation
        let v5Episode = SleepEpisodeRecord(
            sessionId: "v5_ep",
            startTime: 100_000,
            endTime: 128_000,
            durationSeconds: 28_000,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 15_000,
            awakeSeconds: 2200,
            lowestHeartRate: 51,
            averageHeartRate: 54.0,
            averageRmssd: 64.0,
            temperatureDeviation: 0.05,
            sleepStages: [.light, .deep, .rem],
            averageRespiratoryRate: 15.25
        )
        try await db1.saveSleepEpisode(v5Episode)
        let loadedV5Ep = try #require(try await db1.fetchSleepEpisode(sessionId: "v5_ep"))
        #expect(loadedV5Ep.averageRespiratoryRate == 15.25)

        let v5Eval = DailyEvaluationRecord(
            evaluationDate: "2026-12-19",
            readinessScore: 89,
            sleepScore: 91,
            rhrBaseline: 50.5,
            hrvBaseline: 63.0,
            nocturnalRespiratoryRate: 15.25,
            respiratoryRateBaseline: 15.10,
            generatedAt: 9000
        )
        try await db1.saveDailyEvaluation(v5Eval)
        let loadedV5Eval = try #require(try await db1.fetchDailyEvaluation(for: "2026-12-19"))
        #expect(loadedV5Eval.nocturnalRespiratoryRate == 15.25)
        #expect(loadedV5Eval.respiratoryRateBaseline == 15.10)

        let prevEval = try #require(try await db1.fetchPreviousDailyEvaluation(before: "2026-12-19"))
        #expect(prevEval.evaluationDate == "2026-12-18")

        // 4. Re-open a second time to verify v5 migration is strictly idempotent
        let db2 = try DatabaseService(inMemory: false, customPath: tempPath)
        #expect((try await db2.fetchDailyEvaluation(for: "2026-12-19"))?.nocturnalRespiratoryRate == 15.25)
    }

    @Test("0x6A nocturnal respiratory rate flows into SleepEpisodeRecord, ReadinessContributors.respiratoryRateScore, and raw reprocessing")
    func testRespiratoryRate0x6AFlowsIntoReadinessAndReprocess() async throws {
        let dbService = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: dbService)

        func makeSleepPeriod0x6A(ringDs: UInt32, hrBpm: Double, breathByte: UInt8) -> RingEvent {
            let body = Data([
                UInt8(clamping: Int(round(hrBpm * 2.0))),
                0, 0, 0,
                breathByte, // breathRatePerMin = Double(breathByte) / 8.0
                8, 1, 1, 0, 0
            ])
            let (name, payload) = RingEvent.decodeEventBody(tag: 0x6A, body: body)
            return RingEvent(tag: 0x6A, name: name, timestampDeciseconds: ringDs, rawBody: body, payload: payload)
        }

        func makeNightEvents(startMs: Int64, baseRingDs: UInt32, breathByte: UInt8) -> [RingEvent] {
            let startUnix = UInt32(startMs / 1000)
            var unixLE = startUnix.littleEndian
            let tsBody = Data(bytes: &unixLE, count: 4)
            var events: [RingEvent] = [
                RingEvent(tag: 0x42, name: "time_sync", timestampDeciseconds: baseRingDs, rawBody: tsBody, payload: .timeSync(unixSeconds: startUnix))
            ]

            // 84 x 5-min sleep stages = 7 hours of hardware 0x4B sleep (21 packets of 4 stages)
            let stageByte: UInt8 = 0x55 // 4x light (01 01 01 01)
            for idx in 0..<21 {
                let ringDs = baseRingDs + UInt32(idx * 4 * 300 * 10)
                let body = Data([stageByte])
                let (name, payload) = RingEvent.decodeEventBody(tag: 0x4B, body: body)
                events.append(RingEvent(tag: 0x4B, name: name, timestampDeciseconds: ringDs, rawBody: body, payload: payload))
            }

            // Nocturnal 0x5D HRV samples
            for idx in 0..<12 {
                let ringDs = baseRingDs + UInt32(idx * 1800 * 10)
                let body = Data([52, 65])
                events.append(RingEvent(tag: 0x5D, name: "hrv_event", timestampDeciseconds: ringDs, rawBody: body, payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 52, averageRmssdMs: 65)])))
            }

            // Nocturnal 0x6A respiratory rate packets inside the sleep window + 1 invalid 0-brpm outlier (must be ignored)
            for idx in 0..<10 {
                let ringDs = baseRingDs + UInt32((idx + 1) * 1800 * 10)
                events.append(makeSleepPeriod0x6A(ringDs: ringDs, hrBpm: 52.0, breathByte: breathByte))
            }
            events.append(makeSleepPeriod0x6A(ringDs: baseRingDs + 3000, hrBpm: 52.0, breathByte: 0)) // 0 brpm outlier
            return events
        }

        // Night 1: 15.0 brpm (breathByte = 120 -> 120 / 8.0 = 15.0)
        let night1Start = Self.utcTimestampMs(year: 2026, month: 12, day: 18, hour: 1)
        try await coordinator.processEvents(makeNightEvents(startMs: night1Start, baseRingDs: 100_000, breathByte: 120))

        // Night 2: 18.0 brpm (breathByte = 144 -> 144 / 8.0 = 18.0, +3.0 brpm above 15.0 baseline -> excess 2.0 -> score 70)
        let night2Start = Self.utcTimestampMs(year: 2026, month: 12, day: 19, hour: 1)
        try await coordinator.processEvents(makeNightEvents(startMs: night2Start, baseRingDs: 964_000, breathByte: 144))

        let evals = try await dbService.fetchAllDailyEvaluations().sorted { $0.evaluationDate < $1.evaluationDate }
        #expect(evals.count == 2)
        #expect(evals[0].nocturnalRespiratoryRate == 15.0)
        #expect(evals[0].respiratoryRateBaseline == 15.0)
        #expect(evals[0].readinessContributors?.respiratoryRateScore == 100)

        #expect(evals[1].nocturnalRespiratoryRate == 18.0)
        let expectedBaseline2 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: 15.0, newDailyValue: 18.0, windowDays: 14.0)
        #expect(abs((evals[1].respiratoryRateBaseline ?? 0) - expectedBaseline2) < 0.001)
        #expect(evals[1].readinessContributors?.respiratoryRateScore == 70)

        let episodes = try await dbService.fetchAllSleepEpisodes().sorted { $0.startTime < $1.startTime }
        #expect(episodes.count == 2)
        #expect(episodes[0].averageRespiratoryRate == 15.0)
        #expect(episodes[1].averageRespiratoryRate == 18.0)

        // Verify reprocessStoredRawPackets reconstructs respiratory rates & scores identically from raw_ingestion_log
        let reprocessSummary = try await coordinator.reprocessStoredRawPackets(recomputeEvaluations: true)
        #expect(reprocessSummary.sleepEpisodesSynthesized == 2)
        let reprocessedEvals = try await dbService.fetchAllDailyEvaluations().sorted { $0.evaluationDate < $1.evaluationDate }
        #expect(reprocessedEvals[0].nocturnalRespiratoryRate == 15.0)
        #expect(reprocessedEvals[1].nocturnalRespiratoryRate == 18.0)
        #expect(reprocessedEvals[1].readinessContributors?.respiratoryRateScore == 70)
    }

    @Test("SyncCoordinator persists last 0x42 ring-clock anchor across restarts and clears on clearPersistedClockAnchor")
    func testPersistentClockAnchorAcrossRestartsAndClear() async throws {
        let suiteName = "org.openring.test.clockAnchor.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let anchorRingDs: UInt32 = 500_000
        let anchorUnixSec: UInt32 = UInt32(Self.utcTimestampMs(year: 2026, month: 12, day: 20, hour: 6) / 1000)

        // Session 1: Receive 0x42 anchor -> persists to UserDefaults
        let db1 = try DatabaseService(inMemory: true)
        let coord1 = SyncCoordinator(database: db1, userDefaults: UserDefaults(suiteName: suiteName)!)
        var unixLE = anchorUnixSec.littleEndian
        let timeSyncEvent = RingEvent(
            tag: 0x42,
            name: "time_sync",
            timestampDeciseconds: anchorRingDs,
            rawBody: Data(bytes: &unixLE, count: 4),
            payload: .timeSync(unixSeconds: anchorUnixSec)
        )
        try await coord1.processEvent(timeSyncEvent)
        #expect(await coord1.anchorRingDeciseconds == anchorRingDs)
        #expect(await coord1.anchorUnixSeconds == anchorUnixSec)

        // Session 2: Fresh SyncCoordinator sharing the same UserDefaults suite loads anchor automatically without new 0x42
        let db2 = try DatabaseService(inMemory: true)
        let coord2 = SyncCoordinator(database: db2, userDefaults: UserDefaults(suiteName: suiteName)!)
        #expect(await coord2.anchorRingDeciseconds == anchorRingDs)
        #expect(await coord2.anchorUnixSeconds == anchorUnixSec)

        // Ingest an HRV sample +600s (+6000 ds) after anchor with NO 0x42 in this session
        let hrvEvent = RingEvent(
            tag: 0x5D,
            name: "hrv_event",
            timestampDeciseconds: anchorRingDs + 6_000,
            rawBody: Data([54, 68]),
            payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 54, averageRmssdMs: 68)])
        )
        try await coord2.processEvent(hrvEvent)
        let expectedMs = Int64(anchorUnixSec) * 1000 + 600_000
        let samples = try await db2.fetchBiometrics(from: expectedMs - 1000, to: expectedMs + 1000)
        #expect(samples.count == 1)
        #expect(samples[0].timestamp == expectedMs)

        // Clear anchor (simulating 0x13 ring reboot / Full Re-Sync) -> Session 3 must start unanchored
        await coord2.clearPersistedClockAnchor()
        #expect(await coord2.anchorRingDeciseconds == nil)
        #expect(await coord2.anchorUnixSeconds == nil)

        let db3 = try DatabaseService(inMemory: true)
        let coord3 = SyncCoordinator(database: db3, userDefaults: UserDefaults(suiteName: suiteName)!)
        #expect(await coord3.anchorRingDeciseconds == nil)
        #expect(await coord3.anchorUnixSeconds == nil)
    }

    @Test("v0.5 structural tags 0x44, 0x49, 0x4C, 0x4F, 0x6F, 0x70 are recognized in RawTagSummary and ingested cleanly")
    func testV05RecognizedRawTagMetadataAndIngestion() async throws {
        let expected: [(UInt8, String)] = [
            (0x44, "ibi_event"),
            (0x49, "sleep_summary_1"),
            (0x4C, "sleep_summary_2"),
            (0x4F, "sleep_summary_3"),
            (0x6F, "spo2_event"),
            (0x70, "spo2_smoothed")
        ]
        for (tag, name) in expected {
            let meta = RawTagSummary.tagMetadata(for: tag)
            #expect(meta.name == name)
            #expect(meta.isRecognized == true)
        }

        let db = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: db)
        let rawBodies: [(UInt8, Data)] = [
            (0x44, Data([0xE8, 0x03, 0x20, 0x03])),
            (0x49, Data([0xD7, 0x02, 0xEF, 0x00])),
            (0x4C, Data([0x70, 0x00, 0x13, 0x01, 0x4A, 0x01, 0xC5, 0x00, 0xC7, 0x01, 0x3C, 0x4F, 0x09, 0x27])),
            (0x4F, Data([0x78, 0x19, 0x14, 0x02, 0x04, 0x02, 0x00, 0x00, 0x95, 0x00, 0x00])),
            (0x6F, Data([98, 0x01])),
            (0x70, Data([97, 0x02]))
        ]
        let events = rawBodies.enumerated().map { idx, item -> RingEvent in
            let (name, payload) = RingEvent.decodeEventBody(tag: item.0, body: item.1)
            return RingEvent(tag: item.0, name: name, timestampDeciseconds: UInt32(10_000 + idx * 10), rawBody: item.1, payload: payload)
        }
        try await coordinator.processEvents(events)

        let summaries = try await db.fetchRawTagSummaries()
        #expect(summaries.count == 6)
        #expect(summaries.allSatisfy { $0.isRecognized == true })
    }

    // MARK: - v0.5.1 Sleep Stability & Respiratory Rate Inheritance Fixes

    @Test("Heuristic sleep synthesis rejects zero-sleep all-awake daytime motion clusters")
    func testHeuristicSleepRejectsAllAwakeDaytimeCluster() async throws {
        let db = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: db)

        let afternoonStartMs = Self.utcTimestampMs(year: 2026, month: 12, day: 22, hour: 15, minute: 15)
        let startUnix = UInt32(afternoonStartMs / 1000)
        let baseRingDs: UInt32 = 800_000
        var unixLE = startUnix.littleEndian
        let tsEvent = RingEvent(
            tag: 0x42,
            name: "time_sync",
            timestampDeciseconds: baseRingDs,
            rawBody: Data(bytes: &unixLE, count: 4),
            payload: .timeSync(unixSeconds: startUnix)
        )

        // 2 x 5-min daytime bins with high ACM motion (madTmean = 160 -> intensity = 0.80 > 0.30 -> Awake 100%)
        var events: [RingEvent] = [tsEvent]
        for idx in 0..<2 {
            let ds = baseRingDs + UInt32(idx * 300 * 10)
            let acm = SleepAcmPeriod(madTmean: 160, madMax: 240, madIqr: 80, angleTmean: 10, angleMax: 20, angleIqr: 5)
            events.append(RingEvent(
                tag: 0x72,
                name: "sleep_acm_period",
                timestampDeciseconds: ds,
                rawBody: Data(repeating: 0, count: 12),
                payload: .sleepAcmPeriod(acm)
            ))
            events.append(RingEvent(
                tag: 0x5D,
                name: "hrv_event",
                timestampDeciseconds: ds,
                rawBody: Data([72, 38]),
                payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 72, averageRmssdMs: 38)])
            ))
        }

        try await coordinator.processEvents(events)

        let episodes = try await db.fetchAllSleepEpisodes()
        #expect(episodes.isEmpty)
    }

    @Test("fetchLatestSleepEpisode prefers primary overnight Ring Burst over newer afternoon heuristic and fetchSleepEpisode(forDate:) prefers hardware")
    func testFetchLatestAndForDatePreferHardwarePrimarySleep() async throws {
        let db = try DatabaseService(inMemory: true)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Overnight 7h Ring Burst (00:00 -> 07:00 UTC on 2026-12-22)
        let burstStart = Self.utcTimestampMs(year: 2026, month: 12, day: 22, hour: 0)
        let burstEnd = Self.utcTimestampMs(year: 2026, month: 12, day: 22, hour: 7)
        let burstEpisode = SleepEpisodeRecord(
            sessionId: "sleep_\(burstStart)",
            startTime: burstStart,
            endTime: burstEnd,
            durationSeconds: 7 * 3600,
            efficiencyRatio: 0.88,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 11_376,
            awakeSeconds: 3024,
            lowestHeartRate: 51,
            averageHeartRate: 55.0,
            averageRmssd: 64.0,
            temperatureDeviation: 0.05,
            sleepStages: [.light, .deep, .rem, .light]
        )
        try await db.saveSleepEpisode(burstEpisode)

        // Newer 20-min afternoon heuristic episode (15:05 -> 15:25 UTC on 2026-12-22)
        let napStart = Self.utcTimestampMs(year: 2026, month: 12, day: 22, hour: 15, minute: 5)
        let napEnd = Self.utcTimestampMs(year: 2026, month: 12, day: 22, hour: 15, minute: 25)
        let afternoonHeuristic = SleepEpisodeRecord(
            sessionId: "heuristic_sleep_\(napStart)",
            startTime: napStart,
            endTime: napEnd,
            durationSeconds: 20 * 60,
            efficiencyRatio: 0.50,
            deepSleepSeconds: 0,
            remSleepSeconds: 0,
            lightSleepSeconds: 600,
            awakeSeconds: 600,
            lowestHeartRate: 62,
            averageHeartRate: 66.0,
            averageRmssd: 42.0,
            temperatureDeviation: 0.0,
            sleepStages: [.awake, .light, .light, .awake]
        )
        try await db.saveSleepEpisode(afternoonHeuristic)

        // Also add a slightly longer heuristic row on the same date to verify hardware wins even when heuristic is longer
        let longHeuristic = SleepEpisodeRecord(
            sessionId: "heuristic_sleep_\(burstStart - 1_800_000)",
            startTime: burstStart - 1_800_000,
            endTime: burstEnd + 1_800_000,
            durationSeconds: 8 * 3600,
            efficiencyRatio: 0.96,
            deepSleepSeconds: 3600,
            remSleepSeconds: 3600,
            lightSleepSeconds: 20_400,
            awakeSeconds: 1200,
            lowestHeartRate: 51,
            averageHeartRate: 55.0,
            averageRmssd: 64.0,
            temperatureDeviation: 0.05,
            sleepStages: [.light, .light, .deep, .rem]
        )
        try await db.saveSleepEpisode(longHeuristic)

        let latest = try #require(try await db.fetchLatestSleepEpisode(timeZone: utc))
        #expect(latest.sessionId == burstEpisode.sessionId)

        let forDate = try #require(try await db.fetchSleepEpisode(forDate: "2026-12-22", timeZone: utc))
        #expect(forDate.sessionId == burstEpisode.sessionId)
    }

    @Test("Gen 3 0x5A + 0x76 Ring Burst inherits persisted 0x6A averageRespiratoryRate from superseded heuristic across app restarts")
    func testRingBurstInheritsRespiratoryRateAcrossRestart() async throws {
        let db = try DatabaseService(inMemory: true)

        let bedtimeStartMs = Self.utcTimestampMs(year: 2026, month: 12, day: 22, hour: 1, minute: 0)
        let bedtimeStartUnix = UInt32(bedtimeStartMs / 1000)
        let bedtimeStartDs: UInt32 = 1_000_000
        let durationSec = 7 * 3600
        let bedtimeEndDs: UInt32 = bedtimeStartDs + UInt32(durationSec * 10)
        let noonSummaryDs: UInt32 = bedtimeEndDs + 180_000 // +5h later

        // Session 1: Morning raw sync created heuristic_sleep_ with persisted 0x6A respiratory rate (15.5 brpm)
        let morningHeuristic = SleepEpisodeRecord(
            sessionId: "heuristic_sleep_\(bedtimeStartMs)",
            startTime: bedtimeStartMs,
            endTime: bedtimeStartMs + Int64(durationSec) * 1000,
            durationSeconds: durationSec,
            efficiencyRatio: 0.94,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_900,
            awakeSeconds: 1500,
            lowestHeartRate: 50,
            averageHeartRate: 54.0,
            averageRmssd: 65.0,
            temperatureDeviation: 0.05,
            sleepStages: Array(repeating: .light, count: 84),
            averageRespiratoryRate: 15.5
        )
        try await db.saveSleepEpisode(morningHeuristic)

        // Session 2: Fresh SyncCoordinator (simulating app restart -> empty in-memory nocturnalRespiratorySamples!)
        // receives ONLY 0x42 + 0x76 + 0x5A Ring Burst (no new 0x6A packets).
        let freshCoordinator = SyncCoordinator(database: db)

        var unixLE = bedtimeStartUnix.littleEndian
        let timeSyncEvent = RingEvent(
            tag: 0x42,
            name: "time_sync",
            timestampDeciseconds: bedtimeStartDs,
            rawBody: Data(bytes: &unixLE, count: 4),
            payload: .timeSync(unixSeconds: bedtimeStartUnix)
        )

        var bedtimeBody = Data(count: 8)
        bedtimeBody.withUnsafeMutableBytes { ptr in
            ptr.storeBytes(of: bedtimeStartDs.littleEndian, toByteOffset: 0, as: UInt32.self)
            ptr.storeBytes(of: bedtimeEndDs.littleEndian, toByteOffset: 4, as: UInt32.self)
        }
        let bedtimeEvent = RingEvent(
            tag: 0x76,
            name: "bedtime_period",
            timestampDeciseconds: noonSummaryDs,
            rawBody: bedtimeBody,
            payload: .bedtimePeriod(BedtimePeriod(startRingDeciseconds: bedtimeStartDs, endRingDeciseconds: bedtimeEndDs))
        )

        var burstEvents: [RingEvent] = [timeSyncEvent, bedtimeEvent]
        // 16 chunks x 52 x 30s = 832 slots (~6h 56m)
        for pktIdx in UInt8(0)..<16 {
            let stages = Array(repeating: SleepStage.light, count: 52)
            let chunk = SleepPhaseDataChunk(packetIndex: pktIdx, stages30s: stages, trailingPaddingSlots: 0)
            var body = Data([pktIdx])
            body.append(Data(repeating: 0x55, count: 13))
            burstEvents.append(RingEvent(
                tag: 0x5A,
                name: "sleep_phase_data",
                timestampDeciseconds: noonSummaryDs,
                rawBody: body,
                payload: .sleepPhaseDataChunk(chunk)
            ))
        }

        try await freshCoordinator.processEvents(burstEvents)

        let episodes = try await db.fetchAllSleepEpisodes()
        #expect(episodes.count == 1)
        let upgraded = try #require(episodes.first)
        #expect(upgraded.sessionId == "sleep_\(bedtimeStartMs)")
        #expect(upgraded.averageRespiratoryRate == 15.5)

        let eval = try #require(try await db.fetchLatestDailyEvaluation())
        #expect(eval.nocturnalRespiratoryRate == 15.5)
        #expect(eval.readinessContributors?.respiratoryRateScore == 100)
    }

    @Test("v6_ai_synthesis_metadata persists aiSynthesisGeneratedAt & aiSynthesisSource and preserves them across DailyEvaluationEngine updates")
    func testV6AISynthesisMetadataPersistenceAndPreservation() async throws {
        let db = try DatabaseService(inMemory: true)
        let evalEngine = DailyEvaluationEngine(database: db)

        let wakeMs = Self.utcTimestampMs(year: 2026, month: 12, day: 23, hour: 7)
        let startMs = wakeMs - 7 * 3600 * 1000
        let evalDate = DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: wakeMs)

        // Save initial evaluation with morning raw_sensors AI synthesis metadata
        let morningSynthAt: Int64 = wakeMs + 3_600_000
        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: evalDate,
            readinessScore: 92,
            sleepScore: 84,
            rhrBaseline: 52.0,
            hrvBaseline: 40.0,
            aiSynthesisMarkdown: "Morning raw sensors coaching",
            aiModelTag: "Qwen3-4B-Q4_K_M",
            aiSynthesisGeneratedAt: morningSynthAt,
            aiSynthesisSource: "raw_sensors",
            generatedAt: morningSynthAt
        ))

        let roundTripped = try #require(try await db.fetchDailyEvaluation(for: evalDate))
        #expect(roundTripped.aiSynthesisGeneratedAt == morningSynthAt)
        #expect(roundTripped.aiSynthesisSource == "raw_sensors")

        // Afternoon Ring Burst episode arrives and re-evaluates the day -> must preserve morning AI metadata
        let burstEpisode = SleepEpisodeRecord(
            sessionId: "sleep_\(startMs)",
            startTime: startMs,
            endTime: wakeMs,
            durationSeconds: 7 * 3600,
            efficiencyRatio: 0.91,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 48,
            averageHeartRate: 51.0,
            averageRmssd: 42.0,
            temperatureDeviation: 0.0,
            sleepStages: Array(repeating: .light, count: 84)
        )
        let (updatedEval, _) = try await evalEngine.evaluateSleepSession(burstEpisode)
        let refreshed = try #require(updatedEval)
        #expect(refreshed.aiSynthesisMarkdown == "Morning raw sensors coaching")
        #expect(refreshed.aiSynthesisGeneratedAt == morningSynthAt)
        #expect(refreshed.aiSynthesisSource == "raw_sensors")
    }

    // MARK: - v0.7 Daily Steps Counter (v7_activity_steps) Tests

    @Test("v7_activity_steps migration is idempotent, updates DatabaseStats.activityCount, recognizes 0x50, and enforces 0x50 > 0x47 precedence")
    func testV7ActivityStepsMigrationStatsAndPrecedence() async throws {
        #expect(RawTagSummary.tagMetadata(for: 0x50) == ("activity_info", true))

        let tempPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("openring-v7-activity-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: tempPath)
            try? FileManager.default.removeItem(atPath: "\(tempPath)-wal")
            try? FileManager.default.removeItem(atPath: "\(tempPath)-shm")
        }

        let db1 = try DatabaseService(inMemory: false, customPath: tempPath)
        let minuteMs = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 10, minute: 0)

        // 1. motion_0x47 written first
        let motionFallback = ActivityIntervalRecord(
            timestampMs: minuteMs,
            metValue: 2.0,
            estimatedSteps: 30,
            activeSeconds: 45,
            activeCalories: 1.5,
            source: "motion_0x47"
        )
        try await db1.saveActivityIntervals([motionFallback])
        #expect((try await db1.fetchDatabaseStats()).activityCount == 1)
        #expect((try await db1.fetchAllActivityIntervals()).first == motionFallback)

        // 2. activity_0x50 arrives for the same minute -> MUST upgrade motion_0x47
        let metInterval = ActivityIntervalRecord(
            timestampMs: minuteMs,
            metValue: 3.5,
            estimatedSteps: 98,
            activeSeconds: 60,
            activeCalories: 3.06,
            source: "activity_0x50"
        )
        try await db1.saveActivityIntervals([metInterval])
        let afterUpgrade = try #require((try await db1.fetchAllActivityIntervals()).first)
        #expect(afterUpgrade == metInterval)

        // 3. Subsequent motion_0x47 for the same minute MUST NOT downgrade activity_0x50
        let staleMotion = ActivityIntervalRecord(
            timestampMs: minuteMs,
            metValue: 1.6,
            estimatedSteps: 10,
            activeSeconds: 20,
            activeCalories: 0.4,
            source: "motion_0x47"
        )
        try await db1.saveActivityIntervals([staleMotion])
        let afterStaleMotion = try #require((try await db1.fetchAllActivityIntervals()).first)
        #expect(afterStaleMotion == metInterval)
        #expect(afterStaleMotion.source == "activity_0x50")

        // 4. Re-opening DB verifies v7_activity_steps migration is strictly idempotent
        let db2 = try DatabaseService(inMemory: false, customPath: tempPath)
        #expect((try await db2.fetchDatabaseStats()).activityCount == 1)
        #expect((try await db2.fetchAllActivityIntervals()).first == metInterval)
    }

    @Test("SyncCoordinator ingests calibrated 0x50 active pairs + day-level 0x50 precedence over 0x47 and multi-day summaries")
    func testSyncCoordinatorIngestsRealCaptured0x50AndDailyActivitySummaries() async throws {
        let db = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: db)
        let utc = TimeZone(secondsFromGMT: 0)!

        let completionTask = Task<SyncCompletionEvent?, Never> {
            for await event in coordinator.syncCompletions {
                return event
            }
            return nil
        }

        // Day 1: 2026-12-23 anchored at 03:00 UTC
        let day1BaseMs = Self.utcTimestampMs(year: 2026, month: 12, day: 23, hour: 3, minute: 0)
        let day1Unix = UInt32(day1BaseMs / 1000)
        let baseRingDs: UInt32 = 1_000_000
        var unixLE = day1Unix.littleEndian
        let tsEvent = RingEvent(
            tag: 0x42,
            name: "time_sync",
            timestampDeciseconds: baseRingDs,
            rawBody: Data(bytes: &unixLE, count: 4),
            payload: .timeSync(unixSeconds: day1Unix)
        )

        // Overnight 03:00 UTC motion_0x47 noise on Day 1 -> MUST be excluded from Day 1 summary once 0x50 is present!
        let walkBody = Data([0x7b, 0x25, 0xaf, 0x00, 0x0e, 0x04])
        let (walkName, walkPayload) = RingEvent.decodeEventBody(tag: 0x47, body: walkBody)
        let nightNoise0x47 = RingEvent(
            tag: 0x47,
            name: walkName,
            timestampDeciseconds: baseRingDs,
            rawBody: walkBody,
            payload: walkPayload
        )

        // Real captured 14-byte quiet Gen 3 0x50 payload at 09:00 UTC -> 0 steps, 6 active mins
        let quietOffsetDs: UInt32 = UInt32(6 * 3600 * 10)
        let quiet0x50Bytes = Data([0x1a, 0x0e, 0x0e, 0x10, 0x0d, 0x0e, 0x0d, 0x0e, 0x0e, 0x0e, 0x10, 0x10, 0x10, 0x17])
        let (quietName, quietPayload) = RingEvent.decodeEventBody(tag: 0x50, body: quiet0x50Bytes)
        let quietEvent = RingEvent(
            tag: 0x50,
            name: quietName,
            timestampDeciseconds: baseRingDs + quietOffsetDs,
            rawBody: quiet0x50Bytes,
            payload: quietPayload
        )

        // Real captured Dec 23 25-byte walking 0x50 payload starting at 10:50 UTC (spans hours 10 & 11) -> 1,088 steps, peak 7.9 MET
        let walk0x50OffsetDs: UInt32 = UInt32((7 * 3600 + 50 * 60) * 10) // 03:00 + 7h50m = 10:50 UTC
        let dec23WalkBytes = Data([12, 13, 12, 12, 12, 13, 74, 12, 209, 50, 83, 19, 143, 37, 76, 26, 100, 35, 53, 26, 70, 26, 208, 79, 72])
        let (walk50Name, walk50Payload) = RingEvent.decodeEventBody(tag: 0x50, body: dec23WalkBytes)
        let walk50Event = RingEvent(
            tag: 0x50,
            name: walk50Name,
            timestampDeciseconds: baseRingDs + walk0x50OffsetDs,
            rawBody: dec23WalkBytes,
            payload: walk50Payload
        )

        // Day 2: 2026-12-24 at 08:00 UTC with ONLY motion_0x47 (2 x 30s walking in same minute -> fallback active!)
        let day2OffsetDs: UInt32 = UInt32(29 * 3600 * 10) // 2026-12-23 03:00 + 29h = 2026-12-24 08:00 UTC
        let day2Walk1 = RingEvent(tag: 0x47, name: walkName, timestampDeciseconds: baseRingDs + day2OffsetDs, rawBody: walkBody, payload: walkPayload)
        let day2Walk2 = RingEvent(tag: 0x47, name: walkName, timestampDeciseconds: baseRingDs + day2OffsetDs + 300, rawBody: walkBody, payload: walkPayload)

        try await coordinator.processEvents([tsEvent, nightNoise0x47, quietEvent, walk50Event, day2Walk1, day2Walk2])

        let completion = try #require(await completionTask.value)
        #expect(completion.eventsProcessed == 6)

        // Verify Day 1 summary: strictly from authoritative activity_0x50 (zero 3 AM phantom steps!)
        let day1 = try #require(try await db.fetchDailyActivitySummary(forDate: "2026-12-23", stepGoal: 8_000, timeZone: utc))
        #expect(day1.usesActivityMetPackets == true)
        #expect(day1.totalSteps == 1_088)
        #expect(day1.hourlySteps.count == 24)
        #expect(day1.hourlySteps[3] == 0) // 3 AM motion_0x47 noise completely excluded on 0x50 day!
        #expect(day1.hourlySteps[9] == 0) // quiet 14B 0x50 has 0 steps (6 active mins)
        // Walking 0x50 starts at 10:50: minuteOffsets 6(74), 8(209) fall in hour 10 -> 283 steps; remaining 805 in hour 11
        #expect(day1.hourlySteps[10] == 283)
        #expect(day1.hourlySteps[11] == 805)
        #expect(abs(day1.peakMet - 7.9) < 0.01)
        #expect(day1.totalActiveMinutes == 6 + 9) // 6 active from quiet 14B + 9 active (>=1.5 MET) from walking 25B
        #expect(day1.highActivityMinutes == 1) // 7.9 MET high-intensity minute
        #expect(day1.activeCalories > 0 && day1.activeCalories < 100.0) // realistic calories for 1,088 steps
        #expect(abs(day1.estimatedDistanceMeters - SignalProcessor.estimateDistanceMeters(steps: 1_088)) < 0.01)
        #expect(day1.goalProgress > 0 && day1.goalProgress <= 1.0)

        // Verify Day 2 (0x47-only fallback day) still works with usesActivityMetPackets == false
        let expectedDay2Steps: Int
        if case .motionEvent(let m) = walkPayload {
            expectedDay2Steps = m.estimatedSteps * 2
        } else {
            expectedDay2Steps = 0
        }
        #expect(expectedDay2Steps > 0)

        let range = try await db.fetchDailyActivitySummaries(from: "2026-12-23", to: "2026-12-24", stepGoal: 8_000, timeZone: utc)
        #expect(range.count == 2)
        #expect(range[0].dateString == "2026-12-23")
        #expect(range[0].usesActivityMetPackets == true)
        #expect(range[1].dateString == "2026-12-24")
        #expect(range[1].usesActivityMetPackets == false)
        #expect(range[1].totalSteps == expectedDay2Steps)
        #expect(range[1].hourlySteps[8] == expectedDay2Steps)

        // Empty date returns nil
        #expect(try await db.fetchDailyActivitySummary(forDate: "2026-12-20", timeZone: utc) == nil)
    }

    @Test("reprocessStoredRawPackets purges stale activity_intervals via deleteAllActivityIntervals and rebuilds calibrated 0x50 losslessly")
    func testReprocessStoredRawPacketsReconstructsActivityIntervalsLosslessly() async throws {
        let db = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: db)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Seed a bogus pre-calibration 27,000-step stale row from an earlier build -> MUST be purged on reprocess!
        let staleMs = Self.utcTimestampMs(year: 2026, month: 12, day: 20, hour: 12, minute: 0)
        try await db.saveActivityIntervals([
            ActivityIntervalRecord(timestampMs: staleMs, metValue: 29.0, estimatedSteps: 27_000, activeSeconds: 60, activeCalories: 1400.0, source: "activity_0x50")
        ])
        #expect((try await db.fetchDatabaseStats()).activityCount == 1)

        let dayStartMs = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 11, minute: 0)
        let dayUnix = UInt32(dayStartMs / 1000)
        let baseRingDs: UInt32 = 2_000_000
        var unixLE = dayUnix.littleEndian
        let timeSyncBody = Data(bytes: &unixLE, count: 4)
        let dec23WalkBytes = Data([12, 13, 12, 12, 12, 13, 74, 12, 209, 50, 83, 19, 143, 37, 76, 26, 100, 35, 53, 26, 70, 26, 208, 79, 72])
        let walkBody = Data([0x7b, 0x25, 0xaf, 0x00, 0x0e, 0x04])
        let motionPeriodBody = Data([0x31, 0x02, 0x55])

        try await db.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: dayStartMs, packetType: 0x42, sequenceId: 0, framePayload: timeSyncBody, ringTimestampDecisec: Int64(baseRingDs)),
            // 0x47 at minute 0 (overlaps 0x50 minute 0 -> must lose to 0x50!)
            RawIngestionRecord(receivedTimestamp: dayStartMs + 1000, packetType: 0x47, sequenceId: 1, framePayload: walkBody, ringTimestampDecisec: Int64(baseRingDs)),
            // Calibrated 25B 0x50 walking capture (16 samples -> 1,088 steps)
            RawIngestionRecord(receivedTimestamp: dayStartMs + 2000, packetType: 0x50, sequenceId: 2, framePayload: dec23WalkBytes, ringTimestampDecisec: Int64(baseRingDs)),
            // 0x47 at minute 30 on same 0x50 day -> persisted in activity_intervals as motion_0x47, excluded from daily summary by day-level 0x50 precedence
            RawIngestionRecord(receivedTimestamp: dayStartMs + 3000, packetType: 0x47, sequenceId: 3, framePayload: walkBody, ringTimestampDecisec: Int64(baseRingDs + 30 * 60 * 10)),
            // 0x6B motion period
            RawIngestionRecord(receivedTimestamp: dayStartMs + 4000, packetType: 0x6B, sequenceId: 4, framePayload: motionPeriodBody, ringTimestampDecisec: Int64(baseRingDs + 31 * 60 * 10))
        ])

        let summary = try await coordinator.reprocessStoredRawPackets(recomputeEvaluations: false)
        #expect(summary.rawPacketsScanned == 5)
        #expect(summary.activityIntervalsUpdated == 17) // 16 calibrated 0x50 samples + 1 non-overlapping 0x47

        // Stale Dec 20 row must have been purged by deleteAllActivityIntervals()
        #expect(try await db.fetchDailyActivitySummary(forDate: "2026-12-20", timeZone: utc) == nil)

        // Dec 24 summary uses strictly authoritative 0x50 intervals -> exactly 1,088 steps
        let daily = try #require(try await db.fetchDailyActivitySummary(forDate: "2026-12-24", timeZone: utc))
        #expect(daily.usesActivityMetPackets == true)
        #expect(daily.intervalCount == 16)
        #expect(daily.totalSteps == 1_088)
        let intervals = try await db.fetchAllActivityIntervals()
        #expect(intervals.count == 17)
        #expect(intervals[0].source == "activity_0x50")
        #expect(intervals.last?.source == "motion_0x47")
    }

    // MARK: - Sleep Firmware Audit Export (Read-Only Diagnostic)

    @Test("SleepFirmwareAuditBuilder generates 3-section report surfacing Gen 3 firmware 0x49/0x4C/0x4F/0x58/0x76, raw 30s 0x5A brief awakenings erased by 5-min downsampling, and raw 30s motion")
    func testSleepFirmwareAuditBuilderComprehensive() async throws {
        let db = try DatabaseService(inMemory: true)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Empty DB sanity check
        let emptyReport = try await SleepFirmwareAuditBuilder.generateReport(from: db, timeZone: utc)
        #expect(emptyReport.nightCount == 0)
        #expect(emptyReport.firmwareSummaryCount == 0)
        #expect(emptyReport.rawPhaseBurstCount == 0)
        #expect(emptyReport.formattedText.contains("SECTION 1: OpenRing Computed Nights"))
        #expect(emptyReport.formattedText.contains("SECTION 2: Gen 3 Firmware Sleep Summaries"))
        #expect(emptyReport.formattedText.contains("SECTION 3: Raw 30-Second 0x5A Hypnogram Analysis"))

        // Anchor: 2026-12-24 07:08:00 UTC at ringDs = 1,300,800 -> matches real captured 0x76 endRingDeciseconds!
        let anchorMs = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 7, minute: 8)
        let anchorUnix = UInt32(anchorMs / 1000)
        let anchorRingDs: UInt32 = 1_300_800
        let bedtimeStartMs = anchorMs - 29_280_000 // 8h 08m earlier -> 2026-12-23 23:00:00 UTC
        var unixLE = anchorUnix.littleEndian
        let timeSyncBody = Data(bytes: &unixLE, count: 4)

        // Real captured fw 2.10.4 payloads (from EventDecoderTests)
        let summary49 = Data([0xD7, 0x02, 0xEF, 0x00]) // 727 asleep (363.5m), 239 awake (119.5m), eff=75.3%
        let summary4C = Data([0x70, 0x00, 0x13, 0x01, 0x4A, 0x01, 0xC5, 0x00, 0xC7, 0x01, 0x3C, 0x4F, 0x09, 0x27])
        let summary4F = Data([0x78, 0x19, 0x14, 0x02, 0x04, 0x02, 0x00, 0x00, 0x95, 0x00, 0x00])
        let summary58 = Data([0x49, 0x60, 0x63, 0x4C, 0x56, 0x47, 0x47]) // [73, 96, 99, 76, 86, 71, 71], mean=81.7
        let bedtime76 = Data([0x80, 0x61, 0x0F, 0x00, 0x40, 0xD9, 0x13, 0x00]) // 1,008,000..1,300,800 ds (8h 08m)

        // Helper to pack 2-bit MSB-first stages into bytes for 0x5A
        func packMSB(_ stages: [SleepStage]) -> [UInt8] {
            var bytes: [UInt8] = []
            var i = 0
            while i < stages.count {
                var byte: UInt8 = 0
                for shift in stride(from: 6, through: 0, by: -2) {
                    let s = i < stages.count ? stages[i] : .awake
                    let code: UInt8
                    switch s {
                    case .deep: code = 0
                    case .light: code = 1
                    case .rem: code = 2
                    case .awake, .unknown: code = 3
                    }
                    byte |= (code << UInt8(shift))
                    i += 1
                }
                bytes.append(byte)
            }
            return bytes
        }

        // Construct 2-chunk 0x5A burst with 1.0m onset latency + 3 brief awakenings (2.0m, 1.5m, 1.0m)
        // that are ALL completely erased by 5-minute majority-vote downsampling!
        var chunk0Stages: [SleepStage] = []
        chunk0Stages.append(contentsOf: Array(repeating: .awake, count: 2)) // Bin 0 -> 5m .light (erases 1.0m latency)
        chunk0Stages.append(contentsOf: Array(repeating: .light, count: 8))
        chunk0Stages.append(contentsOf: Array(repeating: .deep, count: 6))  // Bin 1 -> 5m .deep  (erases 2.0m wake #1)
        chunk0Stages.append(contentsOf: Array(repeating: .awake, count: 4))
        chunk0Stages.append(contentsOf: Array(repeating: .light, count: 7)) // Bin 2 -> 5m .light (erases 1.5m wake #2)
        chunk0Stages.append(contentsOf: Array(repeating: .awake, count: 3))
        chunk0Stages.append(contentsOf: Array(repeating: .rem, count: 8))   // Bin 3 -> 5m .rem   (erases 1.0m wake #3)
        chunk0Stages.append(contentsOf: Array(repeating: .awake, count: 2))

        var chunk1Stages: [SleepStage] = []
        chunk1Stages.append(contentsOf: Array(repeating: .light, count: 10)) // 12 usable slots + 3 trailing 0xFF bytes
        chunk1Stages.append(contentsOf: Array(repeating: .rem, count: 2))

        let chunk0Body = Data([0x00] + packMSB(chunk0Stages))
        let chunk1Body = Data([0x01] + packMSB(chunk1Stages) + [0xFF, 0xFF, 0xFF])

        // Raw 30s 0x72 (SleepAcmPeriod: madTmean LE at bytes 0..1) and 0x6A (motionCount at byte 6)
        func makeAcm72(madTmean: UInt16) -> Data {
            var data = Data(repeating: 0, count: 12)
            data[0] = UInt8(madTmean & 0xFF)
            data[1] = UInt8((madTmean >> 8) & 0xFF)
            return data
        }
        func makePeriod6A(motionCount: UInt8) -> Data {
            var data = Data(repeating: 0, count: 10)
            data[0] = 120 // 60.0 bpm
            data[4] = 120 // 15.0 brpm
            data[6] = motionCount
            return data
        }

        let summaryRingDs = Int64(anchorRingDs + 600) // 60s after wake
        let midNightRingDs = Int64(1_100_000)         // inside 0x76 [1_008_000..1_300_800]

        try await db.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: anchorMs, packetType: 0x42, sequenceId: 0, framePayload: timeSyncBody, ringTimestampDecisec: Int64(anchorRingDs)),
            RawIngestionRecord(receivedTimestamp: anchorMs + 1000, packetType: 0x72, sequenceId: 1, framePayload: makeAcm72(madTmean: 10), ringTimestampDecisec: midNightRingDs),
            RawIngestionRecord(receivedTimestamp: anchorMs + 1100, packetType: 0x72, sequenceId: 2, framePayload: makeAcm72(madTmean: 40), ringTimestampDecisec: midNightRingDs + 300),  // 0.20 (>0.15)
            RawIngestionRecord(receivedTimestamp: anchorMs + 1200, packetType: 0x72, sequenceId: 3, framePayload: makeAcm72(madTmean: 100), ringTimestampDecisec: midNightRingDs + 600), // 0.50 (>0.30)
            RawIngestionRecord(receivedTimestamp: anchorMs + 1300, packetType: 0x72, sequenceId: 4, framePayload: makeAcm72(madTmean: 4), ringTimestampDecisec: midNightRingDs + 900),
            RawIngestionRecord(receivedTimestamp: anchorMs + 1400, packetType: 0x6A, sequenceId: 5, framePayload: makePeriod6A(motionCount: 12), ringTimestampDecisec: midNightRingDs + 1200), // 0.40 (>0.30)
            RawIngestionRecord(receivedTimestamp: anchorMs + 1500, packetType: 0x6A, sequenceId: 6, framePayload: makePeriod6A(motionCount: 1), ringTimestampDecisec: midNightRingDs + 1500),  // 0.033
            RawIngestionRecord(receivedTimestamp: anchorMs + 2000, packetType: 0x49, sequenceId: 7, framePayload: summary49, ringTimestampDecisec: summaryRingDs),
            RawIngestionRecord(receivedTimestamp: anchorMs + 2100, packetType: 0x4C, sequenceId: 8, framePayload: summary4C, ringTimestampDecisec: summaryRingDs),
            RawIngestionRecord(receivedTimestamp: anchorMs + 2200, packetType: 0x4F, sequenceId: 9, framePayload: summary4F, ringTimestampDecisec: summaryRingDs),
            RawIngestionRecord(receivedTimestamp: anchorMs + 2300, packetType: 0x58, sequenceId: 10, framePayload: summary58, ringTimestampDecisec: summaryRingDs),
            RawIngestionRecord(receivedTimestamp: anchorMs + 2400, packetType: 0x76, sequenceId: 11, framePayload: bedtime76, ringTimestampDecisec: summaryRingDs),
            RawIngestionRecord(receivedTimestamp: anchorMs + 2500, packetType: 0x5A, sequenceId: 12, framePayload: chunk0Body, ringTimestampDecisec: summaryRingDs),
            RawIngestionRecord(receivedTimestamp: anchorMs + 2600, packetType: 0x5A, sequenceId: 13, framePayload: chunk1Body, ringTimestampDecisec: summaryRingDs)
        ])

        // Persist stored biometric samples (diluted 5-min motionIntensity < 0.30) + SleepEpisode + DailyEvaluation
        try await db.saveBiometricSamples([
            BiometricSampleRecord(timestamp: bedtimeStartMs + 3_600_000, heartRateBpm: 60.0, rmssdMs: 39.0, motionIntensity: 0.08, ppgSignalQuality: 1.0),
            BiometricSampleRecord(timestamp: bedtimeStartMs + 7_200_000, heartRateBpm: 62.0, rmssdMs: 41.0, motionIntensity: 0.02, ppgSignalQuality: 1.0)
        ])

        let episode = SleepEpisodeRecord(
            sessionId: "sleep_\(bedtimeStartMs)",
            startTime: bedtimeStartMs,
            endTime: anchorMs,
            durationSeconds: 29_280,
            efficiencyRatio: 0.785,
            deepSleepSeconds: 3360,
            remSleepSeconds: 8250,
            lightSleepSeconds: 9900,
            awakeSeconds: 5910,
            lowestHeartRate: 60,
            averageHeartRate: 61.0,
            averageRmssd: 39.5,
            temperatureDeviation: -0.10,
            sleepStages: [.light, .deep, .light, .rem, .light],
            averageRespiratoryRate: 15.0
        )
        try await db.saveSleepEpisode(episode)

        let contributors = SleepContributors(
            totalSleep: 86,
            efficiency: 92,
            deepSleep: 95,
            remSleep: 100,
            latency: 60,
            timing: 100,
            restfulness: 100
        )
        let eval = DailyEvaluationRecord(
            evaluationDate: "2026-12-24",
            readinessScore: 84,
            sleepScore: 91,
            rhrBaseline: 60.0,
            hrvBaseline: 40.0,
            temperatureBaseline: 33.4,
            sleepContributors: contributors,
            nocturnalRespiratoryRate: 15.0,
            generatedAt: anchorMs
        )
        try await db.saveDailyEvaluation(eval)

        let report = try await SleepFirmwareAuditBuilder.generateReport(from: db, timeZone: utc)
        #expect(report.nightCount == 1)
        #expect(report.firmwareSummaryCount == 5) // 0x49, 0x4C, 0x4F, 0x58, 0x76
        #expect(report.rawPhaseBurstCount == 1)

        let text = report.formattedText
        // Section 1: OpenRing computed night + 7 contributors + stored vs raw motion dilution
        #expect(text.contains("Date: 2026-12-24 | Session: sleep_\(bedtimeStartMs) (Ring Burst)"))
        #expect(text.contains("Sleep=91 [tot=86, eff=92, deep=95, rem=100, lat=60, tim=100, rest=100] | Readiness=84"))
        #expect(text.contains("Motion (stored biometric_samples, n=2): >0.30=0/2 (0.0%) | max=0.080"))
        #expect(text.contains("0x72=n=4 [>0.30:1 (25.0%), >0.15:2 (50.0%), max=0.500]"))
        #expect(text.contains("0x6A=n=2 [>0.30:1 (50.0%), >0.15:1 (50.0%), max=0.400]"))

        // Section 2: Gen 3 firmware summaries decoded accurately + raw hex
        #expect(text.contains("0x49 sleep_summary_1 | asleep=727×30s (363.5m / 6h 04m) | awake=239×30s (119.5m / 2h 00m) | total=483.0m | eff=75.3%"))
        #expect(text.contains("0x4C sleep_summary_2 | stages30s=[s0=112 (56.0m), s1=275 (137.5m), s2=330 (165.0m), s3=197 (98.5m)] | totalBed=455m (7h 35m) | lowestHR=60 bpm | effScore=79 | flags=0x09 (9) | avgRmssd=39 ms"))
        #expect(text.contains("0x4F sleep_summary_3 | bytes=[0x78, 0x19, 0x14, 0x02, 0x04, 0x02, 0x00, 0x00, 0x95, 0x00, 0x00]"))
        #expect(text.contains("0x58 sleep_summary_4 | contributors=[73, 96, 99, 76, 86, 71, 71] | unweightedMean=81.7"))
        #expect(text.contains("0x76 bedtime_period  | window=2026-12-23 23:00 -> 2026-12-24 07:08 | duration=488.0m (8h 08m)"))

        // Section 3: Raw 30s 0x5A burst exposes brief awakenings & latency erased by 5-min downsampling!
        #expect(text.contains("chunks=2 | slots30s=52 (26.0m / 0h 26m)"))
        #expect(text.contains("latency=1.0m (vs 5m=0.0m) | WASO=4.5m | briefAwakenings(0.5-2.5m)=3"))
        #expect(text.contains("Wake Transitions: raw30s=3 (8.78/hr) vs 5m-downsampled=0 (0.00/hr) | delta=-3 (-8.78/hr)"))
    }

    @Test("SleepFirmwareAuditBuilder falls back to receivedTimestamp with [unanchored] label when zero 0x42 anchors exist")
    func testSleepFirmwareAuditBuilderUnanchoredFallback() async throws {
        let db = try DatabaseService(inMemory: true)
        let utc = TimeZone(secondsFromGMT: 0)!
        let recvMs = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 8, minute: 0)
        let summary58 = Data([0x49, 0x60, 0x63, 0x4C, 0x56, 0x47, 0x47])

        try await db.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: recvMs, packetType: 0x58, sequenceId: 0, framePayload: summary58, ringTimestampDecisec: 999_000)
        ])

        let report = try await SleepFirmwareAuditBuilder.generateReport(from: db, timeZone: utc)
        #expect(report.firmwareSummaryCount == 1)
        #expect(report.formattedText.contains("[2026-12-24 08:00:00 [unanchored]]"))
        #expect(report.formattedText.contains("unweightedMean=81.7"))
    }

    // MARK: - DEC-030: v8 Migration, 0x58/0x4C Firmware Sleep Score Precedence & 0x80 Nocturnal HR Isolation

    @Test("v8_sleep_firmware_calibration migrates cleanly and round-trips BiometricSampleRecord.source and all 5 SleepEpisodeRecord DEC-030 fields")
    func testV8SleepFirmwareCalibrationRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
        let dbPath = tempDir.appendingPathComponent("openring-v8-calib-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: "\(dbPath)-wal")
            try? FileManager.default.removeItem(atPath: "\(dbPath)-shm")
        }

        let db = try DatabaseService(customPath: dbPath)
        let startMs = Self.utcTimestampMs(year: 2026, month: 12, day: 22, hour: 1, minute: 0)
        let endMs = startMs + 23_520_000

        try await db.saveBiometricSamples([
            BiometricSampleRecord(timestamp: startMs + 300_000, heartRateBpm: 59.0, rmssdMs: 42.0, motionIntensity: 0.05, ppgSignalQuality: 1.0, source: "hrv_0x5D"),
            BiometricSampleRecord(timestamp: startMs + 600_000, heartRateBpm: 45.0, rmssdMs: 95.0, motionIntensity: 0.0, ppgSignalQuality: 0.67, source: "ibi_0x80"),
            BiometricSampleRecord(timestamp: startMs + 900_000, heartRateBpm: 61.0, rmssdMs: 38.0, motionIntensity: 0.02, ppgSignalQuality: 1.0, source: nil)
        ])

        let fetchedBios = try await db.fetchBiometrics(from: startMs, to: endMs)
        #expect(fetchedBios.count == 3)
        #expect(fetchedBios[0].source == "hrv_0x5D")
        #expect(fetchedBios[1].source == "ibi_0x80")
        #expect(fetchedBios[2].source == nil)

        let fwContributors = SleepContributors(
            totalSleep: 53,
            efficiency: 74,
            deepSleep: 95,
            remSleep: 87,
            latency: 13,
            timing: 65,
            restfulness: 73
        )
        let episode = SleepEpisodeRecord(
            sessionId: "sleep_\(startMs)",
            startTime: startMs,
            endTime: endMs,
            durationSeconds: 23_520,
            efficiencyRatio: 0.824,
            deepSleepSeconds: 4650,
            remSleepSeconds: 5730,
            lightSleepSeconds: 9000,
            awakeSeconds: 4140,
            lowestHeartRate: 59,
            averageHeartRate: 61.5,
            averageRmssd: 42.0,
            temperatureDeviation: -0.05,
            sleepStages: [.light, .deep, .rem, .light],
            averageRespiratoryRate: 15.2,
            firmwareSleepScore: 63,
            firmwareContributors: fwContributors,
            rawWakeTransitionsPerHour: 3.72,
            rawLatencyMinutes: 4.0,
            rawHighMotionBurstRatio: 0.171
        )
        try await db.saveSleepEpisode(episode)

        // Re-open on-disk database to confirm v8 migration is idempotent and columns persist across restarts
        let reopened = try DatabaseService(customPath: dbPath)
        let loaded = try #require(try await reopened.fetchSleepEpisode(sessionId: "sleep_\(startMs)"))
        #expect(loaded.firmwareSleepScore == 63)
        #expect(loaded.firmwareContributors == fwContributors)
        #expect(loaded.rawWakeTransitionsPerHour == 3.72)
        #expect(loaded.rawLatencyMinutes == 4.0)
        #expect(loaded.rawHighMotionBurstRatio == 0.171)

        try await reopened.deleteAllBiometricSamples()
        #expect((try await reopened.fetchBiometrics(from: 0, to: Int64.max)).isEmpty)
    }

    @Test("DEC-030 Ring Burst with 0x58 + 0x4C produces exact firmware Sleep Score (63 on Dec 22 capture) and preserves raw 30s wake/latency/motion metrics")
    func testDec030RingBurstExactFirmwareSleepScoreAndRaw30sMetrics() async throws {
        let db = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: db)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Anchor: 2026-12-22 07:32:00 UTC at ringDs = 2,000,000; 6h 32m bedtime window (784 x 30s slots = 23,520s)
        let wakeMs = Self.utcTimestampMs(year: 2026, month: 12, day: 22, hour: 7, minute: 32)
        let wakeUnix = UInt32(wakeMs / 1000)
        let wakeRingDs: UInt32 = 2_000_000
        let bedtimeStartDs: UInt32 = wakeRingDs - 235_200 // 23,520s earlier
        let summaryRingDs: UInt32 = wakeRingDs + 600       // +60s post-wake

        var unixLE = wakeUnix.littleEndian
        let timeSyncBody = Data(bytes: &unixLE, count: 4)

        var bedtimeBody = Data(capacity: 8)
        var sLE = bedtimeStartDs.littleEndian
        var eLE = wakeRingDs.littleEndian
        withUnsafeBytes(of: &sLE) { bedtimeBody.append(contentsOf: $0) }
        withUnsafeBytes(of: &eLE) { bedtimeBody.append(contentsOf: $0) }

        // Real Dec 22 Gen 3 fw 2.10.4 0x58 vector [53, 95, 87, 74, 13, 73, 65] -> exact firmwareSleepScore = 63!
        let dec22Contributors58 = Data([53, 95, 87, 74, 13, 73, 65])
        // Real Dec 22 0x4C with firmwareSleepScore (byte 11) = 63, totalBedMinutes = 392
        let dec22Summary4C = Data([0x9B, 0x00, 0xBF, 0x00, 0x2C, 0x01, 0x8A, 0x00, 0x88, 0x01, 0x3B, 63, 0x09, 0x2A])

        // Helper to pack 2-bit MSB-first stages for 0x5A
        func packMSB(_ stages: [SleepStage]) -> [UInt8] {
            var bytes: [UInt8] = []
            var i = 0
            while i < stages.count {
                var byte: UInt8 = 0
                for shift in stride(from: 6, through: 0, by: -2) {
                    let st = i < stages.count ? stages[i] : .awake
                    let code: UInt8
                    switch st {
                    case .deep: code = 0
                    case .light: code = 1
                    case .rem: code = 2
                    case .awake, .unknown: code = 3
                    }
                    byte |= (code << UInt8(shift))
                    i += 1
                }
                bytes.append(byte)
            }
            return bytes
        }

        // Build 16 chunks of 52 slots (832 slots, capped to 784 by 0x76):
        // First 8 slots = .awake (4.0m raw 30s latency!), followed by sleep with 20 brief 2-slot (1.0m) awakenings
        // that 5-min majority-vote downsampling completely erases!
        var stages30s: [SleepStage] = Array(repeating: .awake, count: 8) // 4.0m onset latency
        while stages30s.count < 784 {
            let blockIndex = (stages30s.count - 8) / 38
            let stage: SleepStage = (blockIndex % 3 == 0) ? .deep : ((blockIndex % 3 == 1) ? .rem : .light)
            stages30s.append(contentsOf: Array(repeating: stage, count: 36))
            stages30s.append(contentsOf: Array(repeating: .awake, count: 2)) // 1.0m brief wakeup (erased in 5m bins)
        }
        stages30s = Array(stages30s.prefix(784))

        var events: [RingEvent] = []
        let (_, tsPayload) = RingEvent.decodeEventBody(tag: 0x42, body: timeSyncBody)
        events.append(RingEvent(tag: 0x42, name: "time_sync", timestampDeciseconds: wakeRingDs, rawBody: timeSyncBody, payload: tsPayload))

        // Add nocturnal 0x5D HRV samples (59 bpm, 42 ms) + raw 30s 0x72 motion packets (2 high > 0.30 out of 10 = 0.20)
        for i in 0..<10 {
            let ds = bedtimeStartDs + UInt32(i * 600) // every 60s
            var acmBody = Data(repeating: 0, count: 12)
            let mad: UInt16 = (i < 2) ? 100 : 10 // 0.50 (>0.30) vs 0.05
            acmBody[0] = UInt8(mad & 0xFF)
            acmBody[1] = UInt8((mad >> 8) & 0xFF)
            let (_, acmPayload) = RingEvent.decodeEventBody(tag: 0x72, body: acmBody)
            events.append(RingEvent(tag: 0x72, name: "sleep_acm_period", timestampDeciseconds: ds, rawBody: acmBody, payload: acmPayload))
        }
        let hrvBody = Data([59, 42, 60, 44, 61, 40])
        let (_, hrvPayload) = RingEvent.decodeEventBody(tag: 0x5D, body: hrvBody)
        events.append(RingEvent(tag: 0x5D, name: "hrv_event", timestampDeciseconds: bedtimeStartDs + 3000, rawBody: hrvBody, payload: hrvPayload))

        // Add 0x76 bedtime, 0x5A chunks, 0x58 contributors, and 0x4C summary2
        let (_, bedPayload) = RingEvent.decodeEventBody(tag: 0x76, body: bedtimeBody)
        events.append(RingEvent(tag: 0x76, name: "bedtime_period", timestampDeciseconds: summaryRingDs, rawBody: bedtimeBody, payload: bedPayload))

        var chunkIdx: UInt8 = 0
        var offset = 0
        while offset < stages30s.count {
            let end = min(offset + 52, stages30s.count)
            let body = Data([chunkIdx] + packMSB(Array(stages30s[offset..<end])))
            let (_, cPayload) = RingEvent.decodeEventBody(tag: 0x5A, body: body)
            events.append(RingEvent(tag: 0x5A, name: "sleep_phase_data", timestampDeciseconds: summaryRingDs, rawBody: body, payload: cPayload))
            chunkIdx += 1
            offset = end
        }

        let (_, c58Payload) = RingEvent.decodeEventBody(tag: 0x58, body: dec22Contributors58)
        events.append(RingEvent(tag: 0x58, name: "sleep_summary_4", timestampDeciseconds: summaryRingDs + 50, rawBody: dec22Contributors58, payload: c58Payload))
        let (_, s4CPayload) = RingEvent.decodeEventBody(tag: 0x4C, body: dec22Summary4C)
        events.append(RingEvent(tag: 0x4C, name: "sleep_summary_2", timestampDeciseconds: summaryRingDs + 100, rawBody: dec22Summary4C, payload: s4CPayload))

        try await coordinator.processEvents(events)

        let episode = try #require(try await db.fetchLatestSleepEpisode(timeZone: utc))
        #expect(episode.firmwareSleepScore == 63)
        #expect(episode.firmwareContributors == SleepContributors(
            totalSleep: 53,
            efficiency: 74,
            deepSleep: 95,
            remSleep: 87,
            latency: 13,
            timing: 65,
            restfulness: 73
        ))
        // Raw 30s metrics captured before 5-min downsampling!
        #expect(episode.rawLatencyMinutes == 4.0)
        #expect((episode.rawWakeTransitionsPerHour ?? 0.0) > 2.5)
        #expect(abs((episode.rawHighMotionBurstRatio ?? 0.0) - 0.20) < 0.001)

        // DailyEvaluationEngine must honor exact firmware Sleep Score (63) & 7 firmware contributors
        let engine = DailyEvaluationEngine(database: db)
        let (evalOpt, evaluatedEp) = try await engine.evaluateSleepSession(episode, timeZone: utc)
        let eval = try #require(evalOpt)
        #expect(eval.sleepScore == 63)
        #expect(eval.sleepContributors == episode.firmwareContributors)
        // Updating correlated vitals must preserve all 5 DEC-030 fields on sleep_episodes
        #expect(evaluatedEp.firmwareSleepScore == 63)
        #expect(evaluatedEp.rawLatencyMinutes == 4.0)
        #expect(evaluatedEp.rawHighMotionBurstRatio == episode.rawHighMotionBurstRatio)

        // Full reprocessStoredRawPackets must faithfully rebuild 0x58 + 0x4C + raw 30s metrics!
        let reprocessSummary = try await coordinator.reprocessStoredRawPackets(recomputeEvaluations: true)
        #expect(reprocessSummary.sleepEpisodesSynthesized == 1)
        let reprocessedEp = try #require(try await db.fetchLatestSleepEpisode(timeZone: utc))
        #expect(reprocessedEp.firmwareSleepScore == 63)
        #expect(reprocessedEp.firmwareContributors == episode.firmwareContributors)
        #expect(reprocessedEp.rawLatencyMinutes == 4.0)
        #expect(abs((reprocessedEp.rawHighMotionBurstRatio ?? 0.0) - 0.20) < 0.001)
        let wakeDate = DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: reprocessedEp.endTime)
        let reprocessedEval = try #require(try await db.fetchDailyEvaluation(for: wakeDate))
        #expect(reprocessedEval.sleepScore == 63)
    }

    @Test("DEC-030 nocturnal lowestHR & highMotionBurstRatio ignore noisy 0x80 (ibi_0x80) 45 bpm rows when 0x5D (hrv_0x5D) 59 bpm rows exist")
    func testDec030NocturnalLowestHrIsolates0x80From0x5D() async throws {
        let db = try DatabaseService(inMemory: true)
        let engine = DailyEvaluationEngine(database: db)
        let utc = TimeZone(secondsFromGMT: 0)!

        let startMs = Self.utcTimestampMs(year: 2026, month: 12, day: 23, hour: 1, minute: 0)
        let endMs = startMs + 7 * 3600 * 1000 // 08:00 UTC

        // 0x5D nocturnal HRV rows: true lowestHR = 59 bpm, true avgRmssd = 42 ms, 1 of 2 calm/high motion
        // PLUS 10 stray green-PPG 0x80 rows at 45 bpm / 0.0 motion that previously dragged lowestHR to 45 and diluted motion!
        var samples: [BiometricSampleRecord] = [
            BiometricSampleRecord(timestamp: startMs + 600_000, heartRateBpm: 59.0, rmssdMs: 42.0, motionIntensity: 0.02, ppgSignalQuality: 1.0, source: "hrv_0x5D"),
            BiometricSampleRecord(timestamp: startMs + 900_000, heartRateBpm: 63.0, rmssdMs: 42.0, motionIntensity: 0.45, ppgSignalQuality: 1.0, source: "hrv_0x5D")
        ]
        for i in 0..<10 {
            samples.append(BiometricSampleRecord(
                timestamp: startMs + 1_200_000 + Int64(i) * 60_000,
                heartRateBpm: 45.0,
                rmssdMs: 120.0,
                motionIntensity: 0.0,
                ppgSignalQuality: 0.33,
                source: "ibi_0x80"
            ))
        }
        try await db.saveBiometricSamples(samples)

        let episode = SleepEpisodeRecord(
            sessionId: "sleep_\(startMs)",
            startTime: startMs,
            endTime: endMs,
            durationSeconds: 7 * 3600,
            efficiencyRatio: 0.85,
            deepSleepSeconds: 4800,
            remSleepSeconds: 5400,
            lightSleepSeconds: 11_220,
            awakeSeconds: 3780,
            lowestHeartRate: 0,
            averageHeartRate: 0.0,
            averageRmssd: 0.0,
            temperatureDeviation: 0.0,
            sleepStages: [.awake, .awake, .light, .deep, .rem, .light]
        )

        let (evalOpt, updatedEp) = try await engine.evaluateSleepSession(episode, timeZone: utc)
        let eval = try #require(evalOpt)

        // Must reflect 0x5D (59 bpm, 42.0 ms) — NOT contaminated by 0x80 (45 bpm, 120 ms)!
        #expect(updatedEp.lowestHeartRate == 59)
        #expect(updatedEp.averageRmssd == 42.0)
        #expect(eval.rhrBaseline == 59.0)
        #expect(eval.hrvBaseline == 42.0)

        // Restfulness penalty should reflect 0x5D high-motion ratio (1/2 = 0.50 -> penalty 35*(0.50-0.05) = 15.75 -> restfulness 84),
        // NOT 1/12 = 0.083 diluted by 10 stray 0x80 rows!
        let contributors = try #require(eval.sleepContributors)
        #expect(contributors.restfulness == 84)
    }

    // MARK: - v0.8 / v9_workout_sessions: Migration, Crash-Safe Checkpointing, Cascade Delete & Reprocess Isolation

    @Test("v9_workout_sessions migrates idempotently, checkpoints incrementally without cascading HR samples, supports crash recovery, isolates raw reprocessing, and cascade-deletes cleanly")
    func testV9WorkoutSessionsLifecycleAndReprocessIsolation() async throws {
        // 1. Verify 0x73 & 0x74 promoted to Recognized in RawTagSummary
        let meta73 = RawTagSummary.tagMetadata(for: 0x73)
        #expect(meta73.name == "ehr_trace_event")
        #expect(meta73.isRecognized == true)
        let meta74 = RawTagSummary.tagMetadata(for: 0x74)
        #expect(meta74.name == "ehr_acm_intensity_event")
        #expect(meta74.isRecognized == true)

        // Verify all 8 ring-safe WorkoutActivityType cases
        #expect(WorkoutActivityType.allCases.count == 8)

        let tempDir = FileManager.default.temporaryDirectory
        let dbPath = tempDir.appendingPathComponent("openring-v9-workouts-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: "\(dbPath)-wal")
            try? FileManager.default.removeItem(atPath: "\(dbPath)-shm")
        }

        let utc = TimeZone(secondsFromGMT: 0)!
        let db = try DatabaseService(customPath: dbPath)

        // 2. Start active workout and incrementally checkpoint 2 HR sample batches (proves ON CONFLICT DO UPDATE preserves batch 1!)
        let day1Start = Self.utcTimestampMs(year: 2026, month: 12, day: 23, hour: 17, minute: 0)
        let sessionId = "workout_\(day1Start)"
        let initialSession = WorkoutSessionRecord(
            sessionId: sessionId,
            activityType: .running,
            status: .active,
            startTime: day1Start,
            maxHrUsed: 188,
            source: "live_0x22",
            lastCheckpointedAt: day1Start
        )
        try await db.saveWorkoutSession(initialSession)

        let batch1Samples = [
            WorkoutHRSampleRecord(sessionId: sessionId, timestampMs: day1Start + 6_000, heartRateBpm: 128, ibiMs: 468, signalQuality: 0.95, hrZone: 2),
            WorkoutHRSampleRecord(sessionId: sessionId, timestampMs: day1Start + 12_000, heartRateBpm: 145, ibiMs: nil, signalQuality: 0.90, hrZone: 3)
        ]
        let checkpoint1 = WorkoutSessionRecord(
            sessionId: sessionId,
            activityType: .running,
            status: .paused,
            startTime: day1Start,
            activeDurationSeconds: 12,
            pausedDurationSeconds: 0,
            pauseIntervals: [WorkoutPauseInterval(pausedAtMs: day1Start + 12_000, resumedAtMs: nil)],
            maxHrUsed: 188,
            averageHeartRate: 136.5,
            maxHeartRate: 145,
            minHeartRate: 128,
            sampleCount: 2,
            zoneBreakdown: HRZoneBreakdown(zone2Seconds: 6, zone3Seconds: 6),
            estimatedCalories: 3.0,
            source: "live_0x22",
            lastCheckpointedAt: day1Start + 12_000
        )
        try await db.checkpointWorkoutSession(checkpoint1, newSamples: batch1Samples)

        // Simulate app relaunch crash recovery on reopened on-disk database
        let reopened = try DatabaseService(customPath: dbPath)
        let recovered = try #require(try await reopened.fetchActiveWorkoutSession())
        #expect(recovered.sessionId == sessionId)
        #expect(recovered.status == .paused)
        #expect(recovered.pauseIntervals.count == 1)
        #expect(recovered.pauseIntervals[0].resumedAtMs == nil)
        #expect(recovered.maxHrUsed == 188)

        // Checkpoint batch 2 and mark completed -> batch 1 samples MUST still be present!
        let day1End = day1Start + 2_580_000 // 43m elapsed (42m active, 1m paused)
        let batch2Samples = [
            WorkoutHRSampleRecord(sessionId: sessionId, timestampMs: day1Start + 120_000, heartRateBpm: 162, ibiMs: nil, signalQuality: 0.92, hrZone: 4),
            WorkoutHRSampleRecord(sessionId: sessionId, timestampMs: day1Start + 180_000, heartRateBpm: 174, ibiMs: nil, signalQuality: 0.88, hrZone: 5)
        ]
        let completedSession = WorkoutSessionRecord(
            sessionId: sessionId,
            activityType: .running,
            status: .completed,
            startTime: day1Start,
            endTime: day1End,
            activeDurationSeconds: 2_520,
            pausedDurationSeconds: 60,
            pauseIntervals: [WorkoutPauseInterval(pausedAtMs: day1Start + 12_000, resumedAtMs: day1Start + 72_000)],
            maxHrUsed: 188,
            averageHeartRate: 154.0,
            maxHeartRate: 174,
            minHeartRate: 128,
            sampleCount: 4,
            zoneBreakdown: HRZoneBreakdown(zone1Seconds: 120, zone2Seconds: 360, zone3Seconds: 600, zone4Seconds: 1_080, zone5Seconds: 360),
            estimatedCalories: 410.0,
            source: "live_0x22",
            notes: "Tempo intervals, crisp air",
            lastCheckpointedAt: day1End
        )
        try await reopened.checkpointWorkoutSession(completedSession, newSamples: batch2Samples)

        #expect(try await reopened.fetchActiveWorkoutSession() == nil)
        let allSamples = try await reopened.fetchWorkoutHRSamples(sessionId: sessionId)
        #expect(allSamples.count == 4)
        #expect(allSamples.map(\.heartRateBpm) == [128, 145, 162, 174])
        #expect(allSamples[0].ibiMs == 468)
        #expect(allSamples[3].hrZone == 5)

        // Add a second completed workout on Dec 24 and verify date filtering + availableDates + DatabaseStats.workoutCount
        let day2Start = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 8, minute: 30)
        let session2 = WorkoutSessionRecord(
            sessionId: "workout_\(day2Start)",
            activityType: .cycling,
            status: .completed,
            startTime: day2Start,
            endTime: day2Start + 1_800_000,
            activeDurationSeconds: 1_800,
            maxHrUsed: 188,
            averageHeartRate: 141.0,
            maxHeartRate: 164,
            minHeartRate: 108,
            sampleCount: 1,
            zoneBreakdown: HRZoneBreakdown(zone2Seconds: 600, zone3Seconds: 900, zone4Seconds: 300),
            estimatedCalories: 280.0,
            source: "mock_0x22"
        )
        try await reopened.saveWorkoutSession(session2)

        #expect(try await reopened.fetchWorkoutAvailableDates(timeZone: utc) == ["2026-12-23", "2026-12-24"])
        let dec23Workouts = try await reopened.fetchWorkoutSessions(forDate: "2026-12-23", timeZone: utc)
        #expect(dec23Workouts.count == 1)
        #expect(dec23Workouts[0].notes == "Tempo intervals, crisp air")
        #expect(dec23Workouts[0].zoneBreakdown.totalSeconds == 2_520)
        #expect(dec23Workouts[0].zoneBreakdown.seconds(forZone: 4) == 1_080)
        #expect(abs(dec23Workouts[0].zoneBreakdown.fraction(forZone: 4) - (1080.0 / 2520.0)) < 1e-6)
        #expect((try await reopened.fetchDatabaseStats()).workoutCount == 2)

        // 3. Reprocess stored raw packets -> MUST NEVER touch workout_sessions or workout_hr_samples!
        let coordinator = SyncCoordinator(database: reopened)
        var unixLE = UInt32(day2Start / 1000).littleEndian
        let tsBody = Data(bytes: &unixLE, count: 4)
        try await reopened.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: day2Start, packetType: 0x42, sequenceId: 0, framePayload: tsBody, ringTimestampDecisec: 1_000_000),
            RawIngestionRecord(receivedTimestamp: day2Start + 1000, packetType: 0x46, sequenceId: 1, framePayload: Data([0x14, 0x0D]), ringTimestampDecisec: 1_000_000)
        ])
        _ = try await coordinator.reprocessStoredRawPackets(recomputeEvaluations: false)
        #expect((try await reopened.fetchAllWorkoutSessions(includeIncomplete: true)).count == 2)
        #expect((try await reopened.fetchWorkoutHRSamples(sessionId: sessionId)).count == 4)

        // 4. Delete session 1 -> MUST cascade-delete its 4 HR samples while keeping session 2 intact!
        try await reopened.deleteWorkoutSession(sessionId: sessionId)
        #expect((try await reopened.fetchWorkoutHRSamples(sessionId: sessionId)).isEmpty)
        #expect((try await reopened.fetchAllWorkoutSessions()).count == 1)
        #expect((try await reopened.fetchDatabaseStats()).workoutCount == 1)
    }

    // MARK: - v0.9 / v10_spo2_and_stress: Overnight SpO2, Single-Pass Daytime Stress & Reprocess Isolation

    @Test("v10_spo2_and_stress persists SpO2 samples, aggregates >=5 overnight readings with zero Readiness penalty, and rebuilds via reprocess while preserving workouts")
    func testV10SpO2PersistenceEvaluationAndReprocessIsolation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
        let dbPath = tempDir.appendingPathComponent("openring-v10-spo2-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: "\(dbPath)-wal")
            try? FileManager.default.removeItem(atPath: "\(dbPath)-shm")
        }

        let utc = TimeZone(secondsFromGMT: 0)!
        let db = try DatabaseService(customPath: dbPath)

        let nightStart = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 0, minute: 0)
        let nightEnd = nightStart + 7 * 3600 * 1000 // 07:00 UTC

        // Seed calm nocturnal biometrics
        try await db.saveBiometricSamples([
            BiometricSampleRecord(timestamp: nightStart + 3_600_000, heartRateBpm: 54.0, rmssdMs: 62.0, motionIntensity: 0.02, ppgSignalQuality: 1.0, source: "hrv_0x5D")
        ])

        let baseEpisode = SleepEpisodeRecord(
            sessionId: "sleep_\(nightStart)",
            startTime: nightStart,
            endTime: nightEnd,
            durationSeconds: 7 * 3600,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 11_880,
            awakeSeconds: 2520,
            lowestHeartRate: 0,
            averageHeartRate: 0,
            averageRmssd: 0,
            temperatureDeviation: 0
        )

        // 1. Fewer than 5 SpO2 samples -> MUST return nil overnight SpO2 summary (guard against noisy partial readings)
        try await db.saveSpO2Samples([
            SpO2SampleRecord(timestamp: nightStart + 600_000, spo2Percent: 98.0, qualityOrFlags: 1, tag: 0x6F),
            SpO2SampleRecord(timestamp: nightStart + 1_200_000, spo2Percent: 97.0, qualityOrFlags: 1, tag: 0x6F),
            SpO2SampleRecord(timestamp: nightStart + 1_800_000, spo2Percent: 99.0, qualityOrFlags: 1, tag: 0x6F)
        ])
        #expect((try await db.fetchDatabaseStats()).spo2Count == 3)

        let engine = DailyEvaluationEngine(database: db)
        let (evalFewOpt, epFew) = try await engine.evaluateSleepSession(baseEpisode, timeZone: utc)
        let evalFew = try #require(evalFewOpt)
        #expect(epFew.averageSpO2 == nil)
        #expect(epFew.breathingRegularityTier == nil)
        #expect(evalFew.overnightSpO2Average == nil)
        let baselineReadinessWithoutSpO2 = evalFew.readinessScore

        // 2. Add 4 more SpO2 samples (7 total >= 5) -> aggregates avg/min/count/tier with ZERO Readiness score penalty!
        try await db.saveSpO2Samples([
            SpO2SampleRecord(timestamp: nightStart + 2_400_000, spo2Percent: 98.0, qualityOrFlags: 1, tag: 0x6F),
            SpO2SampleRecord(timestamp: nightStart + 3_000_000, spo2Percent: 96.0, qualityOrFlags: 1, tag: 0x6F),
            SpO2SampleRecord(timestamp: nightStart + 3_600_000, spo2Percent: 98.0, qualityOrFlags: 1, tag: 0x6F),
            SpO2SampleRecord(timestamp: nightStart + 4_200_000, spo2Percent: 98.0, qualityOrFlags: 1, tag: 0x70)
        ])
        let (evalWithSpO2Opt, epWithSpO2) = try await engine.evaluateSleepSession(baseEpisode, timeZone: utc)
        let evalWithSpO2 = try #require(evalWithSpO2Opt)
        #expect(epWithSpO2.spo2SampleCount == 7)
        #expect(epWithSpO2.lowestSpO2 == 96.0)
        #expect(abs((epWithSpO2.averageSpO2 ?? 0.0) - (684.0 / 7.0)) < 0.15)
        #expect(epWithSpO2.breathingRegularityTier == .optimal)
        #expect(evalWithSpO2.overnightSpO2Average == epWithSpO2.averageSpO2)
        #expect(evalWithSpO2.breathingRegularityTier == .optimal)
        // DEC-024 invariant: overnight SpO2 NEVER alters Readiness Score
        #expect(evalWithSpO2.readinessScore == baselineReadinessWithoutSpO2)

        // 3. Reopen on-disk database -> verify v10 columns round-trip cleanly across restart
        let reopened = try DatabaseService(customPath: dbPath)
        let loadedEp = try #require(try await reopened.fetchSleepEpisode(sessionId: baseEpisode.sessionId))
        #expect(loadedEp.spo2SampleCount == 7)
        #expect(loadedEp.lowestSpO2 == 96.0)
        #expect(loadedEp.breathingRegularityTier == .optimal)
        let loadedEval = try #require(try await reopened.fetchDailyEvaluation(for: "2026-12-24"))
        #expect(loadedEval.overnightSpO2Average == epWithSpO2.averageSpO2)
        #expect(loadedEval.breathingRegularityTier == .optimal)

        // 4. Reprocess stored raw 0x6F packets -> rebuilds spo2_samples cleanly AND keeps workout_sessions untouched!
        let workoutStart = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 12, minute: 0)
        try await reopened.saveWorkoutSession(WorkoutSessionRecord(
            sessionId: "workout_preserve_\(workoutStart)",
            activityType: .running,
            status: .completed,
            startTime: workoutStart,
            endTime: workoutStart + 1_800_000,
            activeDurationSeconds: 1_800,
            averageHeartRate: 152.0,
            estimatedCalories: 310.0
        ))

        let anchorUnix = UInt32(nightStart / 1000)
        var unixLE = anchorUnix.littleEndian
        let tsBody = Data(bytes: &unixLE, count: 4)
        // Multi-sample 0x6F payload: headerFlag=0x01 followed by 5 valid SpO2 readings [98, 97, 98, 99, 97] + 0xFF pad
        let spo2RawBody = Data([0x01, 98, 97, 98, 99, 97, 0xFF])
        try await reopened.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: nightStart, packetType: 0x42, sequenceId: 0, framePayload: tsBody, ringTimestampDecisec: 500_000),
            RawIngestionRecord(receivedTimestamp: nightStart + 1000, packetType: 0x6F, sequenceId: 1, framePayload: spo2RawBody, ringTimestampDecisec: 506_000)
        ])

        let coordinator = SyncCoordinator(database: reopened)
        _ = try await coordinator.reprocessStoredRawPackets(recomputeEvaluations: false)

        let rebuiltSpO2 = try await reopened.fetchAllSpO2Samples()
        #expect(rebuiltSpO2.count == 5)
        #expect(rebuiltSpO2.map(\.spo2Percent) == [98.0, 97.0, 98.0, 99.0, 97.0])
        #expect((try await reopened.fetchAllWorkoutSessions()).count == 1)
    }

    @Test("DatabaseService.fetchDaytimeStressSummary & fetchDaytimeStressSummaries exclude sleep, workouts, and MET >= 2.0 activity minutes")
    func testDaytimeStressSinglePassAndExclusionGuards() async throws {
        let db = try DatabaseService(inMemory: true)
        let utc = TimeZone(secondsFromGMT: 0)!

        // Personal baselines: RHR = 56 bpm, HRV = 60 ms, Temp = 33.6 C
        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: "2026-12-23",
            readinessScore: 84,
            sleepScore: 80,
            rhrBaseline: 56.0,
            hrvBaseline: 60.0,
            temperatureBaseline: 33.6,
            generatedAt: 1_000
        ))

        let day1Start = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 0, minute: 0)
        let sleepStart = day1Start
        let sleepEnd = day1Start + 7 * 3600 * 1000 // 00:00..07:00 UTC sleep
        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "sleep_\(sleepStart)",
            startTime: sleepStart,
            endTime: sleepEnd,
            durationSeconds: 7 * 3600,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 11_880,
            awakeSeconds: 2520,
            lowestHeartRate: 56,
            averageHeartRate: 58.0,
            averageRmssd: 60.0,
            temperatureDeviation: 0.0
        ))

        // Active workout 12:00..12:45 UTC (high HR 165 bpm -> MUST be excluded, never flagged as Stressed!)
        let workoutStart = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 12, minute: 0)
        let workoutEnd = workoutStart + 45 * 60 * 1000
        try await db.saveWorkoutSession(WorkoutSessionRecord(
            sessionId: "workout_\(workoutStart)",
            activityType: .running,
            status: .completed,
            startTime: workoutStart,
            endTime: workoutEnd,
            activeDurationSeconds: 2700,
            averageHeartRate: 165.0,
            estimatedCalories: 420.0
        ))

        // Active brisk walk minute at 14:00 UTC (MET 4.2 >= 2.0 -> MUST be excluded!)
        let briskWalkMs = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 14, minute: 0)
        try await db.saveActivityIntervals([
            ActivityIntervalRecord(timestampMs: briskWalkMs, metValue: 4.2, estimatedSteps: 110, activeSeconds: 60, activeCalories: 5.0, source: "activity_0x50")
        ])

        // Daytime biometrics:
        // - 02:00 UTC (inside sleep -> excluded)
        // - 09:00 UTC (calm restored: HR 58 bpm, HRV 78 ms -> Restored)
        // - 12:15 UTC (inside workout: HR 168 bpm, HRV 12 ms -> excluded!)
        // - 14:00 UTC (brisk walk MET 4.2: HR 125 bpm, HRV 18 ms -> excluded!)
        // - 16:00 UTC (calm desk stress: HR 92 bpm, HRV 18 ms -> Stressed)
        let morningCalmMs = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 9, minute: 5)
        let afternoonStressMs = Self.utcTimestampMs(year: 2026, month: 12, day: 24, hour: 16, minute: 5)
        try await db.saveBiometricSamples([
            BiometricSampleRecord(timestamp: sleepStart + 2 * 3600 * 1000, heartRateBpm: 55.0, rmssdMs: 70.0, motionIntensity: 0.0, ppgSignalQuality: 1.0, source: "hrv_0x5D"),
            BiometricSampleRecord(timestamp: morningCalmMs, heartRateBpm: 58.0, rmssdMs: 78.0, motionIntensity: 0.02, ppgSignalQuality: 1.0, source: "ibi_0x80"),
            BiometricSampleRecord(timestamp: workoutStart + 15 * 60 * 1000, heartRateBpm: 168.0, rmssdMs: 12.0, motionIntensity: 0.05, ppgSignalQuality: 1.0, source: "ibi_0x80"),
            BiometricSampleRecord(timestamp: briskWalkMs + 10_000, heartRateBpm: 125.0, rmssdMs: 18.0, motionIntensity: 0.05, ppgSignalQuality: 1.0, source: "ibi_0x80"),
            BiometricSampleRecord(timestamp: afternoonStressMs, heartRateBpm: 92.0, rmssdMs: 18.0, motionIntensity: 0.02, ppgSignalQuality: 1.0, source: "ibi_0x80")
        ])

        let summary = try await db.fetchDaytimeStressSummary(forDate: "2026-12-24", timeZone: utc)
        // Only the 09:00 and 16:00 calm non-workout, non-sleep, non-MET>=2.0 buckets should survive!
        #expect(summary.validBucketCount == 2)
        #expect(summary.restoredMinutes == 15)
        #expect(summary.stressedMinutes == 15)
        #expect(summary.totalTrackedMinutes == 30)

        let multiDay = try await db.fetchDaytimeStressSummaries(from: "2026-12-23", to: "2026-12-24", timeZone: utc)
        #expect(multiDay.count == 1)
        #expect(multiDay[0].dateString == "2026-12-24")
        #expect(multiDay[0].validBucketCount == 2)
    }

    // MARK: - v1.0 Native Apple Encryption at Rest & 100,000-Sample On-Disk WAL Scale Verification

    @Test("v1.0 SQLite open flags, file protection metadata, and 100,000-sample on-disk WAL scale benchmark (< 250 MB/yr, < 50 ms 30d query)")
    func testV10NativeEncryptionFlagsAnd100kOnDiskWALScaleBenchmark() async throws {
        // 1. Verify SQLite open flags include native Apple Data Protection on iOS and remain WAL-safe
        let onDiskFlags = DatabaseService.sqliteOpenFlags(inMemory: false)
        #expect((onDiskFlags & SQLITE_OPEN_READWRITE) != 0)
        #expect((onDiskFlags & SQLITE_OPEN_CREATE) != 0)
        #expect((onDiskFlags & SQLITE_OPEN_FULLMUTEX) != 0)
        #if os(iOS)
        #expect((onDiskFlags & SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION) != 0)
        #endif

        // 2. Open a real on-disk temporary SQLite WAL database
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openring-v1-scale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let dbPath = tempDir.appendingPathComponent("openring-scale.sqlite").path

        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: false, customPath: dbPath, logger: logger)

        // 3. Insert 100,000 5-minute biometric samples (~347 days, ~1 full year) in 10,000-row batches
        let baseTs: Int64 = 1_767_225_600_000 // 2026-01-01T00:00:00Z
        let intervalMs: Int64 = 300_000 // 5 minutes
        let totalSamples = 100_000
        let batchSize = 10_000

        for batchStart in stride(from: 0, to: totalSamples, by: batchSize) {
            var batch: [BiometricSampleRecord] = []
            batch.reserveCapacity(batchSize)
            for idx in batchStart..<(batchStart + batchSize) {
                batch.append(BiometricSampleRecord(
                    timestamp: baseTs + Int64(idx) * intervalMs,
                    heartRateBpm: 54.0 + Double(idx % 25),
                    rmssdMs: 42.0 + Double(idx % 30),
                    motionIntensity: Double(idx % 10) * 0.05,
                    ppgSignalQuality: 0.95,
                    source: "hrv_0x5D"
                ))
            }
            try await db.saveBiometricSamples(batch)
        }

        // Insert 3,000 representative 30-day rolling raw packets
        var rawBatch: [RawIngestionRecord] = []
        rawBatch.reserveCapacity(3_000)
        let payload = Data([0x6C, 0x42, 0x3D, 0x2C, 0x3A, 0x52, 0x14, 0x0C, 0x18, 0x0C, 0x18, 0x8A, 0x36, 0x36])
        for seq in 1...3_000 {
            rawBatch.append(RawIngestionRecord(
                receivedTimestamp: baseTs + Int64(seq) * 60_000,
                packetType: 0x60,
                sequenceId: seq,
                framePayload: payload,
                ringTimestampDecisec: Int64(seq) * 600
            ))
        }
        try await db.saveRawPackets(rawBatch)
        try await db.checkpointWAL()

        let stats = try await db.fetchDatabaseStats()
        #expect(stats.biometricCount == totalSamples)
        #expect(stats.rawPacketCount == 3_000)
        #expect(!stats.protectionLevel.isEmpty)
        // Strict < 250 MB/yr NFR budget (256,000 KB); 100k samples + 3k raw packets should sit ~8-20 MB
        #expect(stats.sizeKB > 100)
        #expect(stats.sizeKB < 256_000, "Expected on-disk WAL DB < 250 MB/yr budget, got \(stats.sizeKB) KB")

        // 4. Verify 30-day range query latency over 100,000 on-disk rows (< 50 ms)
        let queryEnd = baseTs + Int64(totalSamples - 1) * intervalMs
        let queryStart = queryEnd - (30 * 86_400 * 1_000)
        let t0 = ContinuousClock.now
        let windowSamples = try await db.fetchBiometrics(from: queryStart, to: queryEnd)
        let elapsed = ContinuousClock.now - t0
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15

        #expect(windowSamples.count >= 8_600)
        #expect(elapsedMs < 50.0, "30-day range query over 100,000 on-disk rows took \(String(format: "%.2f", elapsedMs)) ms (expected < 50 ms)")
    }
}
