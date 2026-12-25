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

    // MARK: - Theme & Presentation Helpers (Ported from TestRunner)

    @Test("Theme physiological recovery tier titles and HypnogramEpoch stage mapping")
    func testThemeTierTitlesAndHypnogramEpochMapping() {
        #expect(Theme.scoreTierTitle(for: 95) == "Optimal Recovery")
        #expect(Theme.scoreTierTitle(for: 85) == "Optimal Recovery")
        #expect(Theme.scoreTierTitle(for: 80) == "Good Recovery")
        #expect(Theme.scoreTierTitle(for: 70) == "Good Recovery")
        #expect(Theme.scoreTierTitle(for: 65) == "Moderate Strain")
        #expect(Theme.scoreTierTitle(for: 55) == "Moderate Strain")
        #expect(Theme.scoreTierTitle(for: 50) == "Critical Recovery")
        #expect(Theme.scoreTierTitle(for: 20) == "Critical Recovery")

        #expect(Theme.sleepTierTitle(for: 90) == "Optimal Sleep")
        #expect(Theme.sleepTierTitle(for: 75) == "Good Rest")
        #expect(Theme.sleepTierTitle(for: 60) == "Fair Rest")
        #expect(Theme.sleepTierTitle(for: 40) == "Fragmented Sleep")

        let now = Date()
        let deepEpoch = HypnogramEpoch(timestamp: now, stage: .deep)
        let lightEpoch = HypnogramEpoch(timestamp: now, stage: .light)
        let remEpoch = HypnogramEpoch(timestamp: now, stage: .rem)
        let awakeEpoch = HypnogramEpoch(timestamp: now, stage: .awake)

        #expect(deepEpoch.stageIndex == 0)
        #expect(lightEpoch.stageIndex == 1)
        #expect(remEpoch.stageIndex == 2)
        #expect(awakeEpoch.stageIndex == 3)
        #expect(deepEpoch.stageTitle == "Deep Sleep")
        #expect(lightEpoch.stageTitle == "Light Sleep")
        #expect(remEpoch.stageTitle == "REM Sleep")
        #expect(awakeEpoch.stageTitle == "Awake")
    }

    @Test("TemperatureUnit defaults to US Fahrenheit and converts absolute & delta values accurately")
    func testTemperatureUnitDefaultsAndConversions() {
        let previous = UserDefaults.standard.string(forKey: TemperatureUnit.defaultsKey)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: TemperatureUnit.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: TemperatureUnit.defaultsKey)
            }
        }

        // Default when unset is US Fahrenheit
        UserDefaults.standard.removeObject(forKey: TemperatureUnit.defaultsKey)
        #expect(TemperatureUnit.current == .fahrenheit)

        // Absolute temperature formatting (32.0 °C == 89.6 °F)
        #expect(TemperatureUnit.fahrenheit.formatAbsolute(32.0) == "89.6 °F")
        #expect(TemperatureUnit.celsius.formatAbsolute(32.0) == "32.0 °C")

        // Signed delta formatting must scale by 9/5 WITHOUT adding 32 (+0.50 °C == +0.90 °F)
        #expect(TemperatureUnit.fahrenheit.formatDelta(0.50) == "+0.90 °F")
        #expect(TemperatureUnit.celsius.formatDelta(0.50) == "+0.50 °C")
        #expect(TemperatureUnit.fahrenheit.formatDelta(-0.25) == "-0.45 °F")
        #expect(TemperatureUnit.celsius.formatDelta(-0.25) == "-0.25 °C")

        // Labels & symbols
        #expect(TemperatureUnit.fahrenheit.symbol == "°F")
        #expect(TemperatureUnit.celsius.symbol == "°C")
        #expect(TemperatureUnit.fahrenheit.displayName == "°F")
        #expect(TemperatureUnit.celsius.displayName == "°C")
        #expect(TemperatureUnit.fahrenheit.baselineZeroLabel == "Baseline: 0.00 °F")
        #expect(TemperatureUnit.celsius.baselineZeroLabel == "Baseline: 0.00 °C")

        // UserDefaults switching
        UserDefaults.standard.set(TemperatureUnit.celsius.rawValue, forKey: TemperatureUnit.defaultsKey)
        #expect(TemperatureUnit.current == .celsius)
    }

    @Test("OpenRingVersion exposes canonical v1.0 app version, release tag, and GitHub release URL")
    func testOpenRingVersionMetadata() {
        #expect(OpenRingVersion.appVersion == "1.0.0")
        #expect(OpenRingVersion.releaseTag == "v1.0")
        #expect(OpenRingVersion.githubRepoURL.absoluteString == "https://github.com/AMathur20/OpenRing")
        #expect(OpenRingVersion.githubReleaseURL.absoluteString == "https://github.com/AMathur20/OpenRing/releases/tag/v1.0")
    }

    @Test("SettingsViewModel observes live LLMInferenceService runtime snapshots without app restart")
    @MainActor
    func testSettingsLiveEdgeAIRuntimeSnapshotObservation() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)

        let tempModelsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openring-uitest-models-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempModelsDir) }
        let testSuiteName = "org.openring.uitests.models.\(UUID().uuidString)"
        let testDefaults = try #require(UserDefaults(suiteName: testSuiteName))
        defer { testDefaults.removePersistentDomain(forName: testSuiteName) }

        let downloadManager = ModelDownloadManager(
            modelsDirectory: tempModelsDir,
            userDefaults: testDefaults,
            backupExcluder: { _ in },
            logger: logger
        )

        let vm = SettingsViewModel(
            database: db,
            keyStore: InMemoryAuthKeyStore(),
            inferenceService: service,
            modelDownloadManager: downloadManager,
            diagnosticLogger: logger
        )
        defer { vm.stopObservingAIStatus() }

        vm.startObservingAIStatus()
        await vm.loadAIStatus()

        #expect(vm.isSimulatedBackend == true)
        #expect(vm.aiModelTag == "simulated-mock-v0.1")
        #expect(vm.compactEdgeAIEngineSummary == "Simulated Fallback · Download Qwen3")

        // Apply an on-device Qwen3-4B runtime snapshot and verify live state & compact summary update
        let standardSnapshot = EdgeAIRuntimeSnapshot(
            isSimulated: false,
            modelTag: EdgeModelCatalog.qwen3Standard.modelTag,
            backendDisplayName: "On-Device llama.cpp Metal GPU (Qwen3 4B)",
            isLoaded: true,
            activeModelDescriptor: EdgeModelCatalog.qwen3Standard,
            isRuntimeCompiledWithLlamaCpp: true
        )
        vm.applyRuntimeSnapshot(standardSnapshot)

        #expect(vm.isSimulatedBackend == false)
        #expect(vm.aiIsSimulated == false)
        #expect(vm.aiModelTag == "Qwen3-4B-Q4_K_M")
        #expect(vm.activeEdgeModelDescriptor == EdgeModelCatalog.qwen3Standard)
        #expect(vm.compactEdgeAIEngineSummary == "On-Device · Qwen3-4B")

        // Verify live transition back to Simulated Mock via LLMInferenceService.configureActiveModel(nil, nil)
        await service.configureActiveModel(descriptor: nil, fileURL: nil)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(vm.isSimulatedBackend == true)
        #expect(vm.activeEdgeModelDescriptor == nil)
        #expect(vm.compactEdgeAIEngineSummary == "Simulated Fallback · Download Qwen3")
    }

    @Test("EdgeModelCatalog RAM recommendation selects Compact (1.7B) vs Standard (4B) cleanly for EdgeAIManagerView")
    @MainActor
    func testEdgeModelCatalogRecommendationIntegration() throws {
        // 6 GB iPhone -> Compact Qwen3 1.7B (~1.11 GB, Apache 2.0)
        let compactRec = EdgeModelCatalog.recommendedModel(physicalMemoryBytes: 6_000_000_000)
        #expect(compactRec == EdgeModelCatalog.qwen3Compact)
        #expect(compactRec.tier == .compact)
        #expect(compactRec.formattedFileSize == "1.11 GB")
        #expect(compactRec.license == "Apache 2.0")

        // 8 GB+ iPhone / Apple Silicon Mac -> Standard Qwen3 4B (~2.50 GB, Apache 2.0)
        let standardRec = EdgeModelCatalog.recommendedModel(physicalMemoryBytes: 8_000_000_000)
        #expect(standardRec == EdgeModelCatalog.qwen3Standard)
        #expect(standardRec.tier == .standard)
        #expect(standardRec.formattedFileSize == "2.50 GB")
        #expect(standardRec.license == "Apache 2.0")

        // Verify SettingsViewModel exposes its ModelDownloadManager with both catalog entries
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openring-uitest-rec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let manager = ModelDownloadManager(modelsDirectory: tempDir, backupExcluder: { _ in })
        let vm = SettingsViewModel(database: db, keyStore: InMemoryAuthKeyStore(), modelDownloadManager: manager)

        #expect(vm.modelDownloadManager.catalog.count == 2)
        #expect(vm.modelDownloadManager.catalog.map(\.id) == ["qwen3-1.7b-q4_k_m", "qwen3-4b-q4_k_m"])
    }

    @Test("TrendRange produces distinct date domains, window titles, and X-axis strides for 7d, 14d, and 30d")
    func testTrendRangeDistinctDateDomains() throws {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let anchor = try #require(utcCal.date(from: DateComponents(year: 2026, month: 6, day: 30, hour: 12)))

        let domain7 = TrendRange.sevenDays.dateDomain(endingAt: anchor, calendar: utcCal)
        let domain14 = TrendRange.fourteenDays.dateDomain(endingAt: anchor, calendar: utcCal)
        let domain30 = TrendRange.thirtyDays.dateDomain(endingAt: anchor, calendar: utcCal)

        #expect(TrendRange.sevenDays.windowTitle == "Last 7 days")
        #expect(TrendRange.fourteenDays.windowTitle == "Last 14 days")
        #expect(TrendRange.thirtyDays.windowTitle == "Last 30 days")

        #expect(TrendRange.sevenDays.xAxisStrideDays == 2)
        #expect(TrendRange.fourteenDays.xAxisStrideDays == 3)
        #expect(TrendRange.thirtyDays.xAxisStrideDays == 7)

        #expect(domain30.lowerBound < domain14.lowerBound)
        #expect(domain14.lowerBound < domain7.lowerBound)
        #expect(domain7.upperBound == domain14.upperBound)
        #expect(domain14.upperBound == domain30.upperBound)

        let span7 = utcCal.dateComponents([.day], from: domain7.lowerBound, to: domain7.upperBound).day
        let span14 = utcCal.dateComponents([.day], from: domain14.lowerBound, to: domain14.upperBound).day
        let span30 = utcCal.dateComponents([.day], from: domain30.lowerBound, to: domain30.upperBound).day
        #expect(span7 == 6)
        #expect(span14 == 13)
        #expect(span30 == 29)
    }

    @Test("SleepViewModel computes accurate percentages across all 4 sleep stages (Deep, REM, Light, Awake)")
    @MainActor
    func testSleepStagePercentagesAllFourStages() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SleepViewModel(database: db)

        let targetDate = "2026-06-22"
        let wakeMs = try wakeTimestampMs(forDate: targetDate, hour: 7, minute: 0)
        // Total time in bed = 10h = 36,000s: Deep 20% (7200), REM 25% (9000), Light 45% (16200), Awake 10% (3600)
        let episode = SleepEpisodeRecord(
            sessionId: "sleep_\(wakeMs - 36_000_000)",
            startTime: wakeMs - 36_000_000,
            endTime: wakeMs,
            durationSeconds: 36_000,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 7_200,
            remSleepSeconds: 9_000,
            lightSleepSeconds: 16_200,
            awakeSeconds: 3_600,
            lowestHeartRate: 49,
            averageHeartRate: 53.0,
            averageRmssd: 68.0,
            temperatureDeviation: 0.0,
            sleepStages: [.awake, .light, .deep, .rem]
        )
        try await db.saveSleepEpisode(episode)

        await vm.selectDate(targetDate)

        #expect(vm.hasSleepSession)
        #expect(vm.totalTimeInBedSeconds == 36_000)
        #expect(vm.deepSleepPercent == 20)
        #expect(vm.remSleepPercent == 25)
        #expect(vm.lightSleepPercent == 45)
        #expect(vm.awakePercent == 10)
        #expect(vm.stagePercentage(for: 7_200) == 20)
        #expect(vm.stagePercentage(for: 0) == 0)
    }

    @Test("OvernightDataSource distinguishes Raw Sensors vs Ring Burst across DashboardViewModel and SleepViewModel")
    @MainActor
    func testOvernightDataSourceRawVsBurst() async throws {
        // Direct enum metadata verification
        let rawSource = OvernightDataSource(sessionId: "heuristic_sleep_1750000000000")
        #expect(rawSource == .rawSensors)
        #expect(rawSource.title == "Raw Sensors")
        #expect(rawSource.iconName == "waveform.path.ecg")

        let burstSource = OvernightDataSource(sessionId: "sleep_1750000000000")
        #expect(burstSource == .ringBurst)
        #expect(burstSource.title == "Ring Burst")
        #expect(burstSource.iconName == "checkmark.seal.fill")

        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let rawDate = "2026-06-23"
        let burstDate = "2026-06-24"
        let rawWakeMs = try wakeTimestampMs(forDate: rawDate, hour: 7, minute: 0)
        let burstWakeMs = try wakeTimestampMs(forDate: burstDate, hour: 7, minute: 0)

        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "heuristic_sleep_\(rawWakeMs - 28_800_000)",
            startTime: rawWakeMs - 28_800_000,
            endTime: rawWakeMs,
            durationSeconds: 28_800,
            efficiencyRatio: 0.88,
            deepSleepSeconds: 5_400,
            remSleepSeconds: 5_400,
            lightSleepSeconds: 15_000,
            awakeSeconds: 3_000,
            lowestHeartRate: 51,
            averageHeartRate: 55.0,
            averageRmssd: 60.0,
            temperatureDeviation: 0.05,
            sleepStages: [.light, .deep, .rem]
        ))
        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: rawDate,
            readinessScore: 81,
            sleepScore: 82,
            rhrBaseline: 52.0,
            hrvBaseline: 62.0,
            generatedAt: rawWakeMs
        ))

        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "sleep_\(burstWakeMs - 28_800_000)",
            startTime: burstWakeMs - 28_800_000,
            endTime: burstWakeMs,
            durationSeconds: 28_800,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 6_000,
            remSleepSeconds: 6_000,
            lightSleepSeconds: 14_400,
            awakeSeconds: 2_400,
            lowestHeartRate: 49,
            averageHeartRate: 53.0,
            averageRmssd: 68.0,
            temperatureDeviation: -0.05,
            sleepStages: [.light, .deep, .rem]
        ))
        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: burstDate,
            readinessScore: 88,
            sleepScore: 89,
            rhrBaseline: 52.0,
            hrvBaseline: 62.0,
            generatedAt: burstWakeMs
        ))

        let dashboardVM = DashboardViewModel(database: db)
        let sleepVM = SleepViewModel(database: db)

        // Raw Sensors night
        await dashboardVM.refresh(for: rawDate)
        await sleepVM.selectDate(rawDate)
        #expect(dashboardVM.isHardwareSleepBurst == false)
        #expect(dashboardVM.overnightDataSource == .rawSensors)
        #expect(sleepVM.overnightDataSource == .rawSensors)

        // Ring Burst night
        await dashboardVM.refresh(for: burstDate)
        await sleepVM.selectDate(burstDate)
        #expect(dashboardVM.isHardwareSleepBurst == true)
        #expect(dashboardVM.overnightDataSource == .ringBurst)
        #expect(sleepVM.overnightDataSource == .ringBurst)
    }

    @Test("DEC-024 ScoreTier (85/70/60) and Sleep/Readiness contributors surface cleanly in UI ViewModels")
    @MainActor
    func testDec024ScoreTierAndContributorsSurfaceInViewModels() async throws {
        // Verify 85 / 70 / 60 qualitative tier boundaries
        #expect(ScoreTier(score: 85) == .optimal)
        #expect(ScoreTier(score: 85).label == "Optimal")
        #expect(ScoreTier(score: 84) == .good)
        #expect(ScoreTier(score: 70) == .good)
        #expect(ScoreTier(score: 70).label == "Good")
        #expect(ScoreTier(score: 69) == .fair)
        #expect(ScoreTier(score: 60) == .fair)
        #expect(ScoreTier(score: 60).label == "Fair")
        #expect(ScoreTier(score: 59) == .payAttention)
        #expect(ScoreTier(score: 59).label == "Pay Attention")

        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let targetDate = "2026-06-21"
        let wakeMs = try wakeTimestampMs(forDate: targetDate, hour: 7, minute: 0)
        let startMs = wakeMs - Int64(8 * 3600 * 1000)

        let episode = SleepEpisodeRecord(
            sessionId: "sleep_\(startMs)",
            startTime: startMs,
            endTime: wakeMs,
            durationSeconds: 28_800,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 5_400,
            remSleepSeconds: 5_760,
            lightSleepSeconds: 14_760,
            awakeSeconds: 2_880,
            lowestHeartRate: 51,
            averageHeartRate: 55.0,
            averageRmssd: 66.0,
            temperatureDeviation: -0.10,
            sleepStages: [.light, .deep, .rem, .light]
        )
        try await db.saveSleepEpisode(episode)

        let sleepContrib = SleepContributors(
            totalSleep: 100,
            efficiency: 100,
            deepSleep: 96,
            remSleep: 100,
            latency: 92,
            timing: 100,
            restfulness: 88
        )
        let readinessContrib = ReadinessContributors(
            rhrScore: 100,
            hrvBalanceScore: 94,
            recoveryIndexScore: 95,
            recoveryIndexHours: 5.5,
            previousNightSleepScore: sleepContrib.compositeScore,
            sleepBalanceScore: 98,
            temperatureScore: 100,
            respiratoryRateScore: 100
        )

        let evaluation = DailyEvaluationRecord(
            evaluationDate: targetDate,
            readinessScore: readinessContrib.compositeScore,
            sleepScore: sleepContrib.compositeScore,
            rhrBaseline: 52.0,
            hrvBaseline: 64.0,
            temperatureBaseline: 36.2,
            rhrBaseline60d: 52.5,
            hrvBaseline60d: 62.0,
            sleepDurationBaseline14d: 450.0,
            sleepDurationBaseline60d: 445.0,
            recoveryIndexHours: 5.5,
            sleepContributors: sleepContrib,
            readinessContributors: readinessContrib,
            generatedAt: wakeMs
        )
        try await db.saveDailyEvaluation(evaluation)

        // DashboardViewModel surfaces ReadinessContributors, recoveryIndexHours, and ScoreTier
        let dashboardVM = DashboardViewModel(database: db)
        await dashboardVM.refresh(for: targetDate)
        #expect(dashboardVM.hasEvaluation)
        #expect(dashboardVM.readinessScore == readinessContrib.compositeScore)
        #expect(dashboardVM.readinessContributors == readinessContrib)
        #expect(dashboardVM.recoveryIndexHours == 5.5)
        #expect(dashboardVM.readinessTier == .optimal)
        #expect(dashboardVM.readinessTierLabel == "Optimal")

        // SleepViewModel surfaces SleepContributors, persisted DEC-024 sleepScore, and ScoreTier
        let sleepVM = SleepViewModel(database: db)
        await sleepVM.selectDate(targetDate)
        #expect(sleepVM.hasSleepSession)
        #expect(sleepVM.sleepScore == sleepContrib.compositeScore)
        #expect(sleepVM.sleepContributors == sleepContrib)
        #expect(sleepVM.sleepTier == .optimal)
        #expect(sleepVM.sleepTierLabel == "Optimal")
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

    @Test("DashboardViewModel loads daytimeSummary, trendEvaluations, and navigates historical dates")
    @MainActor
    func testDashboardDaytimeSummaryTrendsAndDateNavigation() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = DashboardViewModel(database: db)

        let dates = ["2026-06-10", "2026-06-11", "2026-06-12"]
        for (idx, dateStr) in dates.enumerated() {
            let wakeMs = try wakeTimestampMs(forDate: dateStr, hour: 7, minute: 0)
            let startMs = wakeMs - Int64(7 * 3600 * 1000)

            try await db.saveSleepEpisode(SleepEpisodeRecord(
                sessionId: "ep_\(dateStr)",
                startTime: startMs,
                endTime: wakeMs,
                durationSeconds: 25_200,
                efficiencyRatio: 0.88,
                deepSleepSeconds: 5_400,
                remSleepSeconds: 5_400,
                lightSleepSeconds: 12_600,
                awakeSeconds: 1_800,
                lowestHeartRate: 50 + idx,
                averageHeartRate: 54.0 + Double(idx),
                averageRmssd: 68.0 - Double(idx * 2),
                temperatureDeviation: 0.05 * Double(idx)
            ))

            try await db.saveDailyEvaluation(DailyEvaluationRecord(
                evaluationDate: dateStr,
                readinessScore: 80 + idx * 4,
                sleepScore: 82 + idx * 2,
                rhrBaseline: 51.0,
                hrvBaseline: 65.0,
                temperatureBaseline: 36.2,
                generatedAt: wakeMs
            ))
        }

        // Seed daytime biometric & temperature samples on 2026-06-12 (outside sleep window 00:00–07:00)
        let noonMs = try wakeTimestampMs(forDate: "2026-06-12", hour: 12, minute: 0)
        let afternoonMs = try wakeTimestampMs(forDate: "2026-06-12", hour: 15, minute: 0)
        try await db.saveBiometricSamples([
            BiometricSampleRecord(timestamp: noonMs, heartRateBpm: 68.0, rmssdMs: 42.0, motionIntensity: 0.2, ppgSignalQuality: 0.95),
            BiometricSampleRecord(timestamp: afternoonMs, heartRateBpm: 74.0, rmssdMs: 38.0, motionIntensity: 0.3, ppgSignalQuality: 0.92)
        ])
        try await db.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: afternoonMs, rawCelsius: 36.6, baselineOffsetCelsius: 0.15)
        ])

        // Refresh latest day (2026-06-12)
        await vm.refresh(for: "2026-06-12")
        #expect(vm.availableDates == dates)
        #expect(vm.selectedDateString == "2026-06-12")
        #expect(vm.readinessScore == 88)
        #expect(vm.canSelectPreviousDay == true)
        #expect(vm.canSelectNextDay == false)
        #expect(vm.trendEvaluations.count == 3)

        // Verify daytimeSummary loaded for 2026-06-12
        let daytime = try #require(vm.daytimeSummary)
        #expect(vm.hasDaytimeTelemetry == true)
        #expect(daytime.dateString == "2026-06-12")
        #expect(daytime.sampleCount == 2)
        #expect(daytime.latestHeartRateBpm == 74.0)
        #expect(daytime.minHeartRateBpm == 68.0)
        #expect(daytime.maxHeartRateBpm == 74.0)
        #expect(daytime.temperatureSampleCount == 1)
        #expect(daytime.latestTemperatureCelsius == 36.6)

        // Navigate backward to 2026-06-11
        await vm.selectPreviousDay()
        #expect(vm.selectedDateString == "2026-06-11")
        #expect(vm.readinessScore == 84)
        #expect(vm.canSelectPreviousDay == true)
        #expect(vm.canSelectNextDay == true)

        // Navigate backward to 2026-06-10
        await vm.selectPreviousDay()
        #expect(vm.selectedDateString == "2026-06-10")
        #expect(vm.readinessScore == 80)
        #expect(vm.canSelectPreviousDay == false)
        #expect(vm.canSelectNextDay == true)

        // Navigate forward to 2026-06-11 and test trend range switching
        await vm.selectNextDay()
        #expect(vm.selectedDateString == "2026-06-11")
        await vm.setTrendRange(.sevenDays)
        #expect(vm.selectedTrendRange == .sevenDays)
        #expect(vm.trendEvaluations.count == 2)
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

    @Test("SleepViewModel marks heuristic_sleep_ episodes as heuristic while rendering stages and sleep_ episodes as hardware")
    @MainActor
    func testSleepViewModelHeuristicPrefixVsHardwarePrefix() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SleepViewModel(database: db)

        let stages: [SleepStage] = [.light, .deep, .rem, .light]
        let day1WakeMs = try wakeTimestampMs(forDate: "2026-06-18", hour: 7, minute: 0)
        let heuristicEpisode = SleepEpisodeRecord(
            sessionId: "heuristic_sleep_\(day1WakeMs - 1_200_000)",
            startTime: day1WakeMs - 1_200_000,
            endTime: day1WakeMs,
            durationSeconds: 1_200,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 300,
            remSleepSeconds: 300,
            lightSleepSeconds: 600,
            awakeSeconds: 0,
            lowestHeartRate: 52,
            averageHeartRate: 56.0,
            averageRmssd: 60.0,
            temperatureDeviation: 0.0,
            sleepStages: stages
        )
        try await db.saveSleepEpisode(heuristicEpisode)

        let day2WakeMs = try wakeTimestampMs(forDate: "2026-06-19", hour: 7, minute: 0)
        let hardwareEpisode = SleepEpisodeRecord(
            sessionId: "sleep_\(day2WakeMs - 1_200_000)",
            startTime: day2WakeMs - 1_200_000,
            endTime: day2WakeMs,
            durationSeconds: 1_200,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 300,
            remSleepSeconds: 300,
            lightSleepSeconds: 600,
            awakeSeconds: 0,
            lowestHeartRate: 50,
            averageHeartRate: 54.0,
            averageRmssd: 64.0,
            temperatureDeviation: -0.05,
            sleepStages: stages
        )
        try await db.saveSleepEpisode(hardwareEpisode)

        await vm.selectDate("2026-06-18")
        #expect(vm.hasSleepSession)
        #expect(vm.isUsingHardwareStages == false)
        #expect(vm.hypnogramEpochs.map(\.stage) == stages)

        await vm.selectDate("2026-06-19")
        #expect(vm.hasSleepSession)
        #expect(vm.isUsingHardwareStages == true)
        #expect(vm.hypnogramEpochs.map(\.stage) == stages)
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

    // MARK: - SettingsViewModel Tests (Hermetic InMemoryAuthKeyStore — Zero Host Keychain Calls)

    @Test("SettingsViewModel validates/imports/generates 16-byte hex key into BLEEngine using InMemoryAuthKeyStore")
    @MainActor
    func testSettingsKeyImportValidationAndBLEEngineUpdate() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let logger = DiagnosticLogger(capacity: 50)
        let initialKey = Data(repeating: 0xAA, count: 16)
        let bleEngine = BLEEngine(authKey: initialKey, logger: logger)
        let keyStore = InMemoryAuthKeyStore()

        let vm = SettingsViewModel(
            database: db,
            bleEngine: bleEngine,
            keyStore: keyStore,
            diagnosticLogger: logger
        )

        await vm.loadCurrentAuthKey()
        #expect(vm.currentKeyHex == OuraAuthCrypto.dataToHexString(initialKey))

        // Generate random 16-byte key and verify persistence into InMemoryAuthKeyStore
        let generatedOk = await vm.generateRandomKey()
        #expect(generatedOk == true)
        #expect(vm.currentKeyHex.count == 32)
        #expect(vm.keyStatusMessage?.contains("pairing key") == true)
        #expect(vm.showAlert == true)
        let persistedGenerated = try #require(try keyStore.loadKey())
        #expect(OuraAuthCrypto.dataToHexString(persistedGenerated) == vm.currentKeyHex)

        // Reject malformed hex without mutating BLEEngine
        let keyBeforeBadImport = await bleEngine.currentAuthKey()
        vm.importKeyInput = "not-valid-hex"
        let badResult = await vm.importSecretKey()
        #expect(badResult == false)
        #expect(vm.keyStatusMessage?.contains("Invalid key") == true)
        #expect(await bleEngine.currentAuthKey() == keyBeforeBadImport)

        // Accept valid 32-char hex and update BLEEngine + InMemoryAuthKeyStore
        let validHex = "0102030405060708090a0b0c0d0e0f10"
        vm.importKeyInput = validHex
        let okResult = await vm.importSecretKey()
        #expect(okResult == true)
        #expect(vm.currentKeyHex == validHex)
        #expect(await bleEngine.currentAuthKey() == OuraAuthCrypto.hexStringToData(validHex))
        #expect(try keyStore.loadKey() == OuraAuthCrypto.hexStringToData(validHex))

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
            keyStore: InMemoryAuthKeyStore(),
            inferenceService: inferenceService,
            diagnosticLogger: logger
        )

        // Seed recognized (0x5D, 0x44) and unrecognized .raw (0x43, 0x99) packets into raw_ingestion_log
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        try await db.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: nowMs, packetType: 0x5D, sequenceId: 1, framePayload: Data([0x01, 0x02, 0x36, 0x40])),
            RawIngestionRecord(receivedTimestamp: nowMs + 100, packetType: 0x5D, sequenceId: 2, framePayload: Data([0x03, 0x04, 0x35, 0x42])),
            RawIngestionRecord(receivedTimestamp: nowMs + 200, packetType: 0x44, sequenceId: 3, framePayload: Data([0xAA, 0xBB, 0xCC])),
            RawIngestionRecord(receivedTimestamp: nowMs + 250, packetType: 0x43, sequenceId: 4, framePayload: Data([0x10, 0x20])),
            RawIngestionRecord(receivedTimestamp: nowMs + 300, packetType: 0x99, sequenceId: 5, framePayload: Data([0xDE, 0xAD]))
        ])

        await logger.log(.ble, level: .info, "Test BLE diagnostic entry")
        await logger.log(.sync, level: .warning, "Test Sync diagnostic entry")

        await vm.refresh()

        // Honest AI & offline posture checks
        #expect(vm.aiIsSimulated == true)
        #expect(vm.aiModelTag == "simulated-mock-v0.1")
        #expect(vm.aiBackendDisplayName.contains("Simulated AI"))
        #expect(vm.zeroNetworkVerified == true)
        #expect(vm.networkPostureDetail.contains("Zero-Telemetry Biometric Air-Gap Verified"))

        // Raw Event Tag Inspector & raw packet count checks
        #expect(vm.totalRawPackets == 5)
        #expect(vm.rawTagSummaries.count == 4)
        let hrvSummary = try #require(vm.rawTagSummaries.first(where: { $0.tag == 0x5D }))
        #expect(hrvSummary.count == 2)
        #expect(hrvSummary.isRecognized == true)

        let ibiSummary = try #require(vm.rawTagSummaries.first(where: { $0.tag == 0x44 }))
        #expect(ibiSummary.count == 1)
        #expect(ibiSummary.isRecognized == true)

        let debugLogSummary = try #require(vm.rawTagSummaries.first(where: { $0.tag == 0x43 }))
        #expect(debugLogSummary.count == 1)
        #expect(debugLogSummary.isRecognized == true)

        let unknownSummary = try #require(vm.rawTagSummaries.first(where: { $0.tag == 0x99 }))
        #expect(unknownSummary.isRecognized == false)
        #expect(vm.recentRawEvents.count == 5)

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

    @Test("SettingsViewModel.updateSyncStatus toggles isSyncing and formats percentage syncProgressText")
    @MainActor
    func testSettingsSyncStatusUpdates() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SettingsViewModel(database: db, keyStore: InMemoryAuthKeyStore())

        #expect(vm.isSyncing == false)
        #expect(vm.syncProgressText == nil)

        vm.updateSyncStatus(
            HistorySyncStatus(
                isSyncing: true,
                pagesCompleted: 3,
                eventsReceived: 48,
                bytesRemaining: 2_560,
                lastSyncedRingTimestamp: 120_000,
                progressFraction: 0.50
            )
        )
        #expect(vm.isSyncing == true)
        #expect(vm.syncProgressText == "Syncing 50%")

        vm.updateSyncStatus(
            HistorySyncStatus(
                isSyncing: true,
                pagesCompleted: 0,
                eventsReceived: 0,
                bytesRemaining: nil,
                lastSyncedRingTimestamp: 140_000,
                progressFraction: nil
            )
        )
        #expect(vm.isSyncing == true)
        #expect(vm.syncProgressText == "Syncing...")

        vm.updateSyncStatus(
            HistorySyncStatus(
                isSyncing: false,
                pagesCompleted: 4,
                eventsReceived: 64,
                bytesRemaining: 0,
                lastSyncedRingTimestamp: 140_000,
                progressFraction: 1.0
            )
        )
        #expect(vm.isSyncing == false)
        #expect(vm.syncProgressText == nil)
    }

    @Test("SettingsViewModel.refreshDatabaseStats and pruneOldRawPackets update counts cleanly")
    @MainActor
    func testSettingsRefreshDatabaseStatsAndPruneRawPackets() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SettingsViewModel(database: db, keyStore: InMemoryAuthKeyStore())

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let fortyDaysAgoMs = nowMs - Int64(40 * 86_400_000)

        try await db.saveBiometricSamples([
            BiometricSampleRecord(timestamp: nowMs, heartRateBpm: 62.0, rmssdMs: 48.0, motionIntensity: 0.0, ppgSignalQuality: 0.9)
        ])
        try await db.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: nowMs, rawCelsius: 36.4, baselineOffsetCelsius: 0.1),
            TemperatureTelemetryRecord(timestamp: nowMs + 60_000, rawCelsius: 36.5, baselineOffsetCelsius: 0.2),
            TemperatureTelemetryRecord(timestamp: nowMs + 120_000, rawCelsius: 36.3, baselineOffsetCelsius: 0.0)
        ])
        try await db.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: fortyDaysAgoMs, packetType: 0x5D, sequenceId: 1, framePayload: Data([0x01, 0x02])),
            RawIngestionRecord(receivedTimestamp: fortyDaysAgoMs + 1000, packetType: 0x46, sequenceId: 2, framePayload: Data([0x03, 0x04])),
            RawIngestionRecord(receivedTimestamp: nowMs, packetType: 0x5D, sequenceId: 3, framePayload: Data([0x05, 0x06]))
        ])

        await vm.refreshDatabaseStats()
        #expect(vm.totalBiometricSamples == 1)
        #expect(vm.totalTemperatureSamples == 3)
        #expect(vm.totalRawPackets == 3)

        let deleted = await vm.pruneOldRawPackets(olderThanDays: 30)
        #expect(deleted == 2)
        #expect(vm.totalRawPackets == 1)
        #expect(vm.showAlert == true)
        #expect(vm.alertMessage?.contains("Pruned 2") == true)
    }

    @Test("SettingsViewModel file-based CSV/JSON exports write temp URLs and cap large previews")
    @MainActor
    func testSettingsFileBasedExportsAndPreviewCapping() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SettingsViewModel(database: db, keyStore: InMemoryAuthKeyStore())

        // Seed 260 biometric samples (> 200 lines) to exercise preview truncation while full temp file stays complete
        let baseTs: Int64 = 1_715_000_000_000
        let samples = (0..<260).map { i in
            BiometricSampleRecord(
                timestamp: baseTs + Int64(i * 60_000),
                heartRateBpm: 58.0 + Double(i % 5),
                rmssdMs: 62.0,
                motionIntensity: 0.05,
                ppgSignalQuality: 0.99
            )
        }
        try await db.saveBiometricSamples(samples)

        try await db.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: baseTs, rawCelsius: 36.45, baselineOffsetCelsius: -0.05),
            TemperatureTelemetryRecord(timestamp: baseTs + 60_000, rawCelsius: 36.55, baselineOffsetCelsius: 0.05)
        ])

        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "export_sleep_1",
            startTime: baseTs,
            endTime: baseTs + 28_800_000,
            durationSeconds: 28_800,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 7_200,
            remSleepSeconds: 5_400,
            lightSleepSeconds: 14_400,
            awakeSeconds: 1_800,
            lowestHeartRate: 48,
            averageHeartRate: 52.5,
            averageRmssd: 71.0,
            temperatureDeviation: -0.05,
            sleepStages: [.light, .deep, .rem]
        ))

        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: "2026-05-15",
            readinessScore: 84,
            sleepScore: 88,
            rhrBaseline: 52.0,
            hrvBaseline: 60.0,
            aiSynthesisMarkdown: "Great recovery status.",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: baseTs
        ))

        // 1. Biometrics CSV export (verifies preview cap + complete temp file)
        let bioCSV = await vm.exportBiometricsToCSV()
        #expect(bioCSV.contains("timestamp_ms,heart_rate_bpm,rmssd_ms,motion_intensity,signal_quality"))
        #expect(bioCSV.contains("\(baseTs),58.0,62.0,0.05,0.99"))
        #expect(vm.exportFormat == "CSV")
        #expect(vm.exportIsTruncated == true)
        #expect(vm.exportPreviewText.contains("Preview truncated"))
        let bioURL = try #require(vm.exportFileURL)
        #expect(bioURL.lastPathComponent == "openring-biometrics.csv")
        let bioFileContents = try String(contentsOf: bioURL, encoding: .utf8)
        #expect(bioFileContents == bioCSV)

        // 2. Temperature CSV export
        let tempCSV = await vm.exportTemperatureToCSV()
        #expect(tempCSV.contains("timestamp_ms,raw_celsius,baseline_offset_celsius"))
        #expect(tempCSV.contains("\(baseTs),36.45,-0.05"))
        #expect(vm.exportFormat == "CSV")
        #expect(vm.exportIsTruncated == false)
        let tempURL = try #require(vm.exportFileURL)
        #expect(tempURL.lastPathComponent == "openring-temperature.csv")
        #expect(try String(contentsOf: tempURL, encoding: .utf8) == tempCSV)

        // 3. Sleep Episodes JSON export
        let sleepJSON = await vm.exportSleepEpisodesToJSON()
        #expect(sleepJSON.contains("\"sessionId\" : \"export_sleep_1\""))
        #expect(sleepJSON.contains("\"lowestHeartRate\" : 48"))
        #expect(vm.exportFormat == "JSON")
        let sleepURL = try #require(vm.exportFileURL)
        #expect(sleepURL.lastPathComponent == "openring-sleep-episodes.json")
        #expect(try String(contentsOf: sleepURL, encoding: .utf8) == sleepJSON)

        // 4. Daily Evaluations JSON export
        let evalJSON = await vm.exportEvaluationsToJSON()
        #expect(evalJSON.contains("\"evaluationDate\" : \"2026-05-15\""))
        #expect(evalJSON.contains("\"readinessScore\" : 84"))
        #expect(evalJSON.contains("\"aiModelTag\" : \"simulated-mock-v0.1\""))
        #expect(vm.exportFormat == "JSON")
        let evalURL = try #require(vm.exportFileURL)
        #expect(evalURL.lastPathComponent == "openring-evaluations.json")
        #expect(try String(contentsOf: evalURL, encoding: .utf8) == evalJSON)
    }

    @Test("SettingsViewModel formats Raw Event Tag Inspector report and writes shareable .txt temp file")
    @MainActor
    func testRawTagInspectorReportExport() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SettingsViewModel(database: db, keyStore: InMemoryAuthKeyStore())
        vm.updateTelemetry(RingTelemetry(batteryPercent: 84, firmwareVersion: "3.0.1"))

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        try await db.saveRawPackets([
            RawIngestionRecord(
                receivedTimestamp: nowMs,
                packetType: 0x80,
                sequenceId: 10,
                framePayload: Data([0x11, 0x22, 0x33, 0x44]),
                ringTimestampDecisec: 123_456
            ),
            RawIngestionRecord(
                receivedTimestamp: nowMs + 500,
                packetType: 0x80,
                sequenceId: 11,
                framePayload: Data([0x55, 0x66, 0x77, 0x88]),
                ringTimestampDecisec: 123_461
            ),
            RawIngestionRecord(
                receivedTimestamp: nowMs + 1000,
                packetType: 0x5B,
                sequenceId: 12,
                framePayload: Data([0xDE, 0xAD, 0xBE, 0xEF]),
                ringTimestampDecisec: nil
            )
        ])

        await vm.refresh()

        let report = vm.formattedRawTagInspectorReport()
        #expect(report.contains("OpenRing Raw Event Tag Inspector Report"))
        #expect(report.contains("Release Tag: \(OpenRingVersion.releaseTag)"))
        #expect(report.contains("Ring Firmware: 3.0.1 | Battery: 84%"))
        #expect(report.contains("=== Observed Packet Tags (2) ==="))
        #expect(report.contains("0x80 green_ibi_quality [Recognized] | 2x"))
        #expect(report.contains("0x5B ble_connection (raw) [Unrecognized (.raw)] | 1x"))
        #expect(report.contains("=== Recent Raw Packets (3) ==="))
        #expect(report.contains("seq #11"))
        #expect(report.contains("ringTs=123461"))
        #expect(report.contains("de ad be ef"))

        let fileURL = try #require(vm.rawTagInspectorShareFileURL())
        #expect(fileURL.lastPathComponent == "openring-raw-tags.txt")
        let fileContents = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(fileContents.contains("0x80 green_ibi_quality [Recognized] | 2x"))
        #expect(fileContents.contains("de ad be ef"))
        #expect(vm.rawTagReportFileURL == fileURL)
    }

    @Test("SettingsViewModel.reprocessStoredRawPackets invokes SyncCoordinator and refreshes DB stats")
    @MainActor
    func testSettingsReprocessStoredRawPacketsRefreshesStats() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let coordinator = SyncCoordinator(database: db, logger: logger)
        let vm = SettingsViewModel(
            database: db,
            keyStore: InMemoryAuthKeyStore(),
            syncCoordinator: coordinator,
            diagnosticLogger: logger
        )

        // Seed 8 x 0x5D (4 hours of overnight 5-min HR/RMSSD) + 0x72 still motion + 0x75 sleep temp directly into raw_ingestion_log
        let wakeMs = try wakeTimestampMs(forDate: "2026-06-20", hour: 7, minute: 0)
        let sleepStartMs = wakeMs - Int64(4 * 3600 * 1000)
        let baseRingDecisec: Int64 = 100_000
        var rawPackets: [RawIngestionRecord] = []

        // 0x5D payload: 6 x (avgHR, avgRMSSD) pairs
        let hrvPayload = Data([0x40, 0x30, 0x3C, 0x38, 0x3A, 0x3C, 0x42, 0x2E, 0x3E, 0x34, 0x3C, 0x36])
        let stillAcmPayload = Data([0x04, 0x00, 0x06, 0x00, 0x02, 0x00, 0x1B, 0x00, 0x20, 0x00, 0x03, 0x00])
        let tempPayload = Data([0x22, 0x0E, 0x1D, 0x0E, 0x20, 0x0E, 0x21, 0x0E, 0x1F, 0x0E, 0x1E, 0x0E, 0x22, 0x0E])

        for block in 0..<8 {
            let blockOffsetMs = Int64(block * 1800 * 1000)
            let blockRingTs = baseRingDecisec + Int64(block * 18_000)
            rawPackets.append(RawIngestionRecord(
                receivedTimestamp: sleepStartMs + blockOffsetMs,
                packetType: 0x5D,
                sequenceId: block * 3 + 1,
                framePayload: hrvPayload,
                ringTimestampDecisec: blockRingTs
            ))
            rawPackets.append(RawIngestionRecord(
                receivedTimestamp: sleepStartMs + blockOffsetMs,
                packetType: 0x72,
                sequenceId: block * 3 + 2,
                framePayload: stillAcmPayload,
                ringTimestampDecisec: blockRingTs
            ))
            rawPackets.append(RawIngestionRecord(
                receivedTimestamp: sleepStartMs + blockOffsetMs,
                packetType: 0x75,
                sequenceId: block * 3 + 3,
                framePayload: tempPayload,
                ringTimestampDecisec: blockRingTs
            ))
        }
        try await db.saveRawPackets(rawPackets)

        await vm.refreshDatabaseStats()
        #expect(vm.totalRawPackets == rawPackets.count)
        #expect(vm.totalSleepEpisodes == 0)
        #expect(vm.totalDailyEvaluations == 0)

        let summary = try #require(await vm.reprocessStoredRawPackets())
        #expect(vm.isReprocessingRawData == false)
        #expect(summary.rawPacketsScanned == rawPackets.count)
        #expect(summary.sleepEpisodesSynthesized >= 1)
        #expect(summary.dailyEvaluationsUpdated >= 1)
        #expect(vm.totalSleepEpisodes >= 1)
        #expect(vm.totalDailyEvaluations >= 1)
        #expect(vm.totalBiometricSamples >= 48)
        #expect(vm.totalTemperatureSamples >= 56)
        #expect(vm.showAlert == true)
        #expect(vm.alertMessage?.contains("Reprocessed \(rawPackets.count) raw packets") == true)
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

    @Test("TypewriterTextCard.parseCoachingSections splits inline Qwen3 headings, multiline headings, and preserves inline bold")
    func testCoachingSectionParserInlineAndMultiline() {
        // 1. Inline Qwen3-4B single-paragraph output with bold headings
        let inlineText = "**Autonomic Load:** Resting HR nominal. **Sleep Architecture:** Deep/REM optimal. **Actionable Recovery Protocol:** Keep intensity moderate."
        let inlineSections = TypewriterTextCard.parseCoachingSections(from: inlineText)

        #expect(inlineSections.count == 3)
        #expect(inlineSections[0].title == "Autonomic Load")
        #expect(inlineSections[0].body == "Resting HR nominal.")
        #expect(inlineSections[1].title == "Sleep Architecture")
        #expect(inlineSections[1].body == "Deep/REM optimal.")
        #expect(inlineSections[2].title == "Actionable Recovery Protocol")
        #expect(inlineSections[2].body == "Keep intensity moderate.")

        // 2. Multi-line headings with blank lines
        let multilineText = """
        **Autonomic Load**
        Your **resting HR** looks steady today.

        ### Sleep Architecture
        Efficiency hit 92% with balanced slow-wave sleep.
        """
        let multilineSections = TypewriterTextCard.parseCoachingSections(from: multilineText)
        #expect(multilineSections.count == 2)
        #expect(multilineSections[0].title == "Autonomic Load")
        #expect(multilineSections[0].body.contains("Your **resting HR** looks steady today."))
        #expect(multilineSections[1].title == "Sleep Architecture")
        #expect(multilineSections[1].body.contains("Efficiency hit 92%"))

        // 3. Paragraph fallback without section headers must NOT falsely split inline bold phrases
        let plainParagraphs = "Your **resting HR** looks steady.\n\nFocus on easy aerobic volume today."
        let fallbackSections = TypewriterTextCard.parseCoachingSections(from: plainParagraphs)
        #expect(fallbackSections.count == 2)
        #expect(fallbackSections[0].title == nil)
        #expect(fallbackSections[0].body == "Your **resting HR** looks steady.")
        #expect(fallbackSections[1].title == nil)
        #expect(fallbackSections[1].body == "Focus on easy aerobic volume today.")
    }

    @Test("SettingsViewModel surfaces live InferencePerformanceMetrics and ProcessMemorySampler footprint")
    @MainActor
    func testPerformanceMetricsSurfaceInSettingsViewModel() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)

        let targetDate = "2026-06-25"
        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: targetDate,
            readinessScore: 86,
            sleepScore: 88,
            rhrBaseline: 51.0,
            hrvBaseline: 64.0,
            generatedAt: 1_750_000_000_000
        ))

        let vm = SettingsViewModel(
            database: db,
            keyStore: InMemoryAuthKeyStore(),
            inferenceService: service,
            diagnosticLogger: logger
        )
        defer { vm.stopObservingAIStatus() }

        vm.startObservingAIStatus()
        vm.refreshMemoryFootprint()
        #expect(!vm.currentMemoryFootprintFormatted.isEmpty)
        #expect(ProcessMemorySampler.currentPhysicalFootprintBytes() > 0)
        #expect(vm.lastPerformanceMetrics == nil)

        // Run a synthesis pass and verify live performance telemetry arrives via subscribeRuntimeSnapshots()
        let stream = try await service.synthesizeDailyRecovery(for: targetDate)
        var collected = ""
        for try await chunk in stream {
            collected += chunk
        }
        #expect(!collected.isEmpty)

        // Allow snapshot propagation onto MainActor
        try? await Task.sleep(for: .milliseconds(50))
        await vm.loadAIStatus()

        let metrics = try #require(vm.lastPerformanceMetrics)
        #expect(metrics.modelTag == "simulated-mock-v0.1")
        #expect(metrics.isSimulated == true)
        #expect(metrics.tokensGenerated > 0)
        #expect(metrics.totalDurationSeconds >= 0)
        #expect(metrics.meetsLatencyTarget == true)
        #expect(!metrics.peakMemoryFormatted.isEmpty)
        #expect(!metrics.summaryText.isEmpty)
    }

    @Test("SettingsViewModel.requestFullHistoryResync clears SyncCoordinator persisted 0x42 clock anchor")
    @MainActor
    func testFullResyncClearsPersistedClockAnchor() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let suiteName = "org.openring.uitests.clockanchor.\(UUID().uuidString)"
        let checkDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { checkDefaults.removePersistentDomain(forName: suiteName) }

        let coordinator = SyncCoordinator(database: db, logger: logger, userDefaults: UserDefaults(suiteName: suiteName))
        let bleEngine = BLEEngine(authKey: Data(repeating: 0xAA, count: 16), logger: logger)

        // Seed a persisted 0x42 ring-clock anchor via SyncCoordinator
        let anchorUnixSec: UInt32 = 1_780_000_000
        var timeSyncPayload = Data()
        var leUnix = anchorUnixSec.littleEndian
        withUnsafeBytes(of: &leUnix) { timeSyncPayload.append(contentsOf: $0) }
        timeSyncPayload.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        let (eventName, eventPayload) = RingEvent.decodeEventBody(tag: 0x42, body: timeSyncPayload)
        let timeSyncEvent = RingEvent(
            tag: 0x42,
            name: eventName,
            timestampDeciseconds: 50_000,
            rawBody: timeSyncPayload,
            payload: eventPayload
        )
        try await coordinator.processEvents([timeSyncEvent])

        #expect(checkDefaults.object(forKey: SyncCoordinator.clockAnchorRingDsDefaultsKey) != nil)
        #expect(checkDefaults.object(forKey: SyncCoordinator.clockAnchorUnixSecDefaultsKey) != nil)

        let vm = SettingsViewModel(
            database: db,
            bleEngine: bleEngine,
            keyStore: InMemoryAuthKeyStore(),
            syncCoordinator: coordinator,
            diagnosticLogger: logger
        )

        await vm.requestFullHistoryResync()

        #expect(checkDefaults.object(forKey: SyncCoordinator.clockAnchorRingDsDefaultsKey) == nil)
        #expect(checkDefaults.object(forKey: SyncCoordinator.clockAnchorUnixSecDefaultsKey) == nil)
    }

    @Test("SettingsViewModel and DashboardViewModel update ring charging state and reset on disconnect")
    @MainActor
    func testChargingStateUpdatesAndDisconnectReset() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let settingsVM = SettingsViewModel(database: db, keyStore: InMemoryAuthKeyStore())
        let dashboardVM = DashboardViewModel(database: db)

        // Charging must NEVER display while disconnected
        settingsVM.updateChargingState(true)
        dashboardVM.updateChargingState(true)
        #expect(settingsVM.isRingCharging == false)
        #expect(dashboardVM.isRingCharging == false)

        // Connected + charging -> true
        settingsVM.updateBLEState(.connected(authenticated: true), name: "Oura Gen3", battery: 82)
        dashboardVM.updateBLEState(.connected(authenticated: true), battery: 82)
        settingsVM.updateChargingState(true)
        dashboardVM.updateChargingState(true)
        #expect(settingsVM.isRingCharging == true)
        #expect(dashboardVM.isRingCharging == true)

        // Stopped charging while still connected -> false
        settingsVM.updateChargingState(false)
        dashboardVM.updateChargingState(false)
        #expect(settingsVM.isRingCharging == false)
        #expect(dashboardVM.isRingCharging == false)

        // Charging again, then disconnect -> resets cleanly to false
        settingsVM.updateChargingState(true)
        dashboardVM.updateChargingState(true)
        #expect(settingsVM.isRingCharging == true)
        #expect(dashboardVM.isRingCharging == true)

        settingsVM.updateBLEState(.disconnected)
        dashboardVM.updateBLEState(.disconnected)
        #expect(settingsVM.isRingCharging == false)
        #expect(dashboardVM.isRingCharging == false)
    }

    @Test("ModelDownloadManager active-model dropdown switches cleanly between downloaded Qwen3 model and Simulated Fallback")
    @MainActor
    func testEdgeAIManagerModelSelectionAndFallbackSwitching() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openring-uitest-dropdown-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let suiteName = "org.openring.uitests.dropdown.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Seed a downloaded compact model file on disk
        let compact = EdgeModelCatalog.qwen3Compact
        let fakeModelURL = tempDir.appendingPathComponent(compact.fileName)
        try Data("GGUF-test-bytes".utf8).write(to: fakeModelURL)

        let manager = ModelDownloadManager(
            modelsDirectory: tempDir,
            userDefaults: defaults,
            backupExcluder: { _ in },
            logger: logger
        )

        #expect(manager.state(for: compact.id).isDownloaded == true)
        #expect(manager.state(for: EdgeModelCatalog.qwen3Standard.id) == .notDownloaded)
        #expect(manager.activeModelId == nil)

        // Select downloaded model (matching EdgeAIManagerView Active Model picker selection)
        manager.selectModel(id: compact.id)
        #expect(manager.activeModelId == compact.id)
        #expect(manager.activeModelDescriptor() == compact)
        #expect(manager.activeModelFileURL() == fakeModelURL)

        // Switch back to Simulated AI (Fallback) via nil selection
        manager.selectModel(id: nil)
        #expect(manager.activeModelId == nil)
        #expect(manager.activeModelDescriptor() == nil)
        #expect(manager.activeModelFileURL() == nil)
    }

    @Test("SleepViewModel atomic refresh preserves selectedDateString, keeps deterministic epoch IDs, and clears stale selectedEpoch")
    @MainActor
    func testSleepViewModelAtomicReloadPreservesSelectedDateAndDeterministicEpochIds() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SleepViewModel(database: db)

        let stagesDay1: [SleepStage] = [.light, .deep, .rem, .light]
        let stagesDay2: [SleepStage] = [.awake, .light, .deep, .rem]

        let wakeDay1 = try wakeTimestampMs(forDate: "2026-06-25", hour: 7, minute: 0)
        let wakeDay2 = try wakeTimestampMs(forDate: "2026-06-26", hour: 7, minute: 0)

        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "sleep_\(wakeDay1 - 28_800_000)",
            startTime: wakeDay1 - 28_800_000,
            endTime: wakeDay1,
            durationSeconds: 28_800,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 7_200,
            remSleepSeconds: 5_400,
            lightSleepSeconds: 14_400,
            awakeSeconds: 1_800,
            lowestHeartRate: 50,
            averageHeartRate: 54.0,
            averageRmssd: 66.0,
            temperatureDeviation: 0.0,
            sleepStages: stagesDay1
        ))
        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "sleep_\(wakeDay2 - 28_800_000)",
            startTime: wakeDay2 - 28_800_000,
            endTime: wakeDay2,
            durationSeconds: 28_800,
            efficiencyRatio: 0.88,
            deepSleepSeconds: 6_600,
            remSleepSeconds: 5_400,
            lightSleepSeconds: 14_400,
            awakeSeconds: 2_400,
            lowestHeartRate: 51,
            averageHeartRate: 55.0,
            averageRmssd: 64.0,
            temperatureDeviation: 0.05,
            sleepStages: stagesDay2
        ))

        // Select historical Day 1
        await vm.selectDate("2026-06-25")
        #expect(vm.selectedDateString == "2026-06-25")
        #expect(vm.hypnogramEpochs.map(\.stage) == stagesDay1)
        let firstLoadIds = vm.hypnogramEpochs.map(\.id)
        #expect(firstLoadIds.count == 4)

        // Simulate scrubbing an epoch on Day 1
        vm.selectedEpoch = vm.hypnogramEpochs.first

        // Refreshing while viewing Day 1 must preserve Day 1 AND keep identical deterministic epoch IDs
        await vm.refresh()
        #expect(vm.selectedDateString == "2026-06-25")
        #expect(vm.hypnogramEpochs.map(\.id) == firstLoadIds)

        // Switching to Day 2 must clear stale selectedEpoch from Day 1
        await vm.selectDate("2026-06-26")
        #expect(vm.selectedDateString == "2026-06-26")
        #expect(vm.hypnogramEpochs.map(\.stage) == stagesDay2)
        #expect(vm.selectedEpoch == nil)
    }

    @Test("SleepViewModel.refresh(for:) auto-advances from yesterday to newly synced today when user has not pinned a historical date")
    @MainActor
    func testSleepViewModelAutoAdvancesOnNewSyncedDate() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SleepViewModel(database: db)

        let wakeDay1 = try wakeTimestampMs(forDate: "2026-12-22", hour: 7, minute: 0)
        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "sleep_\(wakeDay1 - 28_800_000)",
            startTime: wakeDay1 - 28_800_000,
            endTime: wakeDay1,
            durationSeconds: 28_800,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 7_200,
            remSleepSeconds: 5_400,
            lightSleepSeconds: 14_400,
            awakeSeconds: 1_800,
            lowestHeartRate: 50,
            averageHeartRate: 54.0,
            averageRmssd: 60.0,
            temperatureDeviation: 0.0,
            sleepStages: [.light, .deep, .rem]
        ))

        // Initial launch loads latest available (yesterday)
        await vm.refresh()
        #expect(vm.selectedDateString == "2026-12-22")

        // Morning sync inserts today's sleep episode -> refresh(for: "2026-12-23") must advance automatically
        let wakeDay2 = try wakeTimestampMs(forDate: "2026-12-23", hour: 7, minute: 0)
        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "heuristic_sleep_\(wakeDay2 - 28_800_000)",
            startTime: wakeDay2 - 28_800_000,
            endTime: wakeDay2,
            durationSeconds: 28_800,
            efficiencyRatio: 0.88,
            deepSleepSeconds: 6_000,
            remSleepSeconds: 5_400,
            lightSleepSeconds: 14_400,
            awakeSeconds: 3_000,
            lowestHeartRate: 48,
            averageHeartRate: 52.0,
            averageRmssd: 42.0,
            temperatureDeviation: 0.0,
            sleepStages: [.light, .deep, .rem]
        ))

        await vm.refresh(for: "2026-12-23")
        #expect(vm.selectedDateString == "2026-12-23")
        #expect(vm.overnightDataSource == .rawSensors)

        // If user explicitly steps back to yesterday, a subsequent sync must preserve yesterday
        await vm.selectPreviousDay()
        #expect(vm.selectedDateString == "2026-12-22")
        await vm.refresh(for: "2026-12-23")
        #expect(vm.selectedDateString == "2026-12-22")
    }

    @Test("CoachViewModel detects stale morning Raw Sensors coaching after Ring Burst upgrade and clears after regeneration")
    @MainActor
    func testCoachViewModelStaleRingBurstBannerAndMemoryInterruption() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true)
        let vm = CoachViewModel(database: db, inferenceService: service)

        let wakeMs = try wakeTimestampMs(forDate: "2026-12-23", hour: 7, minute: 0)
        let startMs = wakeMs - 28_800_000

        // Hardware Ring Burst episode exists, while cached coaching was generated from morning raw_sensors
        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "sleep_\(startMs)",
            startTime: startMs,
            endTime: wakeMs,
            durationSeconds: 28_800,
            efficiencyRatio: 0.91,
            deepSleepSeconds: 6_000,
            remSleepSeconds: 6_000,
            lightSleepSeconds: 14_400,
            awakeSeconds: 2_400,
            lowestHeartRate: 48,
            averageHeartRate: 51.0,
            averageRmssd: 39.0,
            temperatureDeviation: 0.0,
            sleepStages: [.light, .deep, .rem]
        ))
        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: "2026-12-23",
            readinessScore: 97,
            sleepScore: 89,
            rhrBaseline: 55.0,
            hrvBaseline: 36.0,
            aiSynthesisMarkdown: "Morning raw sensors summary",
            aiModelTag: "Qwen3-4B-Q4_K_M",
            aiSynthesisGeneratedAt: wakeMs + 3_600_000,
            aiSynthesisSource: "raw_sensors",
            generatedAt: wakeMs + 18_000_000
        ))

        await vm.refresh(for: "2026-12-23")
        #expect(vm.hasUpdatedRingBurstData == true)
        #expect(vm.synthesisText == "Morning raw sensors summary")

        // Regenerating coaching updates source to ring_burst and clears the stale banner
        await vm.generateSynthesis()
        #expect(vm.hasUpdatedRingBurstData == false)
        #expect(!vm.synthesisText.isEmpty)
        let persisted = try #require(try await db.fetchDailyEvaluation(for: "2026-12-23"))
        #expect(persisted.aiSynthesisSource == "ring_burst")
    }

    // MARK: - v0.7 Daily Steps Counter UI & Preferences Tests

    @Test("DailyStepGoalPreference and DistanceUnit default/persist cleanly and format US miles vs metric km")
    func testDailyStepGoalPreferenceAndDistanceFormatting() {
        let previousGoal = UserDefaults.standard.object(forKey: DailyStepGoalPreference.defaultsKey)
        let previousDistanceUnit = UserDefaults.standard.object(forKey: DistanceUnit.defaultsKey)
        defer {
            if let previousGoal {
                UserDefaults.standard.set(previousGoal, forKey: DailyStepGoalPreference.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: DailyStepGoalPreference.defaultsKey)
            }
            if let previousDistanceUnit {
                UserDefaults.standard.set(previousDistanceUnit, forKey: DistanceUnit.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: DistanceUnit.defaultsKey)
            }
        }

        #expect(DailyStepGoalPreference.defaultGoal == 8_000)
        #expect(DailyStepGoalPreference.presets == [4_000, 5_000, 6_000, 7_000, 8_000, 10_000, 12_000, 15_000, 20_000])

        // Unset, zero, or negative falls back to defaultGoal (8,000)
        UserDefaults.standard.removeObject(forKey: DailyStepGoalPreference.defaultsKey)
        #expect(DailyStepGoalPreference.current == 8_000)

        UserDefaults.standard.set(0, forKey: DailyStepGoalPreference.defaultsKey)
        #expect(DailyStepGoalPreference.current == 8_000)

        UserDefaults.standard.set(-500, forKey: DailyStepGoalPreference.defaultsKey)
        #expect(DailyStepGoalPreference.current == 8_000)

        // Valid stored goal persists
        UserDefaults.standard.set(12_000, forKey: DailyStepGoalPreference.defaultsKey)
        #expect(DailyStepGoalPreference.current == 12_000)

        // Grouping formatting
        #expect(DailyStepGoalPreference.formattedGoal(8_000) == "8,000")
        #expect(DailyStepGoalPreference.formattedGoal(15_000) == "15,000")
        #expect(DailyStepGoalPreference.formattedGoal(0) == "0")

        // Independent DistanceUnit preference (defaults to US miles, toggles to km)
        UserDefaults.standard.removeObject(forKey: DistanceUnit.defaultsKey)
        #expect(DistanceUnit.current == .miles)
        UserDefaults.standard.set("km", forKey: DistanceUnit.defaultsKey)
        #expect(DistanceUnit.current == .kilometers)
        UserDefaults.standard.set("invalid", forKey: DistanceUnit.defaultsKey)
        #expect(DistanceUnit.current == .miles)

        #expect(DistanceUnit.miles.formatDistance(meters: 1_609.344) == "1.00 mi")
        #expect(DistanceUnit.kilometers.formatDistance(meters: 2_500.0) == "2.50 km")
        #expect(DistanceUnit.miles.formatDistance(meters: -50.0) == "0.00 mi")
        #expect(DistanceUnit.kilometers.formatDistance(meters: -50.0) == "0.00 km")

        // Backwards-compatible TemperatureUnit helper
        #expect(TemperatureUnit.fahrenheit.formatDistance(meters: 1_609.344) == "1.00 mi")
        #expect(TemperatureUnit.celsius.formatDistance(meters: 2_500.0) == "2.50 km")
    }

    @Test("SettingsViewModel refreshes totalActivityIntervals and exports Activity & Steps CSV/JSON temp files")
    @MainActor
    func testSettingsActivityStatsAndFileBasedExports() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = SettingsViewModel(database: db, keyStore: InMemoryAuthKeyStore())

        let baseTs: Int64 = 1_751_000_040_000
        try await db.saveActivityIntervals([
            ActivityIntervalRecord(
                timestampMs: baseTs,
                metValue: 3.2,
                estimatedSteps: 93,
                activeSeconds: 60,
                activeCalories: 2.7,
                source: "activity_0x50"
            ),
            ActivityIntervalRecord(
                timestampMs: baseTs + 60_000,
                metValue: 2.1,
                estimatedSteps: 36,
                activeSeconds: 60,
                activeCalories: 1.35,
                source: "motion_0x47"
            )
        ])

        await vm.refreshDatabaseStats()
        #expect(vm.totalActivityIntervals == 2)

        // CSV export
        let csv = await vm.exportActivityToCSV()
        #expect(csv.contains("timestampMs,metValue,estimatedSteps,activeSeconds,activeCalories,source"))
        #expect(csv.contains("\(baseTs),3.2,93,60,2.7,activity_0x50"))
        #expect(csv.contains("\(baseTs + 60_000),2.1,36,60,1.35,motion_0x47"))
        #expect(vm.exportFormat == "CSV")
        #expect(vm.exportTitle == "Activity & Steps (CSV)")
        let csvURL = try #require(vm.exportFileURL)
        #expect(csvURL.lastPathComponent == "openring-activity.csv")
        #expect(try String(contentsOf: csvURL, encoding: .utf8) == csv)

        // JSON export
        let json = await vm.exportActivityToJSON()
        #expect(json.contains("\"source\" : \"activity_0x50\""))
        #expect(json.contains("\"estimatedSteps\" : 93"))
        #expect(vm.exportFormat == "JSON")
        #expect(vm.exportTitle == "Activity & Steps (JSON)")
        let jsonURL = try #require(vm.exportFileURL)
        #expect(jsonURL.lastPathComponent == "openring-activity.json")
        #expect(try String(contentsOf: jsonURL, encoding: .utf8) == json)
    }

    @Test("DashboardViewModel loads dailyActivitySummary, trendActivitySummaries, and updates on step goal refresh")
    @MainActor
    func testDashboardDailyActivitySummaryTrendAndGoalRefresh() async throws {
        let db = try DatabaseService(inMemory: true, logger: DiagnosticLogger(capacity: 50))
        let vm = DashboardViewModel(database: db)

        let day1NoonMs = try wakeTimestampMs(forDate: "2026-06-27", hour: 12, minute: 0)
        let day2MorningMs = try wakeTimestampMs(forDate: "2026-06-28", hour: 9, minute: 0)

        try await db.saveActivityIntervals([
            ActivityIntervalRecord(
                timestampMs: day1NoonMs,
                metValue: 3.5,
                estimatedSteps: 100,
                activeSeconds: 60,
                activeCalories: 3.1,
                source: "activity_0x50"
            ),
            ActivityIntervalRecord(
                timestampMs: day2MorningMs,
                metValue: 4.0,
                estimatedSteps: 105,
                activeSeconds: 60,
                activeCalories: 3.7,
                source: "activity_0x50"
            ),
            ActivityIntervalRecord(
                timestampMs: day2MorningMs + 60_000,
                metValue: 2.5,
                estimatedSteps: 60,
                activeSeconds: 60,
                activeCalories: 1.8,
                source: "activity_0x50"
            )
        ])

        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: "2026-06-28",
            readinessScore: 85,
            sleepScore: 86,
            rhrBaseline: 52.0,
            hrvBaseline: 64.0,
            generatedAt: day2MorningMs
        ))

        await vm.refresh(for: "2026-06-28")
        #expect(vm.hasDailyActivity == true)
        let summary = try #require(vm.dailyActivitySummary)
        #expect(summary.dateString == "2026-06-28")
        #expect(summary.totalSteps == 165)
        #expect(summary.usesActivityMetPackets == true)
        #expect(vm.trendActivitySummaries.count == 2)

        await vm.refreshDailyActivity(forDate: "2026-06-28", stepGoal: 10_000)
        #expect(vm.dailyActivitySummary?.stepGoal == 10_000)
        #expect(vm.trendActivitySummaries.allSatisfy { $0.stepGoal == 10_000 })
    }

    @Test("SettingsViewModel.exportSleepFirmwareAuditToText writes openring-sleep-audit.txt and populates export preview")
    @MainActor
    func testSettingsExportSleepFirmwareAuditToText() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let vm = SettingsViewModel(database: db, keyStore: InMemoryAuthKeyStore(), diagnosticLogger: logger)

        let targetDate = "2026-06-29"
        let wakeMs = try wakeTimestampMs(forDate: targetDate, hour: 7, minute: 0)
        let startMs = wakeMs - 25_200_000 // 7h

        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "sleep_\(startMs)",
            startTime: startMs,
            endTime: wakeMs,
            durationSeconds: 25_200,
            efficiencyRatio: 0.85,
            deepSleepSeconds: 3_600,
            remSleepSeconds: 5_400,
            lightSleepSeconds: 12_420,
            awakeSeconds: 3_780,
            lowestHeartRate: 54,
            averageHeartRate: 59.0,
            averageRmssd: 42.0,
            temperatureDeviation: 0.0,
            sleepStages: [.light, .deep, .rem, .light]
        ))
        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: targetDate,
            readinessScore: 84,
            sleepScore: 86,
            rhrBaseline: 53.0,
            hrvBaseline: 44.0,
            generatedAt: wakeMs
        ))

        // Seed 0x42 clock anchor + real captured 0x58 firmware sleep contributors
        let unixSec = UInt32(wakeMs / 1000)
        var timeSyncBody = Data()
        var leUnix = unixSec.littleEndian
        withUnsafeBytes(of: &leUnix) { timeSyncBody.append(contentsOf: $0) }
        timeSyncBody.append(contentsOf: [0x00, 0x00, 0x00, 0x00])

        try await db.saveRawPackets([
            RawIngestionRecord(
                receivedTimestamp: wakeMs,
                packetType: 0x42,
                sequenceId: 1,
                framePayload: timeSyncBody,
                ringTimestampDecisec: 500_000
            ),
            RawIngestionRecord(
                receivedTimestamp: wakeMs + 1_000,
                packetType: 0x58,
                sequenceId: 2,
                framePayload: Data([0x49, 0x60, 0x63, 0x4C, 0x56, 0x47, 0x47]),
                ringTimestampDecisec: 500_010
            )
        ])

        let reportText = await vm.exportSleepFirmwareAuditToText()
        #expect(!reportText.isEmpty)
        #expect(vm.exportFormat == "TXT")
        #expect(vm.exportTitle == "Sleep Firmware Audit")
        #expect(vm.showingExportSheet == true)
        #expect(!vm.exportPreviewText.isEmpty)
        #expect(vm.exportPreviewText.contains(targetDate))
        #expect(reportText.contains("0x58"))
        #expect(reportText.contains("73"))

        let fileURL = try #require(vm.exportFileURL)
        #expect(fileURL.lastPathComponent == "openring-sleep-audit.txt")
        let diskContents = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(diskContents == reportText)
    }

    @Test("DateNavigationHeader formats labels, computes selectable calendar range, and snaps gap taps to nearest synced date")
    func testDateNavigationHeaderMenuLabels() throws {
        var calendar = Calendar(identifier: .gregorian)
        let tz = try #require(TimeZone(secondsFromGMT: 0))
        calendar.timeZone = tz

        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12)))

        #expect(DateNavigationHeader.menuLabel(for: "2026-12-24", today: today, calendar: calendar) == "Dec 24, 2026 · Today")
        #expect(DateNavigationHeader.menuLabel(for: "2026-12-23", today: today, calendar: calendar) == "Dec 23, 2026 · Yesterday")
        #expect(DateNavigationHeader.menuLabel(for: "2026-12-22", today: today, calendar: calendar) == "Tue, Dec 22, 2026")
        #expect(DateNavigationHeader.menuLabel(for: "2026-12-21", today: today, calendar: calendar) == "Mon, Dec 21, 2026")
        #expect(DateNavigationHeader.menuLabel(for: "not-a-date", today: today, calendar: calendar) == "not-a-date")
        #expect(DateNavigationHeader.menuLabel(for: "", today: today, calendar: calendar) == "")

        // Graphical mini-calendar bounds & nearest-date resolution
        let dates = ["2026-12-19", "2026-12-21", "2026-12-24"]
        let range = DateNavigationHeader.availableDateRange(from: dates, fallbackDate: today, calendar: calendar)
        #expect(DateNavigationHeader.formatDate(range.lowerBound, calendar: calendar) == "2026-12-19")
        #expect(DateNavigationHeader.formatDate(range.upperBound, calendar: calendar) == "2026-12-24")

        // Exact hit
        let exactPick = try #require(DateNavigationHeader.parseDate("2026-12-21", calendar: calendar))
        #expect(DateNavigationHeader.resolveSelection(for: exactPick, availableDates: dates, calendar: calendar) == "2026-12-21")

        // Gap day closer to Dec 24 (Dec 23 -> 1 day from 24 vs 2 days from 21)
        let gapCloserLater = try #require(DateNavigationHeader.parseDate("2026-12-23", calendar: calendar))
        #expect(DateNavigationHeader.resolveSelection(for: gapCloserLater, availableDates: dates, calendar: calendar) == "2026-12-24")

        // Exact midpoint tie (Dec 20 between Dec 19 and Dec 21 -> deterministic earlier date Dec 19)
        let exactTie = try #require(DateNavigationHeader.parseDate("2026-12-20", calendar: calendar))
        #expect(DateNavigationHeader.resolveSelection(for: exactTie, availableDates: dates, calendar: calendar) == "2026-12-19")

        // Empty available dates
        #expect(DateNavigationHeader.resolveSelection(for: exactPick, availableDates: [], calendar: calendar) == nil)
    }

    @Test("SettingsViewModel.runWorkoutFeatureModeProbe fails gracefully when ring is disconnected or BLE engine is absent")
    @MainActor
    func testSettingsWorkoutFeatureProbeFailsGracefullyWhenDisconnected() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)

        // 1. Disconnected real BLEEngine
        let bleEngine = BLEEngine(authKey: Data(repeating: 0xAB, count: 16), logger: logger)
        let vm = SettingsViewModel(
            database: db,
            bleEngine: bleEngine,
            keyStore: InMemoryAuthKeyStore(),
            diagnosticLogger: logger
        )

        #expect(vm.isConnectedAndAuthenticated == false)
        vm.updateBLEState(.connected(authenticated: false))
        #expect(vm.isConnected == true)
        #expect(vm.isConnectedAndAuthenticated == false)
        vm.updateBLEState(.connected(authenticated: true))
        #expect(vm.isConnectedAndAuthenticated == true)
        vm.updateBLEState(.disconnected)
        #expect(vm.isConnectedAndAuthenticated == false)

        let disconnectedResult = await vm.runWorkoutFeatureModeProbe(listenSeconds: 0.1)
        #expect(disconnectedResult == nil)
        #expect(vm.isRunningWorkoutProbe == false)
        #expect(vm.workoutProbeStatus == nil)
        #expect(vm.showingExportSheet == false)
        #expect(vm.workoutProbeFileURL == nil)
        let disconnectedError = try #require(vm.exportErrorMessage)
        #expect(disconnectedError.contains("Workout HR (0x22) probe failed"))

        // 2. Nil BLEEngine fallback
        let nilEngineVM = SettingsViewModel(
            database: db,
            bleEngine: nil,
            keyStore: InMemoryAuthKeyStore(),
            diagnosticLogger: logger
        )
        let nilResult = await nilEngineVM.runWorkoutFeatureModeProbe(listenSeconds: 0.1)
        #expect(nilResult == nil)
        #expect(nilEngineVM.isRunningWorkoutProbe == false)
        #expect(nilEngineVM.workoutProbeStatus == nil)
        let nilError = try #require(nilEngineVM.exportErrorMessage)
        #expect(nilError.contains("BLE engine is unavailable"))
    }

    // MARK: - v0.8 Workout Tracking, 5-Tab Shell & Heart Rate Zone Preferences Tests

    @Test("OpenRingTab exposes 5-tab order and HeartRateZonePreference computes Tanaka + manual Max HR override cleanly")
    func testFiveTabOrderAndHeartRateZonePreferences() {
        #expect(OpenRingTab.allCases == [.readiness, .sleep, .workouts, .recovery, .settings])
        #expect(OpenRingTab.readiness.rawValue == 0)
        #expect(OpenRingTab.sleep.rawValue == 1)
        #expect(OpenRingTab.workouts.rawValue == 2)
        #expect(OpenRingTab.recovery.rawValue == 3)
        #expect(OpenRingTab.settings.rawValue == 4)

        let prevAge = UserDefaults.standard.object(forKey: HeartRateZonePreference.ageDefaultsKey)
        let prevOverride = UserDefaults.standard.object(forKey: HeartRateZonePreference.manualMaxHrOverrideDefaultsKey)
        defer {
            if let prevAge {
                UserDefaults.standard.set(prevAge, forKey: HeartRateZonePreference.ageDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: HeartRateZonePreference.ageDefaultsKey)
            }
            if let prevOverride {
                UserDefaults.standard.set(prevOverride, forKey: HeartRateZonePreference.manualMaxHrOverrideDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: HeartRateZonePreference.manualMaxHrOverrideDefaultsKey)
            }
        }

        // Default age 30 -> Tanaka 208 - 0.7 * 30 = 187 bpm
        UserDefaults.standard.removeObject(forKey: HeartRateZonePreference.ageDefaultsKey)
        UserDefaults.standard.removeObject(forKey: HeartRateZonePreference.manualMaxHrOverrideDefaultsKey)
        #expect(HeartRateZonePreference.currentAge == 30)
        #expect(HeartRateZonePreference.tanakaMaxHeartRate == 187)
        #expect(HeartRateZonePreference.manualMaxHeartRateOverride == nil)
        #expect(HeartRateZonePreference.effectiveMaxHeartRate == 187)

        // Custom age 40 -> Tanaka 208 - 28 = 180 bpm
        UserDefaults.standard.set(40, forKey: HeartRateZonePreference.ageDefaultsKey)
        #expect(HeartRateZonePreference.currentAge == 40)
        #expect(HeartRateZonePreference.tanakaMaxHeartRate == 180)
        #expect(HeartRateZonePreference.effectiveMaxHeartRate == 180)

        // Age clamping boundaries
        UserDefaults.standard.set(5, forKey: HeartRateZonePreference.ageDefaultsKey)
        #expect(HeartRateZonePreference.currentAge == HeartRateZonePreference.validAgeRange.lowerBound)
        UserDefaults.standard.set(140, forKey: HeartRateZonePreference.ageDefaultsKey)
        #expect(HeartRateZonePreference.currentAge == HeartRateZonePreference.validAgeRange.upperBound)

        // Manual Max HR override supersedes Tanaka and clamps to valid range
        UserDefaults.standard.set(40, forKey: HeartRateZonePreference.ageDefaultsKey)
        UserDefaults.standard.set(195, forKey: HeartRateZonePreference.manualMaxHrOverrideDefaultsKey)
        #expect(HeartRateZonePreference.manualMaxHeartRateOverride == 195)
        #expect(HeartRateZonePreference.effectiveMaxHeartRate == 195)

        // Clearing override (0) reverts cleanly to Tanaka
        UserDefaults.standard.set(0, forKey: HeartRateZonePreference.manualMaxHrOverrideDefaultsKey)
        #expect(HeartRateZonePreference.manualMaxHeartRateOverride == nil)
        #expect(HeartRateZonePreference.effectiveMaxHeartRate == 180)

        // Verify all 5 standard HR zones produce monotonically increasing BPM bands
        let ranges = HeartRateZone.allCases.map { $0.bpmRange(maxHeartRate: 190) }
        #expect(ranges.count == 5)
        for i in 1..<ranges.count {
            #expect(ranges[i].lowerBound > ranges[i - 1].lowerBound)
            #expect(ranges[i].upperBound >= ranges[i - 1].upperBound)
        }
    }

    @Test("WorkoutViewModel runs live start -> sample -> pause -> resume -> finish lifecycle, gates AI preload, and deletes history")
    @MainActor
    func testWorkoutViewModelLifecyclePauseResumeAndHistoryDelete() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let inferenceService = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)
        let vm = WorkoutViewModel(
            database: db,
            bleEngine: nil,
            inferenceService: inferenceService,
            diagnosticLogger: logger
        )

        await vm.startWorkout(activityType: .running, maxHeartRate: 190)
        #expect(vm.isWorkoutActive == true)
        #expect(vm.isPaused == false)
        #expect(vm.activeMaxHeartRateUsed == 190)
        #expect(await inferenceService.isWorkoutActive == true)

        let baseDate = Date()
        vm.ingestLiveSample(LiveHeartRateSample(timestamp: baseDate, bpm: 120, ibiMs: 500, signalQuality: 0.95, source: .simulated))
        vm.ingestLiveSample(LiveHeartRateSample(timestamp: baseDate.addingTimeInterval(6), bpm: 145, ibiMs: 414, signalQuality: 0.96, source: .simulated))
        vm.ingestLiveSample(LiveHeartRateSample(timestamp: baseDate.addingTimeInterval(12), bpm: 165, ibiMs: 364, signalQuality: 0.94, source: .simulated))

        #expect(vm.liveSamples.count == 3)
        #expect(vm.currentBpm == 165)
        #expect(vm.currentZone == .zone4)
        #expect(vm.liveMaxHeartRate == 165)
        #expect(vm.liveMinHeartRate == 120)

        // Pause must ignore incoming samples
        await vm.pauseWorkout()
        #expect(vm.isPaused == true)
        vm.ingestLiveSample(LiveHeartRateSample(timestamp: baseDate.addingTimeInterval(18), bpm: 175, ibiMs: 343, signalQuality: 0.95, source: .simulated))
        #expect(vm.liveSamples.count == 3)

        // Resume accepts samples again
        await vm.resumeWorkout()
        #expect(vm.isPaused == false)
        vm.ingestLiveSample(LiveHeartRateSample(timestamp: baseDate.addingTimeInterval(24), bpm: 150, ibiMs: 400, signalQuality: 0.97, source: .simulated))
        #expect(vm.liveSamples.count == 4)

        // Finish persists completed workout and clears AI preload suppression
        let completed = try #require(await vm.finishWorkout(discard: false))
        #expect(vm.isWorkoutActive == false)
        #expect(await inferenceService.isWorkoutActive == false)
        #expect(completed.status == .completed)
        #expect(completed.activityType == .running)
        #expect(completed.maxHrUsed == 190)
        #expect(completed.sampleCount == 4)
        #expect(vm.recentWorkouts.contains(where: { $0.sessionId == completed.sessionId }))

        // Delete removes workout and cascades child samples
        await vm.deleteWorkout(sessionId: completed.sessionId)
        #expect(vm.recentWorkouts.isEmpty)
        #expect(await vm.fetchSamples(for: completed.sessionId).isEmpty)
    }

    @Test("WorkoutViewModel surfaces unfinished crash recovery banner and caps completed duration at last checkpoint")
    @MainActor
    func testWorkoutViewModelCrashRecoveryBannerAndSave() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)

        let startMs: Int64 = 1_751_200_000_000
        let lastCheckpointMs = startMs + 600_000 // 10 minutes
        let orphaned = WorkoutSessionRecord(
            sessionId: "workout_crashed_1",
            activityType: .cycling,
            status: .active,
            startTime: startMs,
            endTime: nil,
            activeDurationSeconds: 600,
            pausedDurationSeconds: 0,
            pauseIntervals: [],
            maxHrUsed: 185,
            averageHeartRate: 142.0,
            maxHeartRate: 152,
            minHeartRate: 132,
            sampleCount: 2,
            zoneBreakdown: HRZoneBreakdown(zone3Seconds: 600),
            estimatedCalories: 95.0,
            source: "live_0x22",
            notes: nil,
            lastCheckpointedAt: lastCheckpointMs
        )
        try await db.checkpointWorkoutSession(orphaned, newSamples: [
            WorkoutHRSampleRecord(sessionId: orphaned.sessionId, timestampMs: startMs + 60_000, heartRateBpm: 132.0, hrZone: 3),
            WorkoutHRSampleRecord(sessionId: orphaned.sessionId, timestampMs: lastCheckpointMs, heartRateBpm: 152.0, hrZone: 4)
        ])

        let vm = WorkoutViewModel(database: db, bleEngine: nil, diagnosticLogger: logger)
        await vm.checkForRecoverableSession()
        #expect(vm.recoverableSession?.sessionId == "workout_crashed_1")

        await vm.saveRecoveredSessionAsCompleted()
        #expect(vm.recoverableSession == nil)
        #expect(vm.recentWorkouts.count == 1)
        let saved = try #require(vm.recentWorkouts.first)
        #expect(saved.status == .completed)
        #expect(saved.endTime == lastCheckpointMs)
        #expect(saved.activeDurationSeconds == 600)
        #expect(saved.sampleCount == 2)
    }

    @Test("SettingsViewModel refreshes totalWorkouts and exports RFC 4180 CSV + lossless JSON WorkoutExportBundles")
    @MainActor
    func testSettingsWorkoutsStatsAndCSVJSONExports() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let vm = SettingsViewModel(database: db, keyStore: InMemoryAuthKeyStore(), diagnosticLogger: logger)

        let startMs: Int64 = 1_751_300_000_000
        let endMs = startMs + 1_800_000
        let workout = WorkoutSessionRecord(
            sessionId: "workout_export_1",
            activityType: .hiit,
            status: .completed,
            startTime: startMs,
            endTime: endMs,
            activeDurationSeconds: 1_800,
            pausedDurationSeconds: 60,
            pauseIntervals: [WorkoutPauseInterval(pausedAtMs: startMs + 900_000, resumedAtMs: startMs + 960_000)],
            maxHrUsed: 187,
            averageHeartRate: 156.5,
            maxHeartRate: 179,
            minHeartRate: 112,
            sampleCount: 2,
            zoneBreakdown: HRZoneBreakdown(zone2Seconds: 300, zone3Seconds: 600, zone4Seconds: 700, zone5Seconds: 200),
            estimatedCalories: 342.5,
            source: "live_0x22",
            notes: "Track intervals, \"strong\" finish",
            lastCheckpointedAt: endMs
        )
        try await db.checkpointWorkoutSession(workout, newSamples: [
            WorkoutHRSampleRecord(sessionId: workout.sessionId, timestampMs: startMs + 60_000, heartRateBpm: 140.0, ibiMs: 428, signalQuality: 0.95, hrZone: 3),
            WorkoutHRSampleRecord(sessionId: workout.sessionId, timestampMs: startMs + 600_000, heartRateBpm: 179.0, ibiMs: 335, signalQuality: 0.92, hrZone: 5)
        ])

        await vm.refreshDatabaseStats()
        #expect(vm.totalWorkouts == 1)

        // CSV export with RFC 4180 escaping on notes
        let csv = await vm.exportWorkoutsToCSV()
        #expect(csv.contains("sessionId,activityType,status,startTime,endTime,activeDurationSeconds"))
        #expect(csv.contains("workout_export_1,hiit,completed,\(startMs),\(endMs),1800,60,187,156.5,179,112,2,0,300,600,700,200,342.5,live_0x22,\"Track intervals, \"\"strong\"\" finish\""))
        #expect(vm.exportFormat == "CSV")
        #expect(vm.exportTitle == "Workouts (CSV)")
        let csvURL = try #require(vm.exportFileURL)
        #expect(csvURL.lastPathComponent == "openring-workouts.csv")
        #expect(try String(contentsOf: csvURL, encoding: .utf8) == csv)

        // Lossless JSON export (WorkoutExportBundle array)
        let json = await vm.exportWorkoutsToJSON()
        #expect(vm.exportFormat == "JSON")
        #expect(vm.exportTitle == "Workouts (JSON)")
        let jsonURL = try #require(vm.exportFileURL)
        #expect(jsonURL.lastPathComponent == "openring-workouts.json")
        #expect(try String(contentsOf: jsonURL, encoding: .utf8) == json)

        let decodedBundles = try JSONDecoder().decode([WorkoutExportBundle].self, from: Data(json.utf8))
        #expect(decodedBundles.count == 1)
        #expect(decodedBundles[0].session.sessionId == "workout_export_1")
        #expect(decodedBundles[0].samples.count == 2)
        #expect(decodedBundles[0].samples[1].hrZone == 5)
    }

    // MARK: - v0.9 Overnight SpO2, Daytime Stress & Gen 3 Ring Features Tests

    @Test("SleepViewModel exposes overnight SpO2 summary when present and honest empty state when absent")
    @MainActor
    func testSleepViewModelOvernightSpO2SummaryAndEmptyState() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let vm = SleepViewModel(database: db)

        let wakeDay1 = try wakeTimestampMs(forDate: "2026-07-01", hour: 7, minute: 0)
        let startDay1 = wakeDay1 - 28_800_000
        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "sleep_\(startDay1)",
            startTime: startDay1,
            endTime: wakeDay1,
            durationSeconds: 28_800,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 5_400,
            remSleepSeconds: 5_400,
            lightSleepSeconds: 15_120,
            awakeSeconds: 2_880,
            lowestHeartRate: 51,
            averageHeartRate: 55.0,
            averageRmssd: 62.0,
            temperatureDeviation: 0.0,
            sleepStages: [.light, .deep, .rem, .light]
        ))

        let wakeDay2 = try wakeTimestampMs(forDate: "2026-07-02", hour: 7, minute: 0)
        let startDay2 = wakeDay2 - 28_800_000
        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "sleep_\(startDay2)",
            startTime: startDay2,
            endTime: wakeDay2,
            durationSeconds: 28_800,
            efficiencyRatio: 0.92,
            deepSleepSeconds: 6_000,
            remSleepSeconds: 6_000,
            lightSleepSeconds: 14_400,
            awakeSeconds: 2_400,
            lowestHeartRate: 49,
            averageHeartRate: 53.0,
            averageRmssd: 68.0,
            temperatureDeviation: -0.05,
            sleepStages: [.light, .deep, .rem, .light],
            averageSpO2: 97.5,
            lowestSpO2: 95.0,
            spo2SampleCount: 6,
            breathingRegularityTier: .optimal
        ))
        try await db.saveSpO2Samples([
            SpO2SampleRecord(timestamp: startDay2 + 3_600_000, spo2Percent: 98.0, qualityOrFlags: 1, tag: 0x6F),
            SpO2SampleRecord(timestamp: startDay2 + 7_200_000, spo2Percent: 99.0, qualityOrFlags: 1, tag: 0x6F),
            SpO2SampleRecord(timestamp: startDay2 + 10_800_000, spo2Percent: 97.0, qualityOrFlags: 1, tag: 0x6F),
            SpO2SampleRecord(timestamp: startDay2 + 14_400_000, spo2Percent: 95.0, qualityOrFlags: 1, tag: 0x6F),
            SpO2SampleRecord(timestamp: startDay2 + 18_000_000, spo2Percent: 98.0, qualityOrFlags: 1, tag: 0x6F),
            SpO2SampleRecord(timestamp: startDay2 + 21_600_000, spo2Percent: 98.0, qualityOrFlags: 1, tag: 0x6F)
        ])

        // Night without SpO2 -> honest empty state
        await vm.selectDate("2026-07-01")
        #expect(vm.hasOvernightSpO2 == false)
        #expect(vm.averageSpO2 == nil)
        #expect(vm.lowestSpO2 == nil)
        #expect(vm.highestSpO2 == nil)
        #expect(vm.spo2SampleCount == 0)
        #expect(vm.breathingRegularityTier == nil)

        // Night with SpO2 -> full summary & range populated
        await vm.selectDate("2026-07-02")
        #expect(vm.hasOvernightSpO2 == true)
        #expect(vm.averageSpO2 == 97.5)
        #expect(vm.lowestSpO2 == 95.0)
        #expect(vm.highestSpO2 == 99.0)
        #expect(vm.spo2SampleCount == 6)
        #expect(vm.breathingRegularityTier == .optimal)
    }

    @Test("DashboardViewModel loads Daytime Stress intraday buckets, multi-day trends, and syncs across DateNavigationHeader")
    @MainActor
    func testDashboardViewModelDaytimeStressAndDateNavigation() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let vm = DashboardViewModel(database: db)

        let dates = ["2026-07-03", "2026-07-04"]
        for dateStr in dates {
            let wakeMs = try wakeTimestampMs(forDate: dateStr, hour: 7, minute: 0)
            try await db.saveDailyEvaluation(DailyEvaluationRecord(
                evaluationDate: dateStr,
                readinessScore: 84,
                sleepScore: 85,
                rhrBaseline: 52.0,
                hrvBaseline: 65.0,
                temperatureBaseline: 36.2,
                generatedAt: wakeMs
            ))

            let morningMs = try wakeTimestampMs(forDate: dateStr, hour: 10, minute: 0)
            let afternoonMs = try wakeTimestampMs(forDate: dateStr, hour: 14, minute: 0)
            try await db.saveBiometricSamples([
                BiometricSampleRecord(timestamp: morningMs, heartRateBpm: 56.0, rmssdMs: 74.0, motionIntensity: 0.05, ppgSignalQuality: 0.96),
                BiometricSampleRecord(timestamp: morningMs + 300_000, heartRateBpm: 58.0, rmssdMs: 72.0, motionIntensity: 0.06, ppgSignalQuality: 0.95),
                BiometricSampleRecord(timestamp: afternoonMs, heartRateBpm: 82.0, rmssdMs: 28.0, motionIntensity: 0.08, ppgSignalQuality: 0.94),
                BiometricSampleRecord(timestamp: afternoonMs + 300_000, heartRateBpm: 84.0, rmssdMs: 26.0, motionIntensity: 0.07, ppgSignalQuality: 0.94)
            ])
            try await db.saveTemperatureRecords([
                TemperatureTelemetryRecord(timestamp: morningMs, rawCelsius: 36.4, baselineOffsetCelsius: 0.2),
                TemperatureTelemetryRecord(timestamp: afternoonMs, rawCelsius: 35.8, baselineOffsetCelsius: -0.4)
            ])
        }

        await vm.refresh(for: "2026-07-04")
        #expect(vm.hasDaytimeStress == true)
        let day2Stress = try #require(vm.daytimeStressSummary)
        #expect(day2Stress.dateString == "2026-07-04")
        #expect(day2Stress.validBucketCount == 2)
        #expect(day2Stress.totalTrackedMinutes == 30)
        #expect(vm.trendStressSummaries.count == 2)
        #expect(vm.trendStressSummaries.map(\.dateString) == dates)

        // Navigate backward to 2026-07-03 and confirm Daytime Stress follows date selection
        await vm.selectPreviousDay()
        #expect(vm.selectedDateString == "2026-07-03")
        #expect(vm.daytimeStressSummary?.dateString == "2026-07-03")
        #expect(vm.daytimeStressSummary?.validBucketCount == 2)
    }

    @Test("SettingsViewModel guards Gen 3 SpO2 toggle when disconnected, tracks totalSpO2Samples, and exports SpO2/Stress files")
    @MainActor
    func testSettingsGen3FeaturesSpO2GuardStatsAndExports() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let db = try DatabaseService(inMemory: true, logger: logger)
        let bleEngine = BLEEngine(authKey: Data(repeating: 0xCD, count: 16), logger: logger)
        let vm = SettingsViewModel(
            database: db,
            bleEngine: bleEngine,
            keyStore: InMemoryAuthKeyStore(),
            diagnosticLogger: logger
        )

        // Disconnected feature status & SpO2 toggle guards
        await vm.refreshRingFeatureStatuses()
        #expect(vm.ringFeatureStatuses.isEmpty)
        #expect(vm.isRefreshingFeatures == false)
        #expect(vm.isSpO2SensingEnabled == false)

        await vm.setSpO2SensingEnabled(true)
        #expect(vm.isUpdatingSpO2Mode == false)
        #expect(vm.isSpO2SensingEnabled == false)
        let guardError = try #require(vm.featureStatusError)
        #expect(guardError.contains("Connect and authenticate"))

        // Seed SpO2 + Daytime Stress data
        let morningMs = try wakeTimestampMs(forDate: "2026-07-05", hour: 10, minute: 0)
        try await db.saveSpO2Samples([
            SpO2SampleRecord(timestamp: morningMs - 14_400_000, spo2Percent: 97.5, qualityOrFlags: 2, tag: 0x6F),
            SpO2SampleRecord(timestamp: morningMs - 10_800_000, spo2Percent: 98.0, qualityOrFlags: 1, tag: 0x6F)
        ])
        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: "2026-07-05",
            readinessScore: 86,
            sleepScore: 88,
            rhrBaseline: 52.0,
            hrvBaseline: 64.0,
            temperatureBaseline: 36.2,
            generatedAt: morningMs - 10_800_000
        ))
        try await db.saveBiometricSamples([
            BiometricSampleRecord(timestamp: morningMs, heartRateBpm: 58.0, rmssdMs: 70.0, motionIntensity: 0.05, ppgSignalQuality: 0.96),
            BiometricSampleRecord(timestamp: morningMs + 300_000, heartRateBpm: 60.0, rmssdMs: 68.0, motionIntensity: 0.06, ppgSignalQuality: 0.95)
        ])

        await vm.refreshDatabaseStats()
        #expect(vm.totalSpO2Samples == 2)

        // SpO2 CSV export
        let spo2CSV = await vm.exportSpO2ToCSV()
        #expect(spo2CSV.contains("timestampMs,date,spo2Percent,qualityOrFlags,tag"))
        #expect(spo2CSV.contains(",97.5,2,0x6F"))
        #expect(vm.exportFormat == "CSV")
        #expect(vm.exportTitle == "Overnight SpO2 (CSV)")
        let spo2URL = try #require(vm.exportFileURL)
        #expect(spo2URL.lastPathComponent == "openring-spo2.csv")
        #expect(try String(contentsOf: spo2URL, encoding: .utf8) == spo2CSV)

        // Daytime Stress CSV export
        let stressCSV = await vm.exportDaytimeStressToCSV()
        #expect(stressCSV.contains("date,bucketStartMs,state,stressIndex,avgHrBpm,avgRmssdMs,tempDeltaC,sampleCount"))
        #expect(stressCSV.contains("2026-07-05,"))
        #expect(vm.exportFormat == "CSV")
        #expect(vm.exportTitle == "Daytime Stress (CSV)")
        let stressCSVURL = try #require(vm.exportFileURL)
        #expect(stressCSVURL.lastPathComponent == "openring-daytime-stress.csv")
        #expect(try String(contentsOf: stressCSVURL, encoding: .utf8) == stressCSV)

        // Daytime Stress JSON export
        let stressJSON = await vm.exportDaytimeStressToJSON()
        #expect(vm.exportFormat == "JSON")
        #expect(vm.exportTitle == "Daytime Stress (JSON)")
        let stressJSONURL = try #require(vm.exportFileURL)
        #expect(stressJSONURL.lastPathComponent == "openring-daytime-stress.json")
        #expect(try String(contentsOf: stressJSONURL, encoding: .utf8) == stressJSON)

        let decodedSummaries = try JSONDecoder().decode([DaytimeStressSummary].self, from: Data(stressJSON.utf8))
        #expect(decodedSummaries.count == 1)
        #expect(decodedSummaries[0].dateString == "2026-07-05")
        #expect(decodedSummaries[0].validBucketCount == 1)
    }

    @Test("DEC-005 non-diagnostic UI copy check for BreathingRegularityTier and DaytimeStressState display names")
    func testDec005NonDiagnosticDisplayNamesForSpO2AndDaytimeStress() {
        let forbiddenClinicalTerms = [
            "apnea", "hypopnea", "hypoxia", "hypoxemia", "desaturation",
            "anxiety", "depression", "burnout", "disorder", "diagnos",
            "clinical", "abnormal", "tachycardia", "arrhythmia", "hypertension"
        ]

        let allLabels = BreathingRegularityTier.allCases.map(\.displayName)
            + DaytimeStressState.allCases.map(\.displayName)
            + OuraFeatureId.allCases.map(\.displayName)

        #expect(BreathingRegularityTier.allCases.map(\.displayName) == ["Optimal", "Good", "Fair", "Variations Noted"])
        #expect(DaytimeStressState.allCases.map(\.displayName) == ["Restored", "Relaxed", "Engaged", "Stressed"])

        for label in allLabels {
            let lowered = label.lowercased()
            for term in forbiddenClinicalTerms {
                #expect(!lowered.contains(term), "Forbidden clinical term '\(term)' found in '\(label)'")
            }
        }
    }

    @Test("v1.0 Zero-Telemetry Biometric Air-Gap static audit and DEC-014 GPLv3 attribution verification")
    func testV10ZeroTelemetryBiometricAirGapAndLicenseAudit() throws {
        // Resolve repository root from this test file's path
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent() // OpenRingUITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // OpenRing
        let sourcesDir = repoRoot.appendingPathComponent("Sources", isDirectory: true)
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: sourcesDir, includingPropertiesForKeys: nil) else {
            Issue.record("Failed to enumerate Sources directory at \(sourcesDir.path)")
            return
        }

        let forbiddenNetworkAPIs = [
            "URLSession", "NWConnection", "CFNetwork", "NSURLConnection", "WKWebView", "SFSafariViewController"
        ]
        var scannedFileCount = 0

        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            scannedFileCount += 1
            let relativePath = fileURL.path.replacingOccurrences(of: repoRoot.path + "/", with: "")
            let contents = try String(contentsOf: fileURL, encoding: .utf8)

            // 1. Network APIs are strictly confined to ModelDownloadManager.swift (user-triggered GGUF download only)
            if relativePath != "Sources/OpenRingAI/Model/ModelDownloadManager.swift" {
                for api in forbiddenNetworkAPIs {
                    #expect(!contents.contains(api), "Unauthorized network API '\(api)' found in \(relativePath)")
                }
            } else {
                // ModelDownloadManager must use ephemeral session and NEVER reference biometric storage types
                #expect(contents.contains("URLSessionConfiguration.ephemeral"))
                let forbiddenBiometricRefs = [
                    "BiometricSampleRecord", "SleepEpisodeRecord", "DailyEvaluationRecord",
                    "WorkoutSessionRecord", "SpO2SampleRecord", "TemperatureTelemetryRecord", "DatabaseService"
                ]
                for ref in forbiddenBiometricRefs {
                    #expect(!contents.contains(ref), "ModelDownloadManager must never reference biometric type '\(ref)'")
                }
            }

            // 2. External http(s) URLs are strictly confined to EdgeModelCatalog.swift (pinned HuggingFace weights)
            //    and Theme.swift (informational GitHub repo/release links).
            if relativePath != "Sources/OpenRingAI/Model/EdgeModelCatalog.swift"
                && relativePath != "Sources/OpenRingUI/Theme/Theme.swift"
            {
                #expect(!contents.contains("http://"), "Unexpected http:// URL in \(relativePath)")
                #expect(!contents.contains("https://"), "Unexpected https:// URL in \(relativePath)")
            }
        }
        #expect(scannedFileCount >= 40)

        // 3. Verify DEC-014 GPLv3 + Mobile Store Section 7 Exception in LICENSE
        let licenseURL = repoRoot.appendingPathComponent("LICENSE")
        let licenseText = try String(contentsOf: licenseURL, encoding: .utf8)
        #expect(licenseText.contains("GNU GENERAL PUBLIC LICENSE"))
        #expect(licenseText.contains("App Store"))
    }
}
