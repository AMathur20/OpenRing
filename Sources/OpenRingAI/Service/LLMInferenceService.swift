import Foundation
import OpenRingCore
import OpenRingStorage

/// Swift 6 isolated actor coordinating edge LLM inference, lifecycle memory management,
/// and automated database persistence of AI recovery coaching summaries.
///
/// Enforces critical safety constraints:
/// 1. Foreground-only execution gate (blocking execution during background sync to prevent iOS Jetsam SIGKILL eviction).
/// 2. Non-clinical functional recovery framing (<140 words, 3 paragraphs) strictly adhering to FDA SaMD boundaries.
/// 3. Automatic SQLite WAL persistence of generated markdown advice to `daily_evaluations`.
public actor LLMInferenceService {
    
    // MARK: - Dependencies & State
    
    public let database: DatabaseService?
    public let backend: any InferenceBackend
    public let logger: DiagnosticLogger
    public private(set) var isForeground: Bool
    public private(set) var isBusy: Bool = false
    public private(set) var modelPath: String?
    private var activeGenerationID: UUID?
    
    // MARK: - Initialization
    
    public init(
        backend: any InferenceBackend,
        database: DatabaseService? = nil,
        isForeground: Bool = true,
        logger: DiagnosticLogger = .shared
    ) {
        self.backend = backend
        self.database = database
        self.isForeground = isForeground
        self.logger = logger
    }
    
    // MARK: - Backend Metadata
    
    /// Returns honest, read-only metadata describing the active inference backend for UI presentation.
    public func backendStatus() async -> (modelTag: String, displayName: String, isSimulated: Bool, isLoaded: Bool) {
        let loaded = await backend.isLoaded
        return (
            modelTag: backend.modelTag,
            displayName: backend.backendDisplayName,
            isSimulated: backend.isSimulated,
            isLoaded: loaded
        )
    }
    
    // MARK: - Lifecycle & Memory Management
    
    /// Loads the model backend into memory, guarded by the foreground-only Jetsam safety gate.
    public func loadModel(at path: String) async throws {
        guard isForeground else {
            await logger.log(.ai, level: .warning, "Blocked loadModel(at: \(path)) while in background (Jetsam protection)")
            throw InferenceError.backgroundExecutionBlocked
        }
        
        await logger.log(.ai, level: .info, "Loading backend '\(backend.modelTag)' (simulated=\(backend.isSimulated)) from '\(path)'")
        do {
            try await backend.loadModel(at: path)
            self.modelPath = path
            await logger.log(.ai, level: .info, "Loaded backend '\(backend.modelTag)' successfully")
        } catch {
            await logger.log(.ai, level: .error, "Failed to load backend '\(backend.modelTag)' from '\(path)': \(error.localizedDescription)")
            throw error
        }
    }
    
    /// Unloads the model from RAM/VRAM to release memory under system pressure (e.g. `didReceiveMemoryWarning`).
    public func unloadModel() async {
        let previousPath = self.modelPath
        await backend.unloadModel()
        self.modelPath = nil
        await logger.log(.ai, level: .info, "Unloaded backend '\(backend.modelTag)' (previousPath=\(previousPath ?? "none"))")
    }
    
    /// Updates the application lifecycle state.
    /// When `isForeground` is false, all model loading and inference requests are immediately rejected to prevent background Jetsam termination.
    public func setForeground(_ foreground: Bool) {
        let previous = self.isForeground
        self.isForeground = foreground
        if previous != foreground {
            logger.logAsync(.ai, level: .info, "Foreground state transitioned: \(previous) -> \(foreground)")
        }
    }
    
    // MARK: - Recovery Synthesis Pipeline
    
    /// Generates a streaming physiological recovery coaching synthesis for a specific date ('YYYY-MM-DD').
    /// Persists the updated `DailyEvaluationRecord` to SQLite and clears `isBusy` BEFORE the returned stream finishes.
    public func synthesizeDailyRecovery(
        for date: String,
        maxTokens: Int = 256
    ) async throws -> AsyncStream<String> {
        // 1. Jetsam Protection Gate
        guard isForeground else {
            await logger.log(.ai, level: .warning, "Blocked synthesizeDailyRecovery(for: \(date)) while in background")
            throw InferenceError.backgroundExecutionBlocked
        }
        
        // 2. Concurrency Gate (claim busy slot before any await suspension points)
        guard !isBusy else {
            await logger.log(.ai, level: .warning, "Rejected synthesizeDailyRecovery(for: \(date)): service busy")
            throw InferenceError.serviceBusy
        }
        
        let generationID = beginGeneration()
        let backendTag = backend.modelTag
        let serviceLogger = self.logger
        
        let database: DatabaseService
        let evaluation: DailyEvaluationRecord
        let episode: SleepEpisodeRecord?
        let rawStream: AsyncStream<String>
        
        do {
            // 3. Retrieve Date-Matched Records from Storage
            guard let db = self.database else {
                throw InferenceError.evaluationRecordNotFound("DatabaseService dependency not provided")
            }
            database = db
            
            guard let fetchedEval = try await database.fetchDailyEvaluation(for: date) else {
                throw InferenceError.evaluationRecordNotFound(date)
            }
            evaluation = fetchedEval
            episode = try await database.fetchSleepEpisode(forDate: date)
            
            await serviceLogger.log(
                .ai,
                level: .info,
                "Starting synthesis for \(date) (backend=\(backendTag), simulated=\(backend.isSimulated), hasSleepEpisode=\(episode != nil))"
            )
            
            // 4. Construct Formatted Llama-3.2 Prompt & Start Generation
            let prompt = PromptBuilder.buildPrompt(evaluation: evaluation, episode: episode)
            rawStream = try await backend.generate(prompt: prompt, maxTokens: maxTokens)
        } catch {
            finishGeneration(generationID)
            await serviceLogger.log(.ai, level: .error, "Synthesis failed for \(date): \(error.localizedDescription)")
            throw error
        }
        
        return AsyncStream { continuation in
            let streamTask = Task { [weak self] in
                var accumulatedText = ""
                
                for await token in rawStream {
                    if Task.isCancelled {
                        break
                    }
                    accumulatedText.append(token)
                    continuation.yield(token)
                }
                
                if !Task.isCancelled {
                    // 5. Persist updated evaluation (fresh timestamp) BEFORE finishing stream
                    let completedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
                    let updatedEvaluation = DailyEvaluationRecord(
                        evaluationDate: evaluation.evaluationDate,
                        readinessScore: evaluation.readinessScore,
                        sleepScore: evaluation.sleepScore,
                        rhrBaseline: evaluation.rhrBaseline,
                        hrvBaseline: evaluation.hrvBaseline,
                        temperatureBaseline: evaluation.temperatureBaseline,
                        rhrBaseline60d: evaluation.rhrBaseline60d,
                        hrvBaseline60d: evaluation.hrvBaseline60d,
                        sleepDurationBaseline14d: evaluation.sleepDurationBaseline14d,
                        sleepDurationBaseline60d: evaluation.sleepDurationBaseline60d,
                        recoveryIndexHours: evaluation.recoveryIndexHours,
                        sleepContributors: evaluation.sleepContributors,
                        readinessContributors: evaluation.readinessContributors,
                        aiSynthesisMarkdown: accumulatedText,
                        aiModelTag: backendTag,
                        generatedAt: completedAtMs
                    )
                    
                    do {
                        try await database.saveDailyEvaluation(updatedEvaluation)
                        await serviceLogger.log(
                            .ai,
                            level: .info,
                            "Completed and persisted synthesis for \(date) (\(accumulatedText.count) chars, backend=\(backendTag))"
                        )
                    } catch {
                        await serviceLogger.log(
                            .ai,
                            level: .error,
                            "Failed to persist AI synthesis for \(date) to SQLite: \(error.localizedDescription)"
                        )
                    }
                } else {
                    await serviceLogger.log(.ai, level: .warning, "Synthesis stream cancelled for \(date)")
                }
                
                // Clear busy state BEFORE finishing the stream to eliminate consumer race conditions
                await self?.finishGeneration(generationID)
                continuation.finish()
            }
            
            continuation.onTermination = { [weak self] termination in
                if case .cancelled = termination {
                    streamTask.cancel()
                    Task {
                        await self?.finishGeneration(generationID)
                    }
                }
            }
        }
    }
    
    /// Directly streams generated tokens for an arbitrary prompt, respecting the Jetsam foreground gate.
    public func streamCustomPrompt(
        _ prompt: String,
        maxTokens: Int = 256
    ) async throws -> AsyncStream<String> {
        guard isForeground else {
            await logger.log(.ai, level: .warning, "Blocked streamCustomPrompt while in background")
            throw InferenceError.backgroundExecutionBlocked
        }
        guard !isBusy else {
            await logger.log(.ai, level: .warning, "Rejected streamCustomPrompt: service busy")
            throw InferenceError.serviceBusy
        }
        
        let generationID = beginGeneration()
        let backendTag = backend.modelTag
        let serviceLogger = self.logger
        let stream: AsyncStream<String>
        
        do {
            await serviceLogger.log(.ai, level: .info, "Starting custom prompt stream (backend=\(backendTag), simulated=\(backend.isSimulated))")
            stream = try await backend.generate(prompt: prompt, maxTokens: maxTokens)
        } catch {
            finishGeneration(generationID)
            await serviceLogger.log(.ai, level: .error, "Custom prompt generation failed: \(error.localizedDescription)")
            throw error
        }
        
        return AsyncStream { continuation in
            let streamTask = Task { [weak self] in
                var charCount = 0
                for await token in stream {
                    if Task.isCancelled {
                        break
                    }
                    charCount += token.count
                    continuation.yield(token)
                }
                
                if Task.isCancelled {
                    await serviceLogger.log(.ai, level: .warning, "Custom prompt stream cancelled")
                } else {
                    await serviceLogger.log(.ai, level: .info, "Completed custom prompt stream (\(charCount) chars, backend=\(backendTag))")
                }
                
                await self?.finishGeneration(generationID)
                continuation.finish()
            }
            
            continuation.onTermination = { [weak self] termination in
                if case .cancelled = termination {
                    streamTask.cancel()
                    Task {
                        await self?.finishGeneration(generationID)
                    }
                }
            }
        }
    }
    
    // MARK: - Busy State Helpers
    
    private func beginGeneration() -> UUID {
        let id = UUID()
        self.activeGenerationID = id
        self.isBusy = true
        return id
    }
    
    private func finishGeneration(_ id: UUID) {
        if self.activeGenerationID == id {
            self.activeGenerationID = nil
            self.isBusy = false
        }
    }
}
