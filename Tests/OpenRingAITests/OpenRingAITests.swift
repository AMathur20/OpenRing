import Testing
import Foundation
import CryptoKit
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

/// Backend that emits `<think>...</think>` reasoning tags before visible text to test sanitization before persistence.
private actor ThinkingEmittingBackend: InferenceBackend {
    var isLoaded: Bool = true
    nonisolated let modelTag: String = "test-thinking-v1"
    nonisolated let isSimulated: Bool = true
    nonisolated let backendDisplayName: String = "Test Thinking Backend"

    func loadModel(at path: String) async throws { isLoaded = true }
    func unloadModel() async { isLoaded = false }

    func generate(prompt: String, maxTokens: Int) async throws -> AsyncStream<String> {
        AsyncStream { continuation in
            continuation.yield("<think>\nHidden internal reasoning.\n</think>\n\n")
            continuation.yield("Clean recovery advice.")
            continuation.finish()
        }
    }
}

/// Deterministic offline `ModelDownloading` mock writing controlled payload bytes and progress callbacks.
private final class MockModelDownloader: ModelDownloading, @unchecked Sendable {
    let payload: Data
    let progressChunks: Int
    let errorToThrow: Error?

    init(payload: Data, progressChunks: Int = 4, errorToThrow: Error? = nil) {
        self.payload = payload
        self.progressChunks = max(1, progressChunks)
        self.errorToThrow = errorToThrow
    }

    func download(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (_ bytesWritten: Int64, _ totalBytes: Int64) -> Void
    ) async throws {
        if let errorToThrow {
            throw errorToThrow
        }
        let total = Int64(payload.count)
        let chunkSize = max(1, payload.count / progressChunks)
        var written: Int64 = 0
        while written < total {
            written = min(total, written + Int64(chunkSize))
            onProgress(written, total)
        }
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try payload.write(to: destinationURL, options: .atomic)
    }
}

private func sha256Hex(of data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private final class ExcludedURLRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func record(_ url: URL) {
        lock.lock()
        urls.append(url.standardizedFileURL)
        lock.unlock()
    }

    func snapshot() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}

private actor CallbackRecorder {
    private(set) var events: [(modelId: String?, path: String?)] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func record(descriptor: EdgeModelDescriptor?, fileURL: URL?) {
        events.append((descriptor?.id, fileURL?.path))
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func waitForCount(_ target: Int) async {
        while events.count < target {
            await withCheckedContinuation { cont in
                waiters.append(cont)
            }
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
        #expect(prompt.hasPrefix("\(PromptBuilder.imStartToken)system\n"))
        #expect(prompt.contains("Generate recovery synthesis. /no_think\(PromptBuilder.imEndToken)"))
        #expect(prompt.contains("\(PromptBuilder.imStartToken)assistant\n\(PromptBuilder.thinkOpenToken)\n\n\(PromptBuilder.thinkCloseToken)"))
        #expect(prompt.contains("| Resting Heart Rate (RHR) | 58 bpm | 52 bpm | Elevated (+6 bpm) |"))
        #expect(prompt.contains("| HRV (rMSSD) | 44 ms | 65 ms | Suppressed (-32.3%) |"))
        #expect(prompt.contains("| Total Sleep Duration | 7h 16m | 7h 00m (Target) | Optimal (+16m) |"))
        #expect(prompt.contains("| Sleep Efficiency | 88.0% | 85% (Target) | Optimal (+3.0%) |"))
        #expect(prompt.contains("| Deep Sleep Duration | 70 min | 90 min (Target) | Low (-20 min) |"))
        #expect(prompt.contains("| REM Sleep Duration | 80 min | 90 min (Target) | Low (-10 min) |"))
        #expect(prompt.contains("| Thermal Deviation | +0.55 C | 0.00 C | Elevated (Strain) |"))
        #expect(prompt.contains("| Readiness Index | 62 / 100 | 85 / 100 | Moderate Recovery |"))
        #expect(prompt.contains("| Sleep Score | 74 / 100 | 85 / 100 | Good Rest |"))

        // Legacy Llama-3.2 format remains supported and validated
        let llama3Prompt = PromptBuilder.buildPrompt(evaluation: eval, episode: episode, format: .llama3)
        #expect(PromptBuilder.validatePromptStructure(llama3Prompt))
        #expect(llama3Prompt.hasPrefix("\(PromptBuilder.bosToken)\(PromptBuilder.startHeaderToken)system\(PromptBuilder.endHeaderToken)"))
        #expect(llama3Prompt.contains("\(PromptBuilder.startHeaderToken)assistant\(PromptBuilder.endHeaderToken)"))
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

    @Test("PromptBuilder system prompt enforces non-diagnostic constraints and 3-section formatted headings")
    func testSystemPromptConstraints() {
        let systemPrompt = PromptBuilder.systemPrompt
        #expect(systemPrompt.contains("without diagnostic claims or clinical hedging"))
        #expect(systemPrompt.contains("1. Autonomic Load"))
        #expect(systemPrompt.contains("2. Sleep Architecture"))
        #expect(systemPrompt.contains("3. Actionable Recovery Protocol"))
        #expect(systemPrompt.contains("**Autonomic Load**"))
        #expect(systemPrompt.contains("**Sleep Architecture**"))
        #expect(systemPrompt.contains("**Actionable Recovery Protocol**"))
        #expect(systemPrompt.contains("blank line"))
        #expect(systemPrompt.contains("under 140 words"))
    }

    // MARK: - Backend Metadata, Lifecycle & Streaming Tests

    @Test("MockInferenceBackend reports honest simulated status, enforces lifecycle, and streams 3 paragraphs under 140 words")
    func testMockInferenceBackendLifecycleAndFormatting() async throws {
        let backend = MockInferenceBackend(isLoadedInitially: false)
        #expect(backend.isSimulated == true)
        #expect(backend.modelTag == "simulated-mock-v0.1")
        #expect(backend.backendDisplayName == "Simulated AI (Offline Fallback)")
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

    @Test("LlamaCppBackend reports compile-time runtime status and validates nonexistent and non-GGUF files")
    func testLlamaCppBackendStubMetadataAndValidation() async throws {
        let backend = LlamaCppBackend()
        #expect(backend.isSimulated == !LlamaCppBackend.isRuntimeCompiledWithLlamaCpp)
        #expect(backend.modelTag == EdgeModelCatalog.qwen3Standard.modelTag)
        #expect(await backend.isLoaded == false)

        if LlamaCppBackend.isRuntimeCompiledWithLlamaCpp {
            #expect(backend.backendDisplayName.contains("On-Device AI"))
            #expect(backend.backendDisplayName.contains("Metal"))
        } else {
            #expect(backend.backendDisplayName.contains("Fallback"))
        }

        // 1. Nonexistent path throws modelLoadFailed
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

        // 2. Existing file without GGUF magic header throws modelLoadFailed before calling C runtime
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("openring-invalid-\(UUID().uuidString).gguf")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try Data("NOT_A_GGUF_FILE".utf8).write(to: tempURL)

        do {
            try await backend.loadModel(at: tempURL.path)
            Issue.record("Expected modelLoadFailed for invalid GGUF magic header")
        } catch let error as InferenceError {
            if case .modelLoadFailed(let msg) = error {
                #expect(msg.contains("Invalid GGUF file header"))
            } else {
                Issue.record("Unexpected InferenceError: \(error)")
            }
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
        #expect(beforeLoad.displayName == "Simulated AI (Offline Fallback)")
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

    // MARK: - Phase 6B Edge AI Tests (Catalog, Download Manager, Thinking Filter, Dynamic Switching)

    @Test("EdgeModelCatalog pins Apache 2.0 Qwen3 SHA-256 metadata and recommends tier by physical RAM")
    func testEdgeModelCatalogMetadataAndRAMRecommendation() {
        #expect(EdgeModelCatalog.allModels.count == 2)
        #expect(EdgeModelCatalog.model(id: "qwen3-1.7b-q4_k_m") == EdgeModelCatalog.qwen3Compact)
        #expect(EdgeModelCatalog.model(id: "qwen3-4b-q4_k_m") == EdgeModelCatalog.qwen3Standard)
        #expect(EdgeModelCatalog.model(id: "unknown-id") == nil)

        #expect(EdgeModelCatalog.qwen3Compact.expectedFileSizeBytes == 1_107_409_472)
        #expect(EdgeModelCatalog.qwen3Compact.sha256Hex == "b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897")
        #expect(EdgeModelCatalog.qwen3Compact.license == "Apache 2.0")
        #expect(EdgeModelCatalog.qwen3Compact.downloadURL.absoluteString.contains("d7f544eead698dbd1f15126ef60b45a1e1933222"))

        #expect(EdgeModelCatalog.qwen3Standard.expectedFileSizeBytes == 2_497_281_312)
        #expect(EdgeModelCatalog.qwen3Standard.sha256Hex == "f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a")
        #expect(EdgeModelCatalog.qwen3Standard.license == "Apache 2.0")
        #expect(EdgeModelCatalog.qwen3Standard.downloadURL.absoluteString.contains("22c9fc8a8c7700b76a1789366280a6a5a1ad1120"))

        // RAM tier recommendations
        #expect(EdgeModelCatalog.recommendedModel(physicalMemoryBytes: 4_000_000_000) == EdgeModelCatalog.qwen3Compact)
        #expect(EdgeModelCatalog.recommendedModel(physicalMemoryBytes: 6_000_000_000) == EdgeModelCatalog.qwen3Compact)
        #expect(EdgeModelCatalog.recommendedModel(physicalMemoryBytes: 7_499_999_999) == EdgeModelCatalog.qwen3Compact)
        #expect(EdgeModelCatalog.recommendedModel(physicalMemoryBytes: 7_500_000_000) == EdgeModelCatalog.qwen3Standard)
        #expect(EdgeModelCatalog.recommendedModel(physicalMemoryBytes: 8_589_934_592) == EdgeModelCatalog.qwen3Standard)
        #expect(EdgeModelCatalog.recommendedModel(physicalMemoryBytes: 17_179_869_184) == EdgeModelCatalog.qwen3Standard)
    }

    @Test("PromptBuilder.stripThinkingTags and ThinkingTagStreamFilter suppress <think> blocks cleanly")
    func testStripThinkingTagsAndStreamFilter() {
        #expect(PromptBuilder.stripThinkingTags("<think>internal</think>\n\nActual synthesis.") == "Actual synthesis.")
        #expect(PromptBuilder.stripThinkingTags("<think>\nline 1\nline 2\n</think>\n\nParagraph 1.") == "Paragraph 1.")
        #expect(PromptBuilder.stripThinkingTags("Prefix <think>unclosed reasoning tail") == "Prefix")
        #expect(PromptBuilder.stripThinkingTags("No tags here.") == "No tags here.")

        var filter = ThinkingTagStreamFilter()
        let chunks = ["<th", "ink>hidden ", "thoughts</th", "ink>\n\n", "Autonomic ", "load is optimal."]
        var streamed = ""
        for chunk in chunks {
            streamed.append(filter.append(chunk))
        }
        streamed.append(filter.flush())
        #expect(streamed == "Autonomic load is optimal.")
    }

    @Test("ModelDownloadManager streams, verifies SHA-256, sets iCloud backup exclusion, switches, and deletes")
    @MainActor
    func testModelDownloadManagerLifecycleAndVerification() async throws {
        let suiteName = "org.openring.test.modelmgr.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openring-models-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var payload = Data([0x47, 0x47, 0x55, 0x46]) // "GGUF" magic
        payload.append(Data(repeating: 0x2A, count: 65_532))
        let digest = sha256Hex(of: payload)

        let descriptor = EdgeModelDescriptor(
            id: "test-qwen3-compact",
            tier: .compact,
            displayName: "Test Qwen3",
            modelTag: "Qwen3-Test-Q4_K_M",
            fileName: "Qwen3-Test-Q4_K_M.gguf",
            downloadURL: URL(string: "https://example.invalid/Qwen3-Test-Q4_K_M.gguf")!,
            expectedFileSizeBytes: Int64(payload.count),
            sha256Hex: digest,
            license: "Apache 2.0",
            recommendedMinMemoryGB: 4,
            summary: "Test descriptor"
        )

        let excludedRecorder = ExcludedURLRecorder()
        let mockDownloader = MockModelDownloader(payload: payload, progressChunks: 4)
        let manager = ModelDownloadManager(
            catalog: [descriptor],
            modelsDirectory: tempDir,
            userDefaults: defaults,
            activeModelDefaultsKey: "test.activeModelId",
            downloader: mockDownloader,
            backupExcluder: { url in
                try ModelDownloadManager.applyBackupExclusion(to: url)
                excludedRecorder.record(url)
            },
            logger: DiagnosticLogger(capacity: 50)
        )

        let recorder = CallbackRecorder()
        manager.onActiveModelChanged = { desc, url in
            await recorder.record(descriptor: desc, fileURL: url)
        }

        #expect(manager.state(for: descriptor.id) == .notDownloaded)
        #expect(manager.activeModelId == nil)

        manager.startDownload(for: descriptor)
        await manager.waitForDownload(modelId: descriptor.id)

        // Verify downloaded state, auto-selection, and backup exclusion calls
        let expectedURL = manager.localFileURL(for: descriptor)
        #expect(manager.state(for: descriptor.id) == .downloaded(fileURL: expectedURL, fileSizeBytes: Int64(payload.count)))
        #expect(manager.activeModelId == descriptor.id)
        #expect(manager.totalDownloadedBytes == Int64(payload.count))
        #expect(FileManager.default.fileExists(atPath: expectedURL.path))

        let excludedURLs = excludedRecorder.snapshot()
        #expect(excludedURLs.contains(tempDir.standardizedFileURL))
        #expect(excludedURLs.contains(expectedURL.standardizedFileURL))

        await recorder.waitForCount(1)
        let firstEvent = await recorder.events[0]
        #expect(firstEvent.modelId == descriptor.id)
        #expect(firstEvent.path == expectedURL.path)

        // Explicit fallback to Simulated Mock (nil)
        manager.selectModel(id: nil)
        #expect(manager.activeModelId == nil)
        await recorder.waitForCount(2)
        #expect((await recorder.events[1]).modelId == nil)

        // Re-select and delete -> must clean disk and revert to nil
        manager.selectModel(id: descriptor.id)
        await recorder.waitForCount(3)
        try manager.deleteModel(descriptor)
        #expect(manager.state(for: descriptor.id) == .notDownloaded)
        #expect(manager.activeModelId == nil)
        #expect(!FileManager.default.fileExists(atPath: expectedURL.path))
        await recorder.waitForCount(4)
        #expect((await recorder.events[3]).modelId == nil)
    }

    @Test("ModelDownloadManager rejects tampered SHA-256 payload and removes .part file")
    @MainActor
    func testModelDownloadManagerRejectsTamperedSHA256() async throws {
        let suiteName = "org.openring.test.tamper.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openring-tamper-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let expectedPayload = Data(repeating: 0x11, count: 16_384)
        var tamperedPayload = expectedPayload
        tamperedPayload[1024] = 0xFF // flip 1 byte while keeping identical size

        let descriptor = EdgeModelDescriptor(
            id: "test-tampered",
            tier: .compact,
            displayName: "Tampered Test",
            modelTag: "Tampered-Q4_K_M",
            fileName: "Tampered-Q4_K_M.gguf",
            downloadURL: URL(string: "https://example.invalid/Tampered.gguf")!,
            expectedFileSizeBytes: Int64(expectedPayload.count),
            sha256Hex: sha256Hex(of: expectedPayload),
            license: "Apache 2.0",
            recommendedMinMemoryGB: 4,
            summary: "Tamper test"
        )

        let manager = ModelDownloadManager(
            catalog: [descriptor],
            modelsDirectory: tempDir,
            userDefaults: defaults,
            activeModelDefaultsKey: "test.activeModelId",
            downloader: MockModelDownloader(payload: tamperedPayload),
            logger: DiagnosticLogger(capacity: 50)
        )

        manager.startDownload(for: descriptor)
        await manager.waitForDownload(modelId: descriptor.id)

        if case .failed(let message) = manager.state(for: descriptor.id) {
            #expect(message.contains("SHA-256"))
        } else {
            Issue.record("Expected .failed state on SHA-256 mismatch, got \(manager.state(for: descriptor.id))")
        }

        let targetURL = manager.localFileURL(for: descriptor)
        let partURL = tempDir.appendingPathComponent("\(descriptor.fileName).part")
        #expect(!FileManager.default.fileExists(atPath: targetURL.path))
        #expect(!FileManager.default.fileExists(atPath: partURL.path))
        #expect(manager.activeModelId == nil)
    }

    @Test("LLMInferenceService supports dynamic zero-restart model switching, runtime snapshots, thinking sanitization, and background cancellation")
    func testDynamicModelSwitchingSnapshotsAndBackgroundCancellation() async throws {
        let db = try DatabaseService(inMemory: true)
        let evalDate = "2026-12-20"
        try await db.saveDailyEvaluation(
            DailyEvaluationRecord(
                evaluationDate: evalDate,
                readinessScore: 88,
                sleepScore: 90,
                rhrBaseline: 51.0,
                hrvBaseline: 66.0,
                generatedAt: 1000
            )
        )

        // Part A: Thinking tag sanitization on persistence
        let thinkingService = LLMInferenceService(
            backend: ThinkingEmittingBackend(),
            database: db,
            isForeground: true
        )
        let thinkingStream = try await thinkingService.synthesizeDailyRecovery(for: evalDate)
        for await _ in thinkingStream {}
        let sanitizedEval = try #require(try await db.fetchDailyEvaluation(for: evalDate))
        #expect(sanitizedEval.aiSynthesisMarkdown == "Clean recovery advice.")
        #expect(!(sanitizedEval.aiSynthesisMarkdown?.contains("<think>") ?? true))

        // Part B: Dynamic zero-restart switching + runtimeSnapshots observation
        let mockBackend = MockInferenceBackend(isLoadedInitially: true)
        let logger = DiagnosticLogger(capacity: 50)
        let service = LLMInferenceService(backend: mockBackend, database: db, isForeground: true, logger: logger)

        let initialSnap = await service.activeRuntimeSnapshot()
        #expect(initialSnap.isSimulated == true)
        #expect(initialSnap.activeModelDescriptor == nil)
        #expect(initialSnap.isRuntimeCompiledWithLlamaCpp == LlamaCppBackend.isRuntimeCompiledWithLlamaCpp)

        let tempGGUF = FileManager.default.temporaryDirectory
            .appendingPathComponent("openring-switch-\(UUID().uuidString).gguf")
        defer { try? FileManager.default.removeItem(at: tempGGUF) }
        try Data([0x47, 0x47, 0x55, 0x46, 0x03, 0x00, 0x00, 0x00]).write(to: tempGGUF)

        await service.configureActiveModel(descriptor: EdgeModelCatalog.qwen3Compact, fileURL: tempGGUF)
        let switchedSnap = await service.activeRuntimeSnapshot()
        if LlamaCppBackend.isRuntimeCompiledWithLlamaCpp {
            #expect(switchedSnap.isSimulated == false)
            #expect(switchedSnap.modelTag == EdgeModelCatalog.qwen3Compact.modelTag)
            #expect(switchedSnap.activeModelDescriptor == EdgeModelCatalog.qwen3Compact)
            #expect(switchedSnap.isLoaded == false) // Lazy loaded on first foreground synthesis
        } else {
            #expect(switchedSnap.isSimulated == true)
            #expect(switchedSnap.activeModelDescriptor == nil)
        }

        // Revert to simulated fallback without restart
        await service.configureActiveModel(descriptor: nil, fileURL: nil)
        let fallbackSnap = await service.activeRuntimeSnapshot()
        #expect(fallbackSnap.isSimulated == true)
        #expect(fallbackSnap.modelTag == "simulated-mock-v0.1")
        #expect(fallbackSnap.activeModelDescriptor == nil)
        #expect(fallbackSnap.isLoaded == true)

        // Part C: Mid-stream background transition cancels active stream immediately
        await mockBackend.setTokenDelay(nanoseconds: 25_000_000)
        let stream = try await service.synthesizeDailyRecovery(for: evalDate)
        var receivedTokens = 0
        for await _ in stream {
            receivedTokens += 1
            if receivedTokens == 1 {
                await service.setForeground(false)
            }
        }
        #expect(receivedTokens >= 1)
        #expect(receivedTokens < 10) // Cancelled well before full ~48-token simulated stream
        #expect(await service.isBusy == false)
    }

    // MARK: - v0.5 Performance Profiling & Pre-Night priorEvaluation Alignment Tests

    @Test("ProcessMemorySampler and LLMInferenceService capture live InferencePerformanceMetrics and publish them on runtimeSnapshots")
    func testProcessMemorySamplerAndInferencePerformanceMetricsEmission() async throws {
        let footprint = ProcessMemorySampler.currentPhysicalFootprintBytes()
        #expect(footprint > 0)
        #expect(ProcessMemorySampler.formattedBytes(104_857_600) == "100.0 MB")
        #expect(ProcessMemorySampler.formattedBytes(2_147_483_648) == "2.00 GB")

        let db = try DatabaseService(inMemory: true)
        let evalDate = "2026-12-20"
        try await db.saveDailyEvaluation(
            DailyEvaluationRecord(
                evaluationDate: evalDate,
                readinessScore: 87,
                sleepScore: 89,
                rhrBaseline: 51.0,
                hrvBaseline: 64.0,
                generatedAt: 1_000
            )
        )

        let backend = MockInferenceBackend(isLoadedInitially: true)
        let logger = DiagnosticLogger(capacity: 50)
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)

        #expect(await service.activeRuntimeSnapshot().lastPerformanceMetrics == nil)

        let snapStream = await service.subscribeRuntimeSnapshots()
        let collectorTask = Task<[EdgeAIRuntimeSnapshot], Never> {
            var collected: [EdgeAIRuntimeSnapshot] = []
            for await snap in snapStream {
                collected.append(snap)
                if snap.lastPerformanceMetrics != nil {
                    break
                }
            }
            return collected
        }

        let stream = try await service.synthesizeDailyRecovery(for: evalDate)
        var streamed = ""
        for await token in stream {
            streamed.append(token)
        }
        #expect(!streamed.isEmpty)

        let snapshots = await collectorTask.value
        let perfSnap = try #require(snapshots.last?.lastPerformanceMetrics)
        #expect(perfSnap.modelTag == "simulated-mock-v0.1")
        #expect(perfSnap.isSimulated == true)
        #expect(perfSnap.baselineMemoryBytes > 0)
        #expect(perfSnap.peakMemoryBytes >= perfSnap.baselineMemoryBytes)
        #expect(perfSnap.tokensGenerated > 5)
        #expect(perfSnap.tokensPerSecond > 0)
        #expect(perfSnap.totalDurationSeconds > 0)
        #expect(perfSnap.meetsLatencyTarget == true)
        #expect(perfSnap.summaryText.contains("tok/s"))
        #expect(!perfSnap.peakMemoryFormatted.isEmpty)
        #expect(!perfSnap.baselineMemoryFormatted.isEmpty)

        let aiLogs = await logger.entries(subsystem: .ai)
        #expect(aiLogs.contains { $0.message.contains("[EdgeAI Perf]") })

        // Unloading populates postUnloadMemoryBytes on the active performance metrics snapshot
        await service.unloadModel()
        let postUnloadSnap = await service.activeRuntimeSnapshot()
        #expect((postUnloadSnap.lastPerformanceMetrics?.postUnloadMemoryBytes ?? 0) > 0)
    }

    @Test("PromptBuilder uses uncontaminated pre-night priorEvaluation EMA baselines and LLMInferenceService preserves v5 respiratory fields")
    func testPromptBuilderPriorEvaluationAlignmentAndV5Persistence() async throws {
        let db = try DatabaseService(inMemory: true)
        let backend = CapturingBackend()
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true)

        // Day 1 (pre-night uncontaminated baselines: RHR 50 bpm, HRV 70 ms, Resp 15.0 brpm)
        let day1Eval = DailyEvaluationRecord(
            evaluationDate: "2026-12-19",
            readinessScore: 90,
            sleepScore: 92,
            rhrBaseline: 50.0,
            hrvBaseline: 70.0,
            nocturnalRespiratoryRate: 15.0,
            respiratoryRateBaseline: 15.0,
            generatedAt: 1_000
        )
        try await db.saveDailyEvaluation(day1Eval)

        // Day 2 (strained night: lowestHR 60 bpm, HRV 42 ms, Resp 17.5 brpm; post-night updated EMAs shifted to 53 / 62 / 15.33)
        let day2Episode = SleepEpisodeRecord(
            sessionId: "sleep_2026_12_20",
            startTime: localEpochMs(year: 2026, month: 12, day: 19, hour: 23, minute: 0),
            endTime: localEpochMs(year: 2026, month: 12, day: 20, hour: 6, minute: 30),
            durationSeconds: 27_000,
            efficiencyRatio: 0.89,
            deepSleepSeconds: 4800,
            remSleepSeconds: 4800,
            lightSleepSeconds: 15_000,
            awakeSeconds: 2400,
            lowestHeartRate: 60,
            averageHeartRate: 63.0,
            averageRmssd: 42.0,
            temperatureDeviation: 0.30,
            averageRespiratoryRate: 17.5
        )
        try await db.saveSleepEpisode(day2Episode)

        let day2Eval = DailyEvaluationRecord(
            evaluationDate: "2026-12-20",
            readinessScore: 68,
            sleepScore: 81,
            rhrBaseline: 53.0,
            hrvBaseline: 62.0,
            nocturnalRespiratoryRate: 17.5,
            respiratoryRateBaseline: 15.33,
            generatedAt: 2_000
        )
        try await db.saveDailyEvaluation(day2Eval)

        // Direct PromptBuilder check with priorEvaluation
        let directPrompt = PromptBuilder.buildPrompt(evaluation: day2Eval, episode: day2Episode, priorEvaluation: day1Eval)
        #expect(directPrompt.contains("| Resting Heart Rate (RHR) | 60 bpm | 50 bpm | Elevated (+10 bpm) |"))
        #expect(directPrompt.contains("| HRV (rMSSD) | 42 ms | 70 ms | Suppressed (-40.0%) |"))
        #expect(directPrompt.contains("| Respiratory Rate | 17.5 brpm | 15.0 brpm | Elevated (+2.5 brpm) |"))
        #expect(!directPrompt.contains("| 53 bpm |"))
        #expect(!directPrompt.contains("| 62 ms |"))

        // End-to-end LLMInferenceService automatically fetches priorEvaluation and preserves v5 columns on save
        let stream = try await service.synthesizeDailyRecovery(for: "2026-12-20")
        for await _ in stream {}

        let captured = await backend.capturedPrompts
        #expect(captured.count == 1)
        #expect(captured[0].contains("| Resting Heart Rate (RHR) | 60 bpm | 50 bpm | Elevated (+10 bpm) |"))
        #expect(captured[0].contains("| HRV (rMSSD) | 42 ms | 70 ms | Suppressed (-40.0%) |"))

        let persisted = try #require(try await db.fetchDailyEvaluation(for: "2026-12-20"))
        #expect(persisted.aiSynthesisMarkdown == "Captured synthesis.")
        #expect(persisted.nocturnalRespiratoryRate == 17.5)
        #expect(persisted.respiratoryRateBaseline == 15.33)
        #expect(persisted.aiSynthesisSource == "ring_burst")
        #expect(persisted.aiSynthesisGeneratedAt != nil)
    }

    @Test("LLMInferenceService surfaces memoryWarning interruption message when unloading mid-stream and records raw_sensors source")
    func testMemoryWarningInterruptionNoticeAndRawSensorsSourceMetadata() async throws {
        let db = try DatabaseService(inMemory: true)
        let slowBackend = MockInferenceBackend(isLoadedInitially: true, tokenDelayNanos: 25_000_000)
        let service = LLMInferenceService(backend: slowBackend, database: db, isForeground: true)

        let startMs = localEpochMs(year: 2026, month: 12, day: 22, hour: 23, minute: 0)
        let endMs = localEpochMs(year: 2026, month: 12, day: 23, hour: 6, minute: 30)
        try await db.saveSleepEpisode(SleepEpisodeRecord(
            sessionId: "heuristic_sleep_\(startMs)",
            startTime: startMs,
            endTime: endMs,
            durationSeconds: 27_000,
            efficiencyRatio: 0.88,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 13_200,
            awakeSeconds: 3000,
            lowestHeartRate: 49,
            averageHeartRate: 53.0,
            averageRmssd: 42.0,
            temperatureDeviation: 0.0
        ))
        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: "2026-12-23",
            readinessScore: 93,
            sleepScore: 86,
            rhrBaseline: 52.0,
            hrvBaseline: 38.0,
            generatedAt: endMs
        ))

        // 1. Trigger generation and interrupt mid-stream with memoryWarning
        let stream = try await service.synthesizeDailyRecovery(for: "2026-12-23")
        let unloadTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            await service.unloadModel(reason: .memoryWarning)
        }
        for await _ in stream {}
        await unloadTask.value

        let interruptedSnapshot = await service.activeRuntimeSnapshot()
        let notice = try #require(interruptedSnapshot.lastInterruptionMessage)
        #expect(notice.contains("memory pressure"))

        // Cancelled partial output must NOT be persisted to SQLite
        let afterCancel = try #require(try await db.fetchDailyEvaluation(for: "2026-12-23"))
        #expect(afterCancel.aiSynthesisMarkdown == nil)

        // 2. Reload & complete a clean generation -> clears interruption notice and saves aiSynthesisSource == "raw_sensors"
        try await service.loadModel(at: "simulated://mock")
        let fastStream = try await service.synthesizeDailyRecovery(for: "2026-12-23")
        for await _ in fastStream {}

        let cleanSnapshot = await service.activeRuntimeSnapshot()
        #expect(cleanSnapshot.lastInterruptionMessage == nil)
        let saved = try #require(try await db.fetchDailyEvaluation(for: "2026-12-23"))
        #expect(saved.aiSynthesisSource == "raw_sensors")
        #expect(saved.aiSynthesisGeneratedAt != nil)
    }

    // MARK: - v0.7 Daily Activity Load Prompt Enrichment Tests

    @Test("PromptBuilder formats Yesterday's and Today's activity load rows with US/metric units and omits trivial morning totals")
    func testPromptBuilderActivityLoadRowsAndUnits() {
        let eval = DailyEvaluationRecord(
            evaluationDate: "2026-12-24",
            readinessScore: 86,
            sleepScore: 88,
            rhrBaseline: 51.0,
            hrvBaseline: 64.0,
            generatedAt: 1_000
        )
        let priorActivity = DailyActivitySummary(
            dateString: "2026-12-23",
            totalSteps: 7_230,
            stepGoal: 8_000,
            estimatedDistanceMeters: 7_230.0 * 0.762, // 5509.26 m = 3.42 mi / 5.51 km
            activeCalories: 434.2,
            lowActivityMinutes: 244,
            mediumActivityMinutes: 45,
            highActivityMinutes: 1,
            totalActiveMinutes: 290,
            peakMet: 7.9,
            intervalCount: 600,
            hourlySteps: Array(repeating: 0, count: 24),
            usesActivityMetPackets: true
        )
        let trivialMorningToday = DailyActivitySummary(
            dateString: "2026-12-24",
            totalSteps: 120,
            stepGoal: 8_000,
            estimatedDistanceMeters: 91.44,
            activeCalories: 8.5,
            lowActivityMinutes: 3,
            mediumActivityMinutes: 0,
            highActivityMinutes: 0,
            totalActiveMinutes: 3,
            peakMet: 2.0,
            intervalCount: 10,
            hourlySteps: Array(repeating: 0, count: 24),
            usesActivityMetPackets: true
        )
        let activeToday = DailyActivitySummary(
            dateString: "2026-12-24",
            totalSteps: 2_500,
            stepGoal: 8_000,
            estimatedDistanceMeters: 2_500.0 * 0.762, // 1905 m = 1.18 mi / 1.91 km
            activeCalories: 145.0,
            lowActivityMinutes: 40,
            mediumActivityMinutes: 18,
            highActivityMinutes: 2,
            totalActiveMinutes: 60,
            peakMet: 6.2,
            intervalCount: 120,
            hourlySteps: Array(repeating: 0, count: 24),
            usesActivityMetPackets: true
        )

        // 1. Default US miles + trivial morning today omitted
        let usPrompt = PromptBuilder.buildPrompt(
            evaluation: eval,
            episode: nil,
            priorDayActivity: priorActivity,
            todayActivity: trivialMorningToday,
            useMetricDistance: false
        )
        #expect(PromptBuilder.validatePromptStructure(usPrompt))
        #expect(usPrompt.contains("| Yesterday's Steps & Distance | 7,230 steps (3.42 mi) | 8,000 goal | Moderate-High Load |"))
        #expect(usPrompt.contains("| Yesterday's Active Burn | 434 kcal (290m: 45m Med / 1m High) | Contextual Load | Ring Activity |"))
        #expect(!usPrompt.contains("Today's Activity So Far"))

        // 2. Metric kilometers + active today (>= 500 steps) included
        let metricPrompt = PromptBuilder.buildPrompt(
            evaluation: eval,
            episode: nil,
            priorDayActivity: priorActivity,
            todayActivity: activeToday,
            useMetricDistance: true
        )
        #expect(PromptBuilder.validatePromptStructure(metricPrompt))
        #expect(metricPrompt.contains("| Yesterday's Steps & Distance | 7,230 steps (5.51 km) | 8,000 goal | Moderate-High Load |"))
        #expect(metricPrompt.contains("| Today's Activity So Far | 2,500 steps (1.91 km), 145 kcal | 8,000 goal | In Progress |"))
    }

    @Test("LLMInferenceService injects persisted prior-day activity load into the generated prompt")
    func testLLMInferenceServiceInjectsPriorDayActivityIntoPrompt() async throws {
        let db = try DatabaseService(inMemory: true)
        let backend = CapturingBackend()
        let logger = DiagnosticLogger(capacity: 50)
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)

        // Persist prior-day (2026-12-23) activity_0x50 intervals
        let priorNoonMs = localEpochMs(year: 2026, month: 12, day: 23, hour: 12, minute: 0)
        var priorIntervals: [ActivityIntervalRecord] = []
        for idx in 0..<20 {
            priorIntervals.append(ActivityIntervalRecord(
                timestampMs: priorNoonMs + Int64(idx) * 60_000,
                metValue: idx < 5 ? 6.5 : 3.8,
                estimatedSteps: 120,
                activeSeconds: 60,
                activeCalories: idx < 5 ? 6.74 : 3.43,
                source: "activity_0x50"
            ))
        }
        try await db.saveActivityIntervals(priorIntervals)

        // Persist target-day (2026-12-24) evaluation
        try await db.saveDailyEvaluation(DailyEvaluationRecord(
            evaluationDate: "2026-12-24",
            readinessScore: 84,
            sleepScore: 86,
            rhrBaseline: 52.0,
            hrvBaseline: 60.0,
            generatedAt: localEpochMs(year: 2026, month: 12, day: 24, hour: 7, minute: 0)
        ))

        let stream = try await service.synthesizeDailyRecovery(for: "2026-12-24")
        for await _ in stream {}

        let captured = await backend.capturedPrompts
        #expect(captured.count == 1)
        #expect(captured[0].contains("Yesterday's Steps & Distance"))
        #expect(captured[0].contains("2,400 steps"))
        #expect(captured[0].contains("Yesterday's Active Burn"))
        #expect(captured[0].contains("15m Med / 5m High"))
        #expect(captured[0].contains("Ring Activity"))
        #expect(PromptBuilder.validatePromptStructure(captured[0]))

        let aiLogs = await logger.entries(subsystem: .ai)
        #expect(aiLogs.contains { $0.message.contains("hasPriorActivity=true") })
    }
}
