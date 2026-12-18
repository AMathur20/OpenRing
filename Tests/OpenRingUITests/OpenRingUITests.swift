import Foundation
import Testing
import OpenRingCore
import OpenRingStorage
import OpenRingAI
@testable import OpenRingUI

@Suite("OpenRingUI ViewModel Tests")
struct OpenRingUITests {

    // MARK: - Helpers

    private func wakeTimestampMs(forDate dateString: String, hour: Int = 7, minute: Int = 0) throws -> Int64 {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.timeZone = .current
        let date = try #require(formatter.date(from: "\(dateString) \(String(format: "%02d:%02d", hour, minute))"))
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    // MARK: - DashboardViewModel Tests

    @Test("DashboardViewModel.refresh(for:) loads real non-zero vitals from SleepEpisodeRecord + DailyEvaluationRecord")
    @MainActor
    func testDashboardRefreshLoadsRealVitalsFromSQLite() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = DashboardViewModel(database: db)

        let targetDate = "2026-06-15"
        let wakeMs = try wakeTimestampMs(forDate: targetDate, hour: 7, minute: 0)
        let startMs = wakeMs - Int64(8 * 3600 * 1000)

        let episode = SleepEpisodeRecord(
            sessionId: "sleep_\(targetDate)",
            startTime: startMs,
            endTime: wakeMs,
            durationSeconds: 28_800,
            efficiencyRatio: 0.91,
            deepSleepSeconds: 6_600,
            remSleepSeconds: 5_400,
            lightSleepSeconds: 14_400,
            awakeSeconds: 2_400,
            lowestHeartRate: 48,
            averageHeartRate: 53.0,
            averageRmssd: 78.4,
            temperatureDeviation: -0.12
        )
        try await db.saveSleepEpisode(episode)

        let evaluation = DailyEvaluationRecord(
            evaluationDate: targetDate,
            readinessScore: 89,
            sleepScore: 87,
            rhrBaseline: 52.0,
            hrvBaseline: 64.0,
            temperatureBaseline: 36.2,
            aiSynthesisMarkdown: nil,
            aiModelTag: nil,
            generatedAt: wakeMs
        )
        try await db.saveDailyEvaluation(evaluation)

        await vm.refresh(for: targetDate)

        #expect(vm.hasEvaluation)
        #expect(vm.evaluationDate == targetDate)
        #expect(vm.readinessScore == 89)
        #expect(vm.rhrValue == 48)
        #expect(vm.rhrBaseline == 52)
        #expect(vm.rhrDeltaString == "-4 bpm")
        #expect(vm.rhrStatus == .optimal)

        #expect(vm.hrvValue == 78)
        #expect(vm.hrvBaseline == 64)
        #expect(vm.hrvStatus == .optimal)

        #expect(vm.sleepEfficiencyPct == 91)
        #expect(vm.sleepEfficiency == 91)
        #expect(vm.sleepEfficiencyStatus == .optimal)

        #expect(abs(vm.tempDeviation - (-0.12)) < 0.001)
        #expect(vm.tempStatus == .nominal)
    }

    @Test("DashboardViewModel telemetry update reflects live ring battery")
    @MainActor
    func testDashboardTelemetryUpdate() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = DashboardViewModel(database: db)

        vm.updateBLEState(.connected(authenticated: true))
        vm.updateTelemetry(RingTelemetry(batteryPercent: 83, firmwareVersion: "3.0.1"))

        #expect(vm.bleState == .connected(authenticated: true))
        #expect(vm.ringBattery == 83)
        #expect(vm.batteryPercent == 83)
    }

    // MARK: - SleepViewModel Tests

    @Test("SleepViewModel.refresh() renders persisted hardware sleep stages directly (300s/epoch)")
    @MainActor
    func testSleepViewModelHardwareStages() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SleepViewModel(database: db)

        let startMs: Int64 = 1_750_000_000_000
        let hardwareStages: [SleepStage] = [.awake, .light, .deep, .deep, .rem, .light]
        let episode = SleepEpisodeRecord(
            sessionId: "hw_sleep_1",
            startTime: startMs,
            endTime: startMs + Int64(hardwareStages.count * 300 * 1000),
            durationSeconds: hardwareStages.count * 300,
            efficiencyRatio: 0.88,
            deepSleepSeconds: 600,
            remSleepSeconds: 300,
            lightSleepSeconds: 600,
            awakeSeconds: 300,
            lowestHeartRate: 49,
            averageHeartRate: 54.0,
            averageRmssd: 68.0,
            temperatureDeviation: 0.05,
            sleepStages: hardwareStages
        )
        try await db.saveSleepEpisode(episode)

        await vm.refresh()

        #expect(vm.hasSleepSession)
        #expect(vm.isUsingHardwareStages == true)
        #expect(vm.hypnogramEpochs.count == hardwareStages.count)
        #expect(vm.hypnogramEpochs.map(\.stage) == hardwareStages)

        // Verify 5-minute (300s) spacing from episode.startTime
        for (idx, epoch) in vm.hypnogramEpochs.enumerated() {
            let expected = Double(startMs) / 1000.0 + Double(idx) * 300.0
            #expect(abs(epoch.timestamp.timeIntervalSince1970 - expected) < 0.001)
        }
    }

    @Test("SleepViewModel.refresh() falls back to heuristic classification when sleepStages is nil")
    @MainActor
    func testSleepViewModelHeuristicFallback() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SleepViewModel(database: db)

        let startMs: Int64 = 1_750_100_000_000
        let episode = SleepEpisodeRecord(
            sessionId: "heuristic_sleep_1",
            startTime: startMs,
            endTime: startMs + 28_800_000,
            durationSeconds: 28_800,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 7_200,
            remSleepSeconds: 5_760,
            lightSleepSeconds: 12_960,
            awakeSeconds: 2_880,
            lowestHeartRate: 46,
            averageHeartRate: 50.0,
            averageRmssd: 72.0,
            temperatureDeviation: -0.05,
            sleepStages: nil
        )
        try await db.saveSleepEpisode(episode)

        let samples = [
            BiometricSampleRecord(timestamp: startMs + 300_000, heartRateBpm: 60.0, rmssdMs: 40.0, motionIntensity: 0.40, ppgSignalQuality: 0.95),
            BiometricSampleRecord(timestamp: startMs + 600_000, heartRateBpm: 45.0, rmssdMs: 80.0, motionIntensity: 0.02, ppgSignalQuality: 0.98),
            BiometricSampleRecord(timestamp: startMs + 900_000, heartRateBpm: 55.0, rmssdMs: 65.0, motionIntensity: 0.10, ppgSignalQuality: 0.96),
            BiometricSampleRecord(timestamp: startMs + 1_200_000, heartRateBpm: 50.0, rmssdMs: 70.0, motionIntensity: 0.10, ppgSignalQuality: 0.97)
        ]
        try await db.saveBiometricSamples(samples)

        await vm.refresh()

        #expect(vm.hasSleepSession)
        #expect(vm.isUsingHardwareStages == false)
        #expect(vm.hypnogramEpochs.map(\.stage) == [.awake, .deep, .rem, .light])
    }

    // MARK: - CoachViewModel Tests

    @Test("CoachViewModel exposes MockInferenceBackend simulated status and streams/persists synthesis")
    @MainActor
    func testCoachViewModelSimulatedStatusAndStreamingPersistence() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let logger = DiagnosticLogger(capacity: 50)
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let inferenceService = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)
        let vm = CoachViewModel(database: db, inferenceService: inferenceService)

        let targetDate = "2026-06-15"
        let evaluation = DailyEvaluationRecord(
            evaluationDate: targetDate,
            readinessScore: 84,
            sleepScore: 86,
            rhrBaseline: 51.0,
            hrvBaseline: 63.0,
            temperatureBaseline: 36.3,
            aiSynthesisMarkdown: nil,
            aiModelTag: nil,
            generatedAt: 1_750_000_000_000
        )
        try await db.saveDailyEvaluation(evaluation)

        await vm.refresh(for: targetDate)

        #expect(vm.hasEvaluation)
        #expect(vm.isSimulated == true)
        #expect(vm.modelTag == "simulated-mock-v0.1")
        #expect(vm.backendDisplayName.contains("Simulated AI"))
        #expect(vm.synthesisText.isEmpty)

        await vm.generateSynthesis()

        #expect(!vm.isGenerating)
        #expect(vm.errorMessage == nil)
        #expect(!vm.synthesisText.isEmpty)

        // Verify persisted back into SQLite for the exact date
        let persisted = try #require(try await db.fetchDailyEvaluation(for: targetDate))
        #expect(persisted.aiSynthesisMarkdown == vm.synthesisText)
        #expect(persisted.aiModelTag == "simulated-mock-v0.1")
    }

    // MARK: - SettingsViewModel Tests

    @Test("SettingsViewModel validates/imports 16-byte hex key into BLEEngine and rejects malformed hex")
    @MainActor
    func testSettingsKeyImportValidationAndBLEEngineUpdate() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let logger = DiagnosticLogger(capacity: 50)
        let initialKey = Data(repeating: 0xAA, count: 16)
        let bleEngine = BLEEngine(authKey: initialKey, logger: logger)
        let testKeyStore = KeychainAuthKeyStore(
            service: "org.openring.auth.uitests.\(UUID().uuidString)",
            account: "test_key"
        )
        defer { try? testKeyStore.deleteKey() }

        let vm = SettingsViewModel(
            database: db,
            bleEngine: bleEngine,
            keyStore: testKeyStore,
            diagnosticLogger: logger
        )

        await vm.loadCurrentAuthKey()
        #expect(vm.currentKeyHex == OuraAuthCrypto.dataToHexString(initialKey))

        // Reject malformed hex without mutating BLEEngine
        vm.importKeyInput = "not-valid-hex"
        let badResult = await vm.importSecretKey()
        #expect(badResult == false)
        #expect(vm.keyStatusMessage?.contains("Invalid key") == true)
        #expect(await bleEngine.currentAuthKey() == initialKey)

        // Accept valid 32-char hex and update BLEEngine
        let validHex = "0102030405060708090a0b0c0d0e0f10"
        vm.importKeyInput = validHex
        let okResult = await vm.importSecretKey()
        #expect(okResult == true)
        #expect(vm.currentKeyHex == validHex)
        #expect(await bleEngine.currentAuthKey() == OuraAuthCrypto.hexStringToData(validHex))

        // Provision 0x24 while disconnected fails cleanly with informative message
        let provisionResult = await vm.provisionKeyToRing(generateNew: false)
        #expect(provisionResult == false)
        #expect(vm.keyStatusMessage?.contains("0x24") == true)
    }

    @Test("SettingsViewModel loads rawTagSummaries, DiagnosticLogger entries, AI status, and discovered rings")
    @MainActor
    func testSettingsDiagnosticsRawTagInspectorAndAIStatus() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let inferenceService = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)

        let vm = SettingsViewModel(
            database: db,
            inferenceService: inferenceService,
            diagnosticLogger: logger
        )

        // Seed recognized (0x5D) and unrecognized .raw (0x44, 0x99) packets into raw_ingestion_log
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        try await db.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: nowMs, packetType: 0x5D, sequenceId: 1, framePayload: Data([0x01, 0x02, 0x36, 0x40])),
            RawIngestionRecord(receivedTimestamp: nowMs + 100, packetType: 0x5D, sequenceId: 2, framePayload: Data([0x03, 0x04, 0x35, 0x42])),
            RawIngestionRecord(receivedTimestamp: nowMs + 200, packetType: 0x44, sequenceId: 3, framePayload: Data([0xAA, 0xBB, 0xCC])),
            RawIngestionRecord(receivedTimestamp: nowMs + 300, packetType: 0x99, sequenceId: 4, framePayload: Data([0xDE, 0xAD]))
        ])

        await logger.log(.ble, level: .info, "Test BLE diagnostic entry")
        await logger.log(.sync, level: .warning, "Test Sync diagnostic entry")

        await vm.refresh()

        // Honest AI & offline posture checks
        #expect(vm.aiIsSimulated == true)
        #expect(vm.aiModelTag == "simulated-mock-v0.1")
        #expect(vm.aiBackendDisplayName.contains("Simulated AI"))
        #expect(vm.zeroNetworkVerified == false)
        #expect(vm.networkPostureDetail.contains("Sandbox Audit Pending Phase 8"))

        // Raw Event Tag Inspector checks
        #expect(vm.rawTagSummaries.count == 3)
        let hrvSummary = try #require(vm.rawTagSummaries.first(where: { $0.tag == 0x5D }))
        #expect(hrvSummary.count == 2)
        #expect(hrvSummary.isRecognized == true)

        let ibiSummary = try #require(vm.rawTagSummaries.first(where: { $0.tag == 0x44 }))
        #expect(ibiSummary.count == 1)
        #expect(ibiSummary.isRecognized == false)

        let unknownSummary = try #require(vm.rawTagSummaries.first(where: { $0.tag == 0x99 }))
        #expect(unknownSummary.isRecognized == false)
        #expect(vm.recentRawEvents.count == 4)

        // DiagnosticLogger filtering & clearing
        #expect(vm.diagnosticEntries.contains(where: { $0.message == "Test BLE diagnostic entry" }))
        await vm.selectLogSubsystem(.sync)
        #expect(vm.diagnosticEntries.count == 1)
        #expect(vm.diagnosticEntries.first?.subsystem == .sync)

        await vm.clearDiagnostics()
        #expect(vm.diagnosticEntries.isEmpty)

        // Discovered ring deduplication & RSSI sorting
        let id1 = UUID()
        let id2 = UUID()
        vm.recordDiscoveredRing(DiscoveredRing(id: id1, name: "Oura Gen3 A", rssi: -75))
        vm.recordDiscoveredRing(DiscoveredRing(id: id2, name: "Oura Gen3 B", rssi: -55))
        vm.recordDiscoveredRing(DiscoveredRing(id: id1, name: "Oura Gen3 A", rssi: -48))
        #expect(vm.discoveredRings.count == 2)
        #expect(vm.discoveredRings[0].id == id1)
        #expect(vm.discoveredRings[0].rssi == -48)
    }

    @Test("SettingsViewModel.updateSyncStatus toggles isSyncing and formats syncProgressText")
    @MainActor
    func testSettingsSyncStatusUpdates() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SettingsViewModel(database: db)

        #expect(vm.isSyncing == false)
        #expect(vm.syncProgressText == nil)

        vm.updateSyncStatus(
            HistorySyncStatus(
                isSyncing: true,
                pagesCompleted: 3,
                eventsReceived: 48,
                bytesRemaining: 2_560,
                lastSyncedRingTimestamp: 120_000
            )
        )
        #expect(vm.isSyncing == true)
        #expect(vm.syncProgressText == "Page 3 • 48 events • 2.5 KB left")

        vm.updateSyncStatus(
            HistorySyncStatus(
                isSyncing: true,
                pagesCompleted: 4,
                eventsReceived: 64,
                bytesRemaining: nil,
                lastSyncedRingTimestamp: 140_000
            )
        )
        #expect(vm.isSyncing == true)
        #expect(vm.syncProgressText == "Page 4 • 64 events")

        vm.updateSyncStatus(
            HistorySyncStatus(
                isSyncing: false,
                pagesCompleted: 4,
                eventsReceived: 64,
                bytesRemaining: 0,
                lastSyncedRingTimestamp: 140_000
            )
        )
        #expect(vm.isSyncing == false)
        #expect(vm.syncProgressText == nil)
    }

    @Test("SettingsViewModel.refreshDatabaseStats populates totalTemperatureSamples and totalBiometricSamples")
    @MainActor
    func testSettingsRefreshDatabaseStatsPopulatesTemperatureCount() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SettingsViewModel(database: db)

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        try await db.saveBiometricSamples([
            BiometricSampleRecord(timestamp: nowMs, heartRateBpm: 62.0, rmssdMs: 48.0, motionIntensity: 0.0, ppgSignalQuality: 0.9)
        ])
        try await db.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: nowMs, rawCelsius: 36.4, baselineOffsetCelsius: 0.1),
            TemperatureTelemetryRecord(timestamp: nowMs + 60_000, rawCelsius: 36.5, baselineOffsetCelsius: 0.2),
            TemperatureTelemetryRecord(timestamp: nowMs + 120_000, rawCelsius: 36.3, baselineOffsetCelsius: 0.0)
        ])

        await vm.refreshDatabaseStats()

        #expect(vm.totalBiometricSamples == 1)
        #expect(vm.totalTemperatureSamples == 3)
    }

    // MARK: - TypewriterTextCard Markdown Tests

    @Test("TypewriterTextCard.formattedAttributedText renders inline Markdown and preserves paragraph newlines")
    func testTypewriterMarkdownRenderingAndNewlines() {
        let raw = "Your **resting HR** is *optimal* today.\n\nProtocol: focus on `Zone 2` aerobic work."
        let formatted = TypewriterTextCard.formattedAttributedText(for: raw)
        let rendered = String(formatted.characters)

        #expect(!rendered.contains("**"))
        #expect(!rendered.contains("*"))
        #expect(!rendered.contains("`"))
        #expect(rendered == "Your resting HR is optimal today.\n\nProtocol: focus on Zone 2 aerobic work.")
    }

    @Test("TypewriterTextCard.formattedAttributedText handles partial unclosed mid-stream Markdown safely")
    func testTypewriterPartialMidStreamMarkdownFallback() {
        let partial = "Your **HRV is"
        let formatted = TypewriterTextCard.formattedAttributedText(for: partial)
        let rendered = String(formatted.characters)

        #expect(!rendered.isEmpty)
        #expect(rendered.contains("HRV is"))
    }
}
