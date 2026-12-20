import Testing
import Foundation
@testable import OpenRingAI
@testable import OpenRingCore
@testable import OpenRingStorage

// MARK: - Test Helper Backends

/// Backend that fails a configurable number of times on `generate` before succeeding,
/// used to verify `LLMInferenceService` releases `isBusy` cleanly on thrown errors.
private actor FailingOnceBackend: InferenceBackend {
    var isLoaded: Bool = true
    nonisolated let modelTag: String = "test-failing-once-v1"
    nonisolated let isSimulated: Bool = true
    nonisolated let backendDisplayName: String = "Test Failing-Once Backend"

    private var remainingFailures: Int
    private(set) var generateCallCount: Int = 0

    init(failuresBeforeSuccess: Int = 1) {
        self.remainingFailures = failuresBeforeSuccess
    }

    func loadModel(at path: String) async throws {
        isLoaded = true
    }

    func unloadModel() async {
        isLoaded = false
    }

    func generate(prompt: String, maxTokens: Int) async throws -> AsyncStream<String> {
        generateCallCount += 1
        if remainingFailures > 0 {
            remainingFailures -= 1
            throw InferenceError.generationFailed("Simulated backend failure")
        }
        return AsyncStream { continuation in
            continuation.yield("Recovered ")
            continuation.yield("after ")
            continuation.yield("error.")
            continuation.finish()
        }
    }
}

/// Backend that records every prompt passed to `generate` so tests can verify exact prompt content.
private actor CapturingBackend: InferenceBackend {
    var isLoaded: Bool = true
    nonisolated let modelTag: String = "test-capturing-v1"
    nonisolated let isSimulated: Bool = true
    nonisolated let backendDisplayName: String = "Test Capturing Backend"

    private(set) var capturedPrompts: [String] = []

    func loadModel(at path: String) async throws {
        isLoaded = true
    }

    func unloadModel() async {
        isLoaded = false
    }

    func generate(prompt: String, maxTokens: Int) async throws -> AsyncStream<String> {
        capturedPrompts.append(prompt)
        return AsyncStream { continuation in
            continuation.yield("Captured ")
            continuation.yield("synthesis.")
            continuation.finish()
        }
    }
}

// MARK: - Helper for Timezone-Safe Local Dates

private func localEpochMs(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0) -> Int64 {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    components.timeZone = .current
    let date = Calendar.current.date(from: components) ?? Date()
    return Int64(date.timeIntervalSince1970 * 1000)
}

// MARK: - Test Suite

@Suite("OpenRing Edge AI Suite")
struct OpenRingAITests {

    // MARK: - PromptBuilder Tests

    @Test("PromptBuilder formats populated SleepEpisodeRecord with Sleep Efficiency and real metrics")
    func testPromptBuilderWithPopulatedEpisode() {
        let eval = DailyEvaluationRecord(
            evaluationDate: "2026-05-08",
            readinessScore: 62,
            sleepScore: 74,
            rhrBaseline: 52.0,
            hrvBaseline: 65.0,
            generatedAt: 1000
        )
        let episode = SleepEpisodeRecord(
            sessionId: "night_session_2026_05_08",
            startTime: localEpochMs(year: 2026, month: 5, day: 7, hour: 23, minute: 0),
            endTime: localEpochMs(year: 2026, month: 5, day: 8, hour: 6, minute: 16),
            durationSeconds: 26200, // 7h 16m
            efficiencyRatio: 0.88,  // 88.0%
            deepSleepSeconds: 4200, // 70 min (< 90 min target)
            remSleepSeconds: 4800,  // 80 min (< 90 min target)
            lightSleepSeconds: 15400,
            awakeSeconds: 1800,
            lowestHeartRate: 58,    // +6 bpm vs baseline 52
            averageHeartRate: 61.0,
            averageRmssd: 44.0,     // suppressed vs baseline 65
            temperatureDeviation: 0.55 // elevated strain
        )

        let prompt = PromptBuilder.buildPrompt(evaluation: eval, episode: episode)

        #expect(PromptBuilder.validatePromptStructure(prompt))
        #expect(prompt.hasPrefix("\(PromptBuilder.bosToken)\(PromptBuilder.startHeaderToken)system\(PromptBuilder.endHeaderToken)"))
        #expect(prompt.contains("\(PromptBuilder.startHeaderToken)assistant\(PromptBuilder.endHeaderToken)"))
        #expect(prompt.contains("| Resting Heart Rate (RHR) | 58 bpm | 52 bpm | Elevated (+6 bpm) |"))
        #expect(prompt.contains("| HRV (rMSSD) | 44 ms | 65 ms | Suppressed (-32.3%) |"))
        #expect(prompt.contains("| Total Sleep Duration | 7h 16m | 7h 00m (Target) | Optimal (+16m) |"))
        #expect(prompt.contains("| Sleep Efficiency | 88.0% | 85% (Target) | Optimal (+3.0%) |"))
        #expect(prompt.contains("| Deep Sleep Duration | 70 min | 90 min (Target) | Low (-20 min) |"))
        #expect(prompt.contains("| REM Sleep Duration | 80 min | 90 min (Target) | Low (-10 min) |"))
        #expect(prompt.contains("| Thermal Deviation | +0.55 C | 0.00 C | Elevated (Strain) |"))
        #expect(prompt.contains("| Readiness Index | 62 / 100 | 85 / 100 | Moderate Recovery |"))
        #expect(prompt.contains("| Sleep Score | 74 / 100 | 85 / 100 | Good Rest |"))
    }

    @Test("PromptBuilder guards nil SleepEpisodeRecord gracefully without 0h 0m or Deficit (-420m)")
    func testPromptBuilderWithNilEpisode() {
        let eval = DailyEvaluationRecord(
            evaluationDate: "2026-05-08",
            readinessScore: 78,
            sleepScore: 84,
            rhrBaseline: 52.0,
            hrvBaseline: 60.0,
            generatedAt: 1000
        )

        let prompt = PromptBuilder.buildPrompt(evaluation: eval, episode: nil)

        #expect(PromptBuilder.validatePromptStructure(prompt))
        #expect(prompt.contains("| Resting Heart Rate (RHR) | N/A (No sleep episode synced) | 52 bpm | Unavailable |"))
        #expect(prompt.contains("| HRV (rMSSD) | N/A (No sleep episode synced) | 60 ms | Unavailable |"))
        #expect(prompt.contains("| Total Sleep Duration | N/A (No sleep episode synced) | 7h 00m (Target) | Unavailable |"))
        #expect(prompt.contains("| Sleep Efficiency | N/A (No sleep episode synced) | 85% (Target) | Unavailable |"))
        #expect(prompt.contains("| Deep Sleep Duration | N/A (No sleep episode synced) | 90 min (Target) | Unavailable |"))
        #expect(prompt.contains("| REM Sleep Duration | N/A (No sleep episode synced) | 90 min (Target) | Unavailable |"))
        #expect(prompt.contains("| Thermal Deviation | N/A (No sleep episode synced) | 0.00 C | Unavailable |"))
        #expect(!prompt.contains("0h 0m"))
        #expect(!prompt.contains("Deficit (-420m)"))
        #expect(!prompt.contains("| 0 min |"))
        #expect(prompt.contains("| Readiness Index | 78 / 100 | 85 / 100 | Good Recovery |"))
        #expect(prompt.contains("| Sleep Score | 84 / 100 | 85 / 100 | Good Rest |"))
    }

    @Test("PromptBuilder system prompt enforces non-diagnostic constraints and 3-paragraph format")
    func testSystemPromptConstraints() {
        let systemPrompt = PromptBuilder.systemPrompt
        #expect(systemPrompt.contains("without diagnostic claims or clinical hedging"))
        #expect(systemPrompt.contains("1. Autonomic Load"))
        #expect(systemPrompt.contains("2. Sleep Architecture"))
        #expect(systemPrompt.contains("3. Actionable Recovery Protocol"))
        #expect(systemPrompt.contains("under 140 words"))
    }

    // MARK: - Backend Metadata, Lifecycle & Streaming Tests

    @Test("MockInferenceBackend reports honest simulated status, enforces lifecycle, and streams 3 paragraphs under 140 words")
    func testMockInferenceBackendLifecycleAndFormatting() async throws {
        let backend = MockInferenceBackend(isLoadedInitially: false)
        #expect(backend.isSimulated == true)
        #expect(backend.modelTag == "simulated-mock-v0.1")
        #expect(backend.backendDisplayName == "Simulated AI (Mock Backend — On-Device llama.cpp Deferred)")
        #expect(await backend.isLoaded == false)

        // Generate before load must fail
        await #expect(throws: InferenceError.modelNotLoaded) {
            _ = try await backend.generate(prompt: "test")
        }

        // Empty path must fail
        do {
            try await backend.loadModel(at: "")
            Issue.record("Expected loadModel to throw for empty path")
        } catch let error as InferenceError {
            guard case .modelLoadFailed = error else {
                Issue.record("Unexpected InferenceError: \(error)")
                return
            }
        }

        // Load and stream both strained and optimal outputs
        try await backend.loadModel(at: "simulated://mock")
        #expect(await backend.isLoaded == true)

        for prompt in ["Computed Biometric Status: Critical Recovery", "Computed Biometric Status: Optimal Recovery"] {
            let stream = try await backend.generate(prompt: prompt, maxTokens: 256)
            var output = ""
            var tokenCount = 0
            for await token in stream {
                output.append(token)
                tokenCount += 1
            }

            #expect(tokenCount > 5)
            #expect(!output.isEmpty)

            let paragraphs = output
                .components(separatedBy: "\n\n")
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            #expect(paragraphs.count == 3)

            let words = output.split(whereSeparator: { $0.isWhitespace })
            #expect(words.count < 140)
            #expect(!output.lowercased().contains("diagnose"))
            #expect(!output.lowercased().contains("disease"))
        }

        await backend.unloadModel()
        #expect(await backend.isLoaded == false)
    }

    @Test("LlamaCppBackend honestly reports Phase 6B stub status and validates nonexistent GGUF paths")
    func testLlamaCppBackendStubMetadataAndValidation() async {
        let backend = LlamaCppBackend()
        #expect(backend.isSimulated == true)
        #expect(backend.modelTag == "Llama-3.2-3B-Instruct-Q4_K_M")
        #expect(backend.backendDisplayName == "LlamaCppBackend Stub (llama.cpp Runtime Pending Phase 6B)")
        #expect(await backend.isLoaded == false)

        do {
            try await backend.loadModel(at: "/nonexistent/openring/model.gguf")
            Issue.record("Expected modelLoadFailed for nonexistent file")
        } catch let error as InferenceError {
            if case .modelLoadFailed(let msg) = error {
                #expect(msg.contains("does not exist"))
            } else {
                Issue.record("Unexpected InferenceError: \(error)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    // MARK: - LLMInferenceService Lifecycle & Safety Tests

    @Test("LLMInferenceService exposes honest backendStatus metadata for UI")
    func testBackendStatusReporting() async throws {
        let backend = MockInferenceBackend(isLoadedInitially: false)
        let db = try DatabaseService(inMemory: true)
        let logger = DiagnosticLogger(capacity: 50)
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)

        let beforeLoad = await service.backendStatus()
        #expect(beforeLoad.modelTag == "simulated-mock-v0.1")
        #expect(beforeLoad.displayName == "Simulated AI (Mock Backend — On-Device llama.cpp Deferred)")
        #expect(beforeLoad.isSimulated == true)
        #expect(beforeLoad.isLoaded == false)

        try await service.loadModel(at: "simulated://mock")
        let afterLoad = await service.backendStatus()
        #expect(afterLoad.isLoaded == true)

        await service.unloadModel()
        let afterUnload = await service.backendStatus()
        #expect(afterUnload.isLoaded == false)
    }

    @Test("LLMInferenceService foreground gate blocks loadModel, synthesizeDailyRecovery, and streamCustomPrompt in background")
    func testForegroundGateBlocksLoadAndInference() async throws {
        let backend = MockInferenceBackend(isLoadedInitially: false)
        let db = try DatabaseService(inMemory: true)
        let logger = DiagnosticLogger(capacity: 50)
        let service = LLMInferenceService(backend: backend, database: db, isForeground: false, logger: logger)

        #expect(await service.isForeground == false)

        // 1. loadModel blocked in background
        await #expect(throws: InferenceError.backgroundExecutionBlocked) {
            try await service.loadModel(at: "simulated://mock")
        }
        #expect(await backend.isLoaded == false)

        // 2. synthesizeDailyRecovery blocked in background
        await #expect(throws: InferenceError.backgroundExecutionBlocked) {
            _ = try await service.synthesizeDailyRecovery(for: "2026-05-08")
        }

        // 3. streamCustomPrompt blocked in background
        await #expect(throws: InferenceError.backgroundExecutionBlocked) {
            _ = try await service.streamCustomPrompt("test prompt")
        }

        // Verify diagnostic warnings were logged under .ai subsystem
        let aiLogs = await logger.entries(subsystem: .ai)
        #expect(aiLogs.count >= 3)
        #expect(aiLogs.allSatisfy { $0.subsystem == .ai && $0.level == .warning })

        // Transitioning to foreground unblocks loadModel and streaming
        await service.setForeground(true)
        #expect(await service.isForeground == true)
        try await service.loadModel(at: "simulated://mock")
        #expect(await backend.isLoaded == true)
    }

    @Test("LLMInferenceService resets isBusy when backend.generate throws so subsequent calls succeed")
    func testIsBusyRecoveryAfterBackendThrow() async throws {
        let db = try DatabaseService(inMemory: true)
        let evalDate = "2026-05-08"
        try await db.saveDailyEvaluation(
            DailyEvaluationRecord(
                evaluationDate: evalDate,
                readinessScore: 80,
                sleepScore: 85,
                rhrBaseline: 52.0,
                hrvBaseline: 60.0,
                generatedAt: 1000
            )
        )

        // Part A: synthesizeDailyRecovery recovery
        let synthBackend = FailingOnceBackend(failuresBeforeSuccess: 1)
        let logger = DiagnosticLogger(capacity: 50)
        let synthService = LLMInferenceService(backend: synthBackend, database: db, isForeground: true, logger: logger)

        await #expect(throws: InferenceError.generationFailed("Simulated backend failure")) {
            _ = try await synthService.synthesizeDailyRecovery(for: evalDate)
        }
        #expect(await synthService.isBusy == false)

        let secondStream = try await synthService.synthesizeDailyRecovery(for: evalDate)
        var recoveredText = ""
        for await token in secondStream {
            recoveredText.append(token)
        }
        #expect(recoveredText == "Recovered after error.")
        #expect(await synthService.isBusy == false)

        // Part B: streamCustomPrompt recovery
        let customBackend = FailingOnceBackend(failuresBeforeSuccess: 1)
        let customService = LLMInferenceService(backend: customBackend, database: db, isForeground: true, logger: logger)

        await #expect(throws: InferenceError.generationFailed("Simulated backend failure")) {
            _ = try await customService.streamCustomPrompt("prompt 1")
        }
        #expect(await customService.isBusy == false)

        let customStream = try await customService.streamCustomPrompt("prompt 2")
        var customOutput = ""
        for await token in customStream {
            customOutput.append(token)
        }
        #expect(customOutput == "Recovered after error.")
        #expect(await customService.isBusy == false)
    }

    @Test("LLMInferenceService persists synthesis with fresh timestamp and clears isBusy BEFORE AsyncStream finishes")
    func testPersistenceCompletedBeforeStreamFinishes() async throws {
        let db = try DatabaseService(inMemory: true)
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let logger = DiagnosticLogger(capacity: 50)
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)

        let evalDate = "2026-05-08"
        let staleTimestamp: Int64 = 1_000
        try await db.saveDailyEvaluation(
            DailyEvaluationRecord(
                evaluationDate: evalDate,
                readinessScore: 86,
                sleepScore: 91,
                rhrBaseline: 50.0,
                hrvBaseline: 68.0,
                temperatureBaseline: 33.4,
                aiSynthesisMarkdown: nil,
                aiModelTag: nil,
                generatedAt: staleTimestamp
            )
        )

        let stream = try await service.synthesizeDailyRecovery(for: evalDate)
        var streamedText = ""
        for await token in stream {
            streamedText.append(token)
        }

        // Immediately check SQLite and isBusy WITHOUT any Task.sleep!
        #expect(!streamedText.isEmpty)
        #expect(await service.isBusy == false)

        let persisted = try await db.fetchDailyEvaluation(for: evalDate)
        #expect(persisted?.aiSynthesisMarkdown == streamedText)
        #expect(persisted?.aiModelTag == "simulated-mock-v0.1")
        #expect(persisted?.temperatureBaseline == 33.4)
        #expect((persisted?.generatedAt ?? 0) > staleTimestamp)

        // Verify diagnostic entries captured start and completion
        let aiLogs = await logger.entries(subsystem: .ai)
        #expect(aiLogs.contains { $0.message.contains("Starting synthesis for \(evalDate)") })
        #expect(aiLogs.contains { $0.message.contains("Completed and persisted synthesis for \(evalDate)") })
    }

    @Test("LLMInferenceService looks up SleepEpisodeRecord matching requested historical date rather than latest")
    func testDateMatchedSleepEpisodeLookup() async throws {
        let db = try DatabaseService(inMemory: true)
        let backend = CapturingBackend()
        let logger = DiagnosticLogger(capacity: 50)
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)

        // Older day (2026-05-07): Strained night
        let may7Episode = SleepEpisodeRecord(
            sessionId: "sleep_2026_05_07",
            startTime: localEpochMs(year: 2026, month: 5, day: 6, hour: 23, minute: 30),
            endTime: localEpochMs(year: 2026, month: 5, day: 7, hour: 6, minute: 30),
            durationSeconds: 25200,
            efficiencyRatio: 0.79,
            deepSleepSeconds: 3000, // 50 min
            remSleepSeconds: 3600,  // 60 min
            lightSleepSeconds: 15000,
            awakeSeconds: 3600,
            lowestHeartRate: 64,
            averageHeartRate: 68.0,
            averageRmssd: 32.0,
            temperatureDeviation: 0.75
        )
        try await db.saveSleepEpisode(may7Episode)
        try await db.saveDailyEvaluation(
            DailyEvaluationRecord(
                evaluationDate: "2026-05-07",
                readinessScore: 54,
                sleepScore: 68,
                rhrBaseline: 52.0,
                hrvBaseline: 64.0,
                generatedAt: 1000
            )
        )

        // Newer day (2026-05-08): Optimal night (this is the global latest episode!)
        let may8Episode = SleepEpisodeRecord(
            sessionId: "sleep_2026_05_08",
            startTime: localEpochMs(year: 2026, month: 5, day: 7, hour: 22, minute: 30),
            endTime: localEpochMs(year: 2026, month: 5, day: 8, hour: 7, minute: 0),
            durationSeconds: 30600,
            efficiencyRatio: 0.94,
            deepSleepSeconds: 6600, // 110 min
            remSleepSeconds: 6000,  // 100 min
            lightSleepSeconds: 16200,
            awakeSeconds: 1800,
            lowestHeartRate: 48,
            averageHeartRate: 51.0,
            averageRmssd: 82.0,
            temperatureDeviation: 0.05
        )
        try await db.saveSleepEpisode(may8Episode)
        try await db.saveDailyEvaluation(
            DailyEvaluationRecord(
                evaluationDate: "2026-05-08",
                readinessScore: 93,
                sleepScore: 95,
                rhrBaseline: 52.0,
                hrvBaseline: 64.0,
                generatedAt: 2000
            )
        )

        // Also add a day with NO sleep episode (2026-05-09)
        try await db.saveDailyEvaluation(
            DailyEvaluationRecord(
                evaluationDate: "2026-05-09",
                readinessScore: 75,
                sleepScore: 75,
                rhrBaseline: 52.0,
                hrvBaseline: 64.0,
                generatedAt: 3000
            )
        )

        // Request synthesis for the HISTORICAL date 2026-05-07
        let streamMay7 = try await service.synthesizeDailyRecovery(for: "2026-05-07")
        for await _ in streamMay7 {}

        // Request synthesis for 2026-05-09 (no episode for that date)
        let streamMay9 = try await service.synthesizeDailyRecovery(for: "2026-05-09")
        for await _ in streamMay9 {}

        let prompts = await backend.capturedPrompts
        #expect(prompts.count == 2)

        // First prompt must use May 7 metrics, NOT May 8's latest episode
        let may7Prompt = prompts[0]
        #expect(may7Prompt.contains("| Resting Heart Rate (RHR) | 64 bpm |"))
        #expect(may7Prompt.contains("| HRV (rMSSD) | 32 ms |"))
        #expect(may7Prompt.contains("| Sleep Efficiency | 79.0% | 85% (Target) | Low (-6.0%) |"))
        #expect(may7Prompt.contains("| Thermal Deviation | +0.75 C |"))
        #expect(!may7Prompt.contains("48 bpm"))
        #expect(!may7Prompt.contains("82 ms"))

        // Second prompt must render N/A instead of leaking May 8's latest episode
        let may9Prompt = prompts[1]
        #expect(may9Prompt.contains("N/A (No sleep episode synced)"))
        #expect(!may9Prompt.contains("48 bpm"))
        #expect(!may9Prompt.contains("0h 0m"))
    }

    @Test("PromptBuilder includes DEC-024 Recovery Index & sleep latency/restfulness when available and LLMInferenceService preserves v4 fields on save")
    func testDec024PromptEnrichmentAndV4FieldPreservation() async throws {
        let db = try DatabaseService(inMemory: true)
        let backend = CapturingBackend()
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true)

        let sleepContrib = SleepContributors(
            totalSleep: 96,
            efficiency: 100,
            deepSleep: 90,
            remSleep: 95,
            latency: 100,
            timing: 92,
            restfulness: 88
        )
        let readinessContrib = ReadinessContributors(
            rhrScore: 100,
            hrvBalanceScore: 94,
            recoveryIndexScore: 100,
            recoveryIndexHours: 6.4,
            previousNightSleepScore: sleepContrib.compositeScore,
            sleepBalanceScore: 96,
            temperatureScore: 100,
            respiratoryRateScore: nil
        )
        let record = DailyEvaluationRecord(
            evaluationDate: "2026-12-19",
            readinessScore: readinessContrib.compositeScore,
            sleepScore: sleepContrib.compositeScore,
            rhrBaseline: 51.0,
            hrvBaseline: 64.0,
            temperatureBaseline: 33.5,
            rhrBaseline60d: 52.0,
            hrvBaseline60d: 62.0,
            sleepDurationBaseline14d: 450.0,
            sleepDurationBaseline60d: 445.0,
            recoveryIndexHours: 6.4,
            sleepContributors: sleepContrib,
            readinessContributors: readinessContrib,
            generatedAt: 1_000
        )
        try await db.saveDailyEvaluation(record)

        let stream = try await service.synthesizeDailyRecovery(for: "2026-12-19")
        for await _ in stream {}

        let prompts = await backend.capturedPrompts
        #expect(prompts.count == 1)
        #expect(prompts[0].contains("| Recovery Index | 6.4 h |"))
        #expect(prompts[0].contains("| Sleep Latency Score | 100 / 100 |"))
        #expect(prompts[0].contains("| Sleep Restfulness Score | 88 / 100 |"))
        #expect(PromptBuilder.validatePromptStructure(prompts[0]) == true)

        // Persisting AI synthesis MUST preserve all 7 v4 columns intact!
        let persisted = try #require(try await db.fetchDailyEvaluation(for: "2026-12-19"))
        #expect(persisted.aiSynthesisMarkdown != nil)
        #expect(persisted.rhrBaseline60d == 52.0)
        #expect(persisted.hrvBaseline60d == 62.0)
        #expect(persisted.sleepDurationBaseline14d == 450.0)
        #expect(persisted.sleepDurationBaseline60d == 445.0)
        #expect(persisted.recoveryIndexHours == 6.4)
        #expect(persisted.sleepContributors == sleepContrib)
        #expect(persisted.readinessContributors == readinessContrib)
    }
}
