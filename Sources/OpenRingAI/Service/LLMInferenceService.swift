import Foundation
import OpenRingCore
import OpenRingStorage

/// Reason an active on-device AI generation stream was interrupted and unloaded.
public enum InferenceInterruptionReason: String, Sendable, Equatable {
    case memoryWarning
    case backgroundTransition
}

/// Immutable snapshot of the active on-device AI backend and model runtime state for SwiftUI presentation.
public struct EdgeAIRuntimeSnapshot: Sendable, Equatable {
    public let isSimulated: Bool
    public let modelTag: String
    public let backendDisplayName: String
    public let isLoaded: Bool
    public let activeModelDescriptor: EdgeModelDescriptor?
    public let isRuntimeCompiledWithLlamaCpp: Bool
    public let lastPerformanceMetrics: InferencePerformanceMetrics?
    public let lastInterruptionMessage: String?

    public init(
        isSimulated: Bool,
        modelTag: String,
        backendDisplayName: String,
        isLoaded: Bool,
        activeModelDescriptor: EdgeModelDescriptor?,
        isRuntimeCompiledWithLlamaCpp: Bool,
        lastPerformanceMetrics: InferencePerformanceMetrics? = nil,
        lastInterruptionMessage: String? = nil
    ) {
        self.isSimulated = isSimulated
        self.modelTag = modelTag
        self.backendDisplayName = backendDisplayName
        self.isLoaded = isLoaded
        self.activeModelDescriptor = activeModelDescriptor
        self.isRuntimeCompiledWithLlamaCpp = isRuntimeCompiledWithLlamaCpp
        self.lastPerformanceMetrics = lastPerformanceMetrics
        self.lastInterruptionMessage = lastInterruptionMessage
    }
}

/// Swift 6 isolated actor coordinating edge LLM inference, lifecycle memory management,
/// dynamic backend switching, and automated database persistence of AI recovery coaching summaries.
///
/// Enforces critical safety constraints:
/// 1. Foreground-only execution gate (blocking execution and unloading real Metal weights during background transitions to prevent iOS Jetsam SIGKILL eviction).
/// 2. Non-clinical functional recovery framing (<140 words, 3 paragraphs) strictly adhering to FDA SaMD boundaries.
/// 3. Automatic SQLite WAL persistence of generated markdown advice to `daily_evaluations` preserving all schema v4 columns.
public actor LLMInferenceService {

    // MARK: - Dependencies & State

    public let database: DatabaseService?
    public private(set) var backend: any InferenceBackend
    private let fallbackBackend: any InferenceBackend
    public let logger: DiagnosticLogger
    public private(set) var isForeground: Bool
    public private(set) var isBusy: Bool = false
    /// `true` while a live `0x22` workout session is active; blocks morning Metal model preload for Jetsam safety.
    public private(set) var isWorkoutActive: Bool = false
    public private(set) var modelPath: String?
    public private(set) var activeModelDescriptor: EdgeModelDescriptor?
    public private(set) var lastPerformanceMetrics: InferencePerformanceMetrics?
    public private(set) var lastInterruptionMessage: String?

    private var configuredModelFileURL: URL?
    private var activeGenerationID: UUID?
    private var activeStreamTask: Task<Void, Never>?
    private var preloadTask: Task<Void, Error>?
    private var preloadTaskID: UUID?
    private var preloadSuppressedByMemoryWarning: Bool = false

    /// Continuous stream emitting `EdgeAIRuntimeSnapshot` whenever the active backend,
    /// selected model descriptor, or loaded state changes.
    public nonisolated let runtimeSnapshots: AsyncStream<EdgeAIRuntimeSnapshot>
    private let primarySnapshotContinuation: AsyncStream<EdgeAIRuntimeSnapshot>.Continuation
    private var snapshotSubscribers: [UUID: AsyncStream<EdgeAIRuntimeSnapshot>.Continuation] = [:]

    // MARK: - Initialization

    public init(
        backend: any InferenceBackend,
        database: DatabaseService? = nil,
        isForeground: Bool = true,
        logger: DiagnosticLogger = .shared,
        fallbackBackend: (any InferenceBackend)? = nil,
        configuredModelFileURL: URL? = nil
    ) {
        self.backend = backend
        self.fallbackBackend = fallbackBackend ?? (backend.isSimulated ? backend : MockInferenceBackend(isLoadedInitially: true))
        self.database = database
        self.isForeground = isForeground
        self.logger = logger
        self.configuredModelFileURL = configuredModelFileURL

        let (stream, continuation) = AsyncStream.makeStream(of: EdgeAIRuntimeSnapshot.self)
        self.runtimeSnapshots = stream
        self.primarySnapshotContinuation = continuation
    }

    deinit {
        primarySnapshotContinuation.finish()
        for continuation in snapshotSubscribers.values {
            continuation.finish()
        }
    }

    // MARK: - Backend Metadata & Runtime Observation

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

    /// Returns a structured snapshot of the active Edge AI runtime state.
    public func activeRuntimeSnapshot() async -> EdgeAIRuntimeSnapshot {
        let loaded = await backend.isLoaded
        return EdgeAIRuntimeSnapshot(
            isSimulated: backend.isSimulated,
            modelTag: backend.modelTag,
            backendDisplayName: backend.backendDisplayName,
            isLoaded: loaded,
            activeModelDescriptor: activeModelDescriptor,
            isRuntimeCompiledWithLlamaCpp: LlamaCppBackend.isRuntimeCompiledWithLlamaCpp,
            lastPerformanceMetrics: lastPerformanceMetrics,
            lastInterruptionMessage: lastInterruptionMessage
        )
    }

    /// Clears any previously surfaced runtime interruption notice.
    public func clearLastInterruptionMessage() async {
        guard lastInterruptionMessage != nil else { return }
        lastInterruptionMessage = nil
        await emitRuntimeSnapshot()
    }

    /// Creates an independent `AsyncStream` that immediately yields the current `EdgeAIRuntimeSnapshot`
    /// followed by all subsequent runtime transitions.
    public func subscribeRuntimeSnapshots() async -> AsyncStream<EdgeAIRuntimeSnapshot> {
        let initial = await activeRuntimeSnapshot()
        let id = UUID()
        return AsyncStream { continuation in
            continuation.yield(initial)
            self.snapshotSubscribers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeSnapshotSubscriber(id)
                }
            }
        }
    }

    private func removeSnapshotSubscriber(_ id: UUID) {
        snapshotSubscribers.removeValue(forKey: id)
    }

    private func emitRuntimeSnapshot() async {
        let snapshot = await activeRuntimeSnapshot()
        primarySnapshotContinuation.yield(snapshot)
        for continuation in snapshotSubscribers.values {
            continuation.yield(snapshot)
        }
    }

    // MARK: - Dynamic Model Switching (Zero-Restart)

    /// Dynamically switches between a real on-device `LlamaCppBackend` (for a downloaded GGUF file)
    /// and the simulated `MockInferenceBackend` fallback without restarting the app.
    ///
    /// Passing `nil` for `descriptor` or `fileURL` reverts cleanly to the simulated fallback backend.
    /// Real GGUF weights are lazy-loaded on the next foreground synthesis request to keep idle RAM minimal.
    public func configureActiveModel(descriptor: EdgeModelDescriptor?, fileURL: URL?) async {
        lastInterruptionMessage = nil
        preloadSuppressedByMemoryWarning = false
        if let pendingPreload = preloadTask {
            pendingPreload.cancel()
            preloadTask = nil
            preloadTaskID = nil
        }
        // Cancel any in-flight generation before swapping backends
        if let streamTask = activeStreamTask {
            streamTask.cancel()
            activeStreamTask = nil
        }
        if let activeID = activeGenerationID {
            finishGeneration(activeID)
        }

        // Release previous real Metal buffers immediately
        if !backend.isSimulated {
            await backend.unloadModel()
        }

        if let descriptor,
           let fileURL,
           LlamaCppBackend.isRuntimeCompiledWithLlamaCpp,
           FileManager.default.fileExists(atPath: fileURL.path) {
            let realBackend = LlamaCppBackend(
                modelTag: descriptor.modelTag,
                backendDisplayName: "On-Device AI (\(descriptor.displayName) · Metal)"
            )
            self.backend = realBackend
            self.activeModelDescriptor = descriptor
            self.configuredModelFileURL = fileURL
            self.modelPath = nil
            await logger.log(
                .ai,
                level: .info,
                "Configured active on-device model '\(descriptor.id)' (\(descriptor.modelTag)) at '\(fileURL.lastPathComponent)' (lazy load)"
            )
        } else {
            self.backend = fallbackBackend
            self.activeModelDescriptor = nil
            self.configuredModelFileURL = nil
            self.modelPath = nil
            if fallbackBackend.isSimulated, !(await fallbackBackend.isLoaded) {
                try? await fallbackBackend.loadModel(at: "simulated://mock")
            }
            await logger.log(
                .ai,
                level: .info,
                "Configured fallback inference backend '\(fallbackBackend.modelTag)' (simulated=\(fallbackBackend.isSimulated))"
            )
        }

        await emitRuntimeSnapshot()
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
            await emitRuntimeSnapshot()
        } catch {
            await logger.log(.ai, level: .error, "Failed to load backend '\(backend.modelTag)' from '\(path)': \(error.localizedDescription)")
            throw error
        }
    }

    /// Updates whether a live workout HR session is currently active.
    /// While active, morning launch model preload is suppressed and any in-flight preload is cancelled
    /// to preserve iOS Jetsam memory headroom during lock-screen/background workouts.
    public func setWorkoutActive(_ active: Bool) {
        let previous = self.isWorkoutActive
        self.isWorkoutActive = active
        if previous != active {
            logger.logAsync(.ai, level: .info, "Workout active state transitioned: \(previous) -> \(active)")
        }
        if active, let pendingPreload = preloadTask {
            pendingPreload.cancel()
            preloadTask = nil
            preloadTaskID = nil
            logger.logAsync(.ai, level: .info, "Cancelled in-flight launch model preload while live workout is active")
        }
    }

    /// Preloads the configured on-device GGUF model onto Metal GPU in parallel with morning BLE sync
    /// ONLY when today's overnight sleep/readiness data has not yet been persisted.
    ///
    /// Guards:
    /// - Foreground-only (`DEC-007` Jetsam safety).
    /// - Skips while a live workout is active (`isWorkoutActive == true`).
    /// - Skips once today already has a `DailyEvaluationRecord` or `SleepEpisodeRecord`, so routine
    ///   daytime app opens never incur multi-gigabyte model loads.
    /// - Skips after an iOS memory warning until the user switches models.
    /// - Coalesces concurrent callers and unloads cleanly if backgrounded or swapped mid-load.
    @discardableResult
    public func preloadModelIfAwaitingOvernightData(forDate date: String? = nil) async -> Bool {
        guard isForeground else { return false }
        guard !isWorkoutActive else { return false }
        guard !preloadSuppressedByMemoryWarning else { return false }
        guard !isBusy else { return false }
        guard !backend.isSimulated, let targetURL = configuredModelFileURL else { return false }
        guard let db = database else { return false }

        if await backend.isLoaded {
            return false
        }

        if let existingPreload = preloadTask {
            _ = try? await existingPreload.value
            return await backend.isLoaded
        }

        let targetDate = date ?? Self.todayDateString()
        let existingEval = try? await db.fetchDailyEvaluation(for: targetDate)
        let existingEpisode = try? await db.fetchSleepEpisode(forDate: targetDate)
        guard existingEval == nil && existingEpisode == nil else {
            await logger.log(
                .ai,
                level: .info,
                "Skipping launch preload for '\(backend.modelTag)': overnight data already present for \(targetDate)"
            )
            return false
        }

        // Re-check actor state after database suspension points
        guard isForeground, !isWorkoutActive, !preloadSuppressedByMemoryWarning, !isBusy else { return false }
        guard !backend.isSimulated, self.configuredModelFileURL == targetURL else { return false }
        if await backend.isLoaded { return false }
        if let existingPreload = preloadTask {
            _ = try? await existingPreload.value
            return await backend.isLoaded
        }

        let targetBackend = self.backend
        let targetTag = targetBackend.modelTag
        let preloadLogger = self.logger
        let systemPromptPrefix = PromptBuilder.systemPromptPrefix(format: .qwen3NoThink)
        let taskID = UUID()
        let startTime = Date()

        await preloadLogger.log(
            .ai,
            level: .info,
            "Preloading on-device model '\(targetTag)' + system-prompt KV cache while awaiting \(targetDate) overnight sync"
        )

        let task = Task<Void, Error> {
            try await targetBackend.loadModel(at: targetURL.path)
            try Task.checkCancellation()
            await targetBackend.prewarmPromptPrefix(systemPromptPrefix)
        }
        self.preloadTask = task
        self.preloadTaskID = taskID

        do {
            try await task.value
            if self.preloadTaskID == taskID {
                self.preloadTask = nil
                self.preloadTaskID = nil
            }

            guard isForeground, !isWorkoutActive, !Task.isCancelled, self.configuredModelFileURL == targetURL else {
                await targetBackend.unloadModel()
                if self.configuredModelFileURL == targetURL {
                    self.modelPath = nil
                    await emitRuntimeSnapshot()
                }
                await preloadLogger.log(
                    .ai,
                    level: .info,
                    "Discarded preloaded weights for '\(targetTag)' after lifecycle/model transition"
                )
                return false
            }

            self.modelPath = targetURL.path
            let elapsed = Date().timeIntervalSince(startTime)
            await preloadLogger.log(
                .ai,
                level: .info,
                String(
                    format: "Preloaded on-device model '%@' in %.2fs (ready for %@ recovery synthesis)",
                    targetTag,
                    elapsed,
                    targetDate
                )
            )
            await emitRuntimeSnapshot()
            return true
        } catch {
            if self.preloadTaskID == taskID {
                self.preloadTask = nil
                self.preloadTaskID = nil
            }
            if !(error is CancellationError) {
                await preloadLogger.log(
                    .ai,
                    level: .warning,
                    "Launch preload failed for '\(targetTag)': \(error.localizedDescription)"
                )
            }
            return false
        }
    }

    /// Unloads the model from RAM/VRAM to release memory under system pressure (e.g. `didReceiveMemoryWarning`).
    public func unloadModel(reason: InferenceInterruptionReason? = nil) async {
        let previousPath = self.modelPath
        let wasGenerating = (activeStreamTask != nil || isBusy)
        if reason == .memoryWarning {
            self.preloadSuppressedByMemoryWarning = true
        }
        if let pendingPreload = preloadTask {
            pendingPreload.cancel()
            preloadTask = nil
            preloadTaskID = nil
        }
        if reason == .memoryWarning && wasGenerating {
            self.lastInterruptionMessage = "iOS memory pressure interrupted on-device AI generation and unloaded the model. Tap Regenerate Coaching to retry, or switch to Qwen3-1.7B (Compact) in Settings."
        }
        if let streamTask = activeStreamTask {
            streamTask.cancel()
            activeStreamTask = nil
        }
        await backend.unloadModel()
        self.modelPath = nil
        if let metrics = lastPerformanceMetrics, metrics.postUnloadMemoryBytes == nil {
            let postUnloadBytes = ProcessMemorySampler.currentPhysicalFootprintBytes()
            self.lastPerformanceMetrics = metrics.withPostUnloadMemoryBytes(postUnloadBytes)
        }
        await logger.log(
            .ai,
            level: reason == .memoryWarning ? .warning : .info,
            "Unloaded backend '\(backend.modelTag)' (previousPath=\(previousPath ?? "none"), reason=\(reason?.rawValue ?? "manual"), wasGenerating=\(wasGenerating))"
        )
        await emitRuntimeSnapshot()
    }

    /// Updates the application lifecycle state.
    /// When `isForeground` becomes `false`, any active stream is cancelled immediately and real Metal weights
    /// are unloaded to prevent iOS background Jetsam termination.
    public func setForeground(_ foreground: Bool) {
        let previous = self.isForeground
        self.isForeground = foreground
        if previous != foreground {
            logger.logAsync(.ai, level: .info, "Foreground state transitioned: \(previous) -> \(foreground)")
        }

        if !foreground {
            if let pendingPreload = preloadTask {
                pendingPreload.cancel()
                preloadTask = nil
                preloadTaskID = nil
                logger.logAsync(.ai, level: .info, "Cancelled in-flight launch model preload due to background transition")
            }
            if let streamTask = activeStreamTask {
                streamTask.cancel()
                activeStreamTask = nil
                logger.logAsync(.ai, level: .warning, "Cancelled active inference stream due to background transition")
            }
            if !backend.isSimulated {
                Task {
                    await self.unloadRealBackendForBackground()
                }
            }
        }
    }

    private func unloadRealBackendForBackground() async {
        guard !isForeground, !backend.isSimulated else { return }
        guard await backend.isLoaded else { return }
        await backend.unloadModel()
        self.modelPath = nil
        if let metrics = lastPerformanceMetrics, metrics.postUnloadMemoryBytes == nil {
            let postUnloadBytes = ProcessMemorySampler.currentPhysicalFootprintBytes()
            self.lastPerformanceMetrics = metrics.withPostUnloadMemoryBytes(postUnloadBytes)
        }
        await logger.log(.ai, level: .info, "Unloaded real on-device model weights on background transition (Jetsam protection)")
        await emitRuntimeSnapshot()
    }

    private func recordPerformanceMetrics(_ metrics: InferencePerformanceMetrics) async {
        self.lastPerformanceMetrics = metrics
        await emitRuntimeSnapshot()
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
        self.lastInterruptionMessage = nil
        let activeBackend = self.backend
        let backendTag = activeBackend.modelTag
        let backendIsSimulated = activeBackend.isSimulated
        let serviceLogger = self.logger
        let baselineMemoryBytes = ProcessMemorySampler.currentPhysicalFootprintBytes()
        let synthesisStartTime = Date()

        let database: DatabaseService
        let evaluation: DailyEvaluationRecord
        let priorEvaluation: DailyEvaluationRecord?
        let episode: SleepEpisodeRecord?
        let priorDayActivity: DailyActivitySummary?
        let todayActivity: DailyActivitySummary?
        let priorDayWorkouts: [WorkoutSessionRecord]
        let todayWorkouts: [WorkoutSessionRecord]
        let priorDayStress: DaytimeStressSummary?
        let modelLoadSeconds: Double
        let wasPreloaded: Bool
        let prefillStartTime: Date
        let rawStream: AsyncStream<String>

        do {
            // 3. Retrieve Date-Matched Records, Pre-Night Baseline, & Contextual Daily Activity from Storage
            guard let db = self.database else {
                throw InferenceError.evaluationRecordNotFound("DatabaseService dependency not provided")
            }
            database = db

            guard let fetchedEval = try await database.fetchDailyEvaluation(for: date) else {
                throw InferenceError.evaluationRecordNotFound(date)
            }
            evaluation = fetchedEval
            priorEvaluation = try await database.fetchPreviousDailyEvaluation(before: date)
            episode = try await database.fetchSleepEpisode(forDate: date)

            let savedGoal = UserDefaults.standard.integer(forKey: "org.openring.preferences.dailyStepGoal")
            let stepGoal = savedGoal > 0 ? savedGoal : 8_000
            let useMetricDistance = (UserDefaults.standard.string(forKey: "org.openring.preferences.distanceUnit") == "km")

            if let prevDate = Self.previousCalendarDate(before: date),
               let fetchedPrior = try? await database.fetchDailyActivitySummary(forDate: prevDate, stepGoal: stepGoal),
               fetchedPrior.intervalCount > 0 {
                priorDayActivity = fetchedPrior
            } else {
                priorDayActivity = nil
            }

            if let fetchedToday = try? await database.fetchDailyActivitySummary(forDate: date, stepGoal: stepGoal),
               fetchedToday.intervalCount > 0 {
                todayActivity = fetchedToday
            } else {
                todayActivity = nil
            }

            if let prevDate = Self.previousCalendarDate(before: date),
               let fetchedPriorWorkouts = try? await database.fetchWorkoutSessions(forDate: prevDate) {
                priorDayWorkouts = fetchedPriorWorkouts
            } else {
                priorDayWorkouts = []
            }

            if let fetchedTodayWorkouts = try? await database.fetchWorkoutSessions(forDate: date) {
                todayWorkouts = fetchedTodayWorkouts
            } else {
                todayWorkouts = []
            }

            if let prevDate = Self.previousCalendarDate(before: date),
               let fetchedStress = try? await database.fetchDaytimeStressSummary(forDate: prevDate),
               fetchedStress.validBucketCount >= 8 {
                priorDayStress = fetchedStress
            } else {
                priorDayStress = nil
            }

            // 4. Coalesce with any in-flight morning preload (weights + system-prompt KV pre-warm),
            //    reuse preloaded weights, or lazy-load configured GGUF model
            if let inFlightPreload = self.preloadTask {
                guard isForeground else {
                    throw InferenceError.backgroundExecutionBlocked
                }
                let loadStart = Date()
                await serviceLogger.log(.ai, level: .info, "Awaiting in-flight launch preload for '\(backendTag)'")
                do {
                    try await inFlightPreload.value
                    if await activeBackend.isLoaded {
                        modelLoadSeconds = max(0.0, Date().timeIntervalSince(loadStart))
                        wasPreloaded = !backendIsSimulated
                    } else if let configuredURL = self.configuredModelFileURL {
                        guard isForeground else {
                            throw InferenceError.backgroundExecutionBlocked
                        }
                        try await activeBackend.loadModel(at: configuredURL.path)
                        self.modelPath = configuredURL.path
                        modelLoadSeconds = max(0.0, Date().timeIntervalSince(loadStart))
                        wasPreloaded = false
                        await emitRuntimeSnapshot()
                    } else {
                        modelLoadSeconds = max(0.0, Date().timeIntervalSince(loadStart))
                        wasPreloaded = false
                    }
                } catch {
                    if let configuredURL = self.configuredModelFileURL {
                        guard isForeground else {
                            throw InferenceError.backgroundExecutionBlocked
                        }
                        try await activeBackend.loadModel(at: configuredURL.path)
                        self.modelPath = configuredURL.path
                        modelLoadSeconds = max(0.0, Date().timeIntervalSince(loadStart))
                        wasPreloaded = false
                        await emitRuntimeSnapshot()
                    } else {
                        throw error
                    }
                }
            } else if await activeBackend.isLoaded {
                modelLoadSeconds = 0.0
                wasPreloaded = !backendIsSimulated
            } else if let configuredURL = self.configuredModelFileURL {
                guard isForeground else {
                    throw InferenceError.backgroundExecutionBlocked
                }
                let loadStart = Date()
                await serviceLogger.log(.ai, level: .info, "Lazy-loading configured model '\(backendTag)' from '\(configuredURL.lastPathComponent)'")
                try await activeBackend.loadModel(at: configuredURL.path)
                self.modelPath = configuredURL.path
                modelLoadSeconds = max(0.0, Date().timeIntervalSince(loadStart))
                wasPreloaded = false
                await emitRuntimeSnapshot()
            } else {
                modelLoadSeconds = 0.0
                wasPreloaded = false
            }

            await serviceLogger.log(
                .ai,
                level: .info,
                "Starting synthesis for \(date) (backend=\(backendTag), simulated=\(backendIsSimulated), wasPreloaded=\(wasPreloaded), hasSleepEpisode=\(episode != nil), hasPriorBaseline=\(priorEvaluation != nil), hasPriorActivity=\(priorDayActivity != nil))"
            )

            // 5. Construct Formatted Qwen3 ChatML Prompt (using pre-night EMA baselines, daily activity, & completed workouts when available) & Start Generation
            let prompt = PromptBuilder.buildPrompt(
                evaluation: evaluation,
                episode: episode,
                priorEvaluation: priorEvaluation,
                priorDayActivity: priorDayActivity,
                todayActivity: todayActivity,
                priorDayWorkouts: priorDayWorkouts,
                todayWorkouts: todayWorkouts,
                priorDayStress: priorDayStress,
                useMetricDistance: useMetricDistance,
                format: .qwen3NoThink
            )
            prefillStartTime = Date()
            rawStream = try await activeBackend.generate(prompt: prompt, maxTokens: maxTokens)
        } catch {
            finishGeneration(generationID)
            await serviceLogger.log(.ai, level: .error, "Synthesis failed for \(date): \(error.localizedDescription)")
            throw error
        }

        let postLoadPeakMemory = max(baselineMemoryBytes, ProcessMemorySampler.currentPhysicalFootprintBytes())

        var createdTask: Task<Void, Never>?
        let outputStream = AsyncStream<String> { continuation in
            let streamTask = Task { [weak self] in
                var accumulatedText = ""
                var tokenCount = 0
                var firstTokenTime: Date?
                var peakMemoryBytes = postLoadPeakMemory

                for await token in rawStream {
                    if Task.isCancelled {
                        break
                    }
                    tokenCount += 1
                    if firstTokenTime == nil {
                        firstTokenTime = Date()
                        peakMemoryBytes = max(peakMemoryBytes, ProcessMemorySampler.currentPhysicalFootprintBytes())
                    } else if tokenCount % 8 == 0 {
                        peakMemoryBytes = max(peakMemoryBytes, ProcessMemorySampler.currentPhysicalFootprintBytes())
                    }
                    accumulatedText.append(token)
                    continuation.yield(token)
                }

                if !Task.isCancelled {
                    let completionTime = Date()
                    peakMemoryBytes = max(peakMemoryBytes, ProcessMemorySampler.currentPhysicalFootprintBytes())
                    let totalDurationSeconds = max(0.0001, completionTime.timeIntervalSince(synthesisStartTime))
                    let effectiveFirstTokenTime = firstTokenTime ?? completionTime
                    let ttftMs = max(0.0, effectiveFirstTokenTime.timeIntervalSince(synthesisStartTime) * 1000.0)
                    let prefillSeconds = max(0.0, effectiveFirstTokenTime.timeIntervalSince(prefillStartTime))
                    let decodeSeconds = max(0.0, completionTime.timeIntervalSince(effectiveFirstTokenTime))
                    let tokensPerSecond = Double(tokenCount) / totalDurationSeconds
                    let prefixCacheStats = await activeBackend.lastPromptPrefixCacheStats

                    let perfMetrics = InferencePerformanceMetrics(
                        modelTag: backendTag,
                        isSimulated: backendIsSimulated,
                        baselineMemoryBytes: baselineMemoryBytes,
                        peakMemoryBytes: peakMemoryBytes,
                        postUnloadMemoryBytes: nil,
                        modelLoadSeconds: modelLoadSeconds,
                        prefillSeconds: prefillSeconds,
                        decodeSeconds: decodeSeconds,
                        wasPreloaded: wasPreloaded,
                        cachedPrefixTokens: prefixCacheStats?.reusedTokens ?? 0,
                        totalPromptTokens: prefixCacheStats?.totalPromptTokens ?? 0,
                        timeToFirstTokenMs: ttftMs,
                        totalDurationSeconds: totalDurationSeconds,
                        tokensGenerated: tokenCount,
                        tokensPerSecond: tokensPerSecond,
                        recordedAt: completionTime
                    )
                    await self?.recordPerformanceMetrics(perfMetrics)
                    await serviceLogger.log(
                        .ai,
                        level: .info,
                        "[EdgeAI Perf] model=\(backendTag) simulated=\(backendIsSimulated) \(perfMetrics.summaryText) target<5s=\(perfMetrics.meetsLatencyTarget)"
                    )

                    // 6. Strip any stray <think> tags and persist updated evaluation BEFORE finishing stream
                    let persistedMarkdown = PromptBuilder.stripThinkingTags(accumulatedText)
                    let completedAtMs = Int64(completionTime.timeIntervalSince1970 * 1000)
                    let synthesisSource: String? = episode.map {
                        $0.sessionId.hasPrefix("heuristic_sleep_") ? "raw_sensors" : "ring_burst"
                    }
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
                        nocturnalRespiratoryRate: evaluation.nocturnalRespiratoryRate,
                        respiratoryRateBaseline: evaluation.respiratoryRateBaseline,
                        aiSynthesisMarkdown: persistedMarkdown,
                        aiModelTag: backendTag,
                        aiSynthesisGeneratedAt: completedAtMs,
                        aiSynthesisSource: synthesisSource,
                        overnightSpO2Average: evaluation.overnightSpO2Average,
                        breathingRegularityTier: evaluation.breathingRegularityTier,
                        generatedAt: completedAtMs
                    )

                    do {
                        try await database.saveDailyEvaluation(updatedEvaluation)
                        await serviceLogger.log(
                            .ai,
                            level: .info,
                            "Completed and persisted synthesis for \(date) (\(persistedMarkdown.count) chars, backend=\(backendTag))"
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

            createdTask = streamTask
            continuation.onTermination = { [weak self] termination in
                if case .cancelled = termination {
                    streamTask.cancel()
                    Task {
                        await self?.finishGeneration(generationID)
                    }
                }
            }
        }
        self.activeStreamTask = createdTask
        return outputStream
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
        self.lastInterruptionMessage = nil
        let activeBackend = self.backend
        let backendTag = activeBackend.modelTag
        let serviceLogger = self.logger
        let stream: AsyncStream<String>

        do {
            if !(await activeBackend.isLoaded) {
                if let inFlightPreload = self.preloadTask {
                    guard isForeground else {
                        throw InferenceError.backgroundExecutionBlocked
                    }
                    _ = try? await inFlightPreload.value
                }
                if !(await activeBackend.isLoaded), let configuredURL = self.configuredModelFileURL {
                    guard isForeground else {
                        throw InferenceError.backgroundExecutionBlocked
                    }
                    try await activeBackend.loadModel(at: configuredURL.path)
                    self.modelPath = configuredURL.path
                    await emitRuntimeSnapshot()
                }
            }

            await serviceLogger.log(.ai, level: .info, "Starting custom prompt stream (backend=\(backendTag), simulated=\(activeBackend.isSimulated))")
            stream = try await activeBackend.generate(prompt: prompt, maxTokens: maxTokens)
        } catch {
            finishGeneration(generationID)
            await serviceLogger.log(.ai, level: .error, "Custom prompt generation failed: \(error.localizedDescription)")
            throw error
        }

        var createdTask: Task<Void, Never>?
        let outputStream = AsyncStream<String> { continuation in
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

            createdTask = streamTask
            continuation.onTermination = { [weak self] termination in
                if case .cancelled = termination {
                    streamTask.cancel()
                    Task {
                        await self?.finishGeneration(generationID)
                    }
                }
            }
        }
        self.activeStreamTask = createdTask
        return outputStream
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
            self.activeStreamTask = nil
            self.isBusy = false
        }
    }

    private static func todayDateString(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: now)
    }

    private static func previousCalendarDate(before dateString: String) -> String? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: dateString),
              let prev = Calendar.current.date(byAdding: .day, value: -1, to: date) else {
            return nil
        }
        return formatter.string(from: prev)
    }
}
