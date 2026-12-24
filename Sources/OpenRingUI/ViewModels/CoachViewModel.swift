import SwiftUI
import OpenRingCore
import OpenRingStorage
import OpenRingAI

/// MainActor-isolated ViewModel coordinating the Edge AI Recovery Coach (Tab 3).
@MainActor
public final class CoachViewModel: ObservableObject {

    // MARK: - Published Properties

    @Published public private(set) var synthesisText: String = ""
    @Published public private(set) var isGenerating: Bool = false
    @Published public private(set) var modelTag: String = ""
    @Published public private(set) var backendDisplayName: String = ""
    @Published public private(set) var isSimulated: Bool = false
    @Published public private(set) var isModelLoaded: Bool = false
    @Published public private(set) var activeModelDescriptor: EdgeModelDescriptor? = nil
    @Published public private(set) var isRuntimeCompiledWithLlamaCpp: Bool = LlamaCppBackend.isRuntimeCompiledWithLlamaCpp
    @Published public private(set) var lastPerformanceMetrics: InferencePerformanceMetrics? = nil
    @Published public private(set) var currentMemoryFootprintFormatted: String = ProcessMemorySampler.formattedBytes(ProcessMemorySampler.currentPhysicalFootprintBytes())
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var hasEvaluation: Bool = false
    @Published public private(set) var evaluationDate: String = ""
    @Published public private(set) var hasUpdatedRingBurstData: Bool = false

    /// Convenience alias for `isSimulated`.
    public var isSimulatedBackend: Bool { isSimulated }

    /// True while an on-device or simulated inference call has started but has not yet emitted its first token.
    public var isAwaitingFirstToken: Bool { isGenerating && synthesisText.isEmpty }

    // Historical Date Navigation
    @Published public var selectedDate: Date = Date()
    @Published public private(set) var selectedDateString: String
    @Published public private(set) var availableDates: [String] = []

    public var canSelectPreviousDay: Bool {
        guard let idx = availableDates.firstIndex(of: selectedDateString) else {
            return availableDates.contains { $0 < selectedDateString }
        }
        return idx > 0
    }

    public var canSelectNextDay: Bool {
        guard let idx = availableDates.firstIndex(of: selectedDateString) else {
            return availableDates.contains { $0 > selectedDateString }
        }
        return idx < availableDates.count - 1
    }

    // MARK: - Dependencies

    private let database: DatabaseService
    private let inferenceService: LLMInferenceService
    private var runtimeObservationTask: Task<Void, Never>?

    // MARK: - Initialization

    public init(database: DatabaseService, inferenceService: LLMInferenceService) {
        self.database = database
        self.inferenceService = inferenceService
        self.selectedDateString = Self.formatDateString(Date())
    }

    deinit {
        runtimeObservationTask?.cancel()
    }

    /// Subscribes to live `LLMInferenceService.subscribeRuntimeSnapshots()` transitions so
    /// downloading, switching, or deleting a Qwen3 model updates RecoveryCoachView with zero restart.
    public func startObservingRuntime() {
        guard runtimeObservationTask == nil else { return }
        let service = inferenceService
        runtimeObservationTask = Task { [weak self] in
            let stream = await service.subscribeRuntimeSnapshots()
            for await snapshot in stream {
                guard !Task.isCancelled else { break }
                self?.applyRuntimeSnapshot(snapshot)
            }
        }
    }

    /// Stops active runtime snapshot observation.
    public func stopObservingRuntime() {
        runtimeObservationTask?.cancel()
        runtimeObservationTask = nil
    }

    // MARK: - Date Navigation

    public func selectDate(_ dateString: String) async {
        self.selectedDateString = dateString
        if let parsed = Self.parseDateString(dateString) {
            self.selectedDate = parsed
        }
        await loadTodaySynthesis(date: dateString)
    }

    public func selectPreviousDay() async {
        if let idx = availableDates.firstIndex(of: selectedDateString), idx > 0 {
            await selectDate(availableDates[idx - 1])
        } else if let prev = availableDates.last(where: { $0 < selectedDateString }) {
            await selectDate(prev)
        }
    }

    public func selectNextDay() async {
        if let idx = availableDates.firstIndex(of: selectedDateString), idx + 1 < availableDates.count {
            await selectDate(availableDates[idx + 1])
        } else if let next = availableDates.first(where: { $0 > selectedDateString }) {
            await selectDate(next)
        }
    }

    // MARK: - Actions

    /// Refreshes active backend metadata and reloads recovery synthesis for the target or latest date.
    public func refresh(for date: String? = nil) async {
        await loadTodaySynthesis(date: date)
    }

    /// Queries `LLMInferenceService.activeRuntimeSnapshot()` to update backend labels, model descriptor, simulation state, and live telemetry.
    public func refreshBackendStatus() async {
        let snapshot = await inferenceService.activeRuntimeSnapshot()
        applyRuntimeSnapshot(snapshot)
    }

    /// Samples current process physical memory footprint (`phys_footprint`) for live UI telemetry.
    public func refreshMemoryFootprint() {
        self.currentMemoryFootprintFormatted = ProcessMemorySampler.formattedBytes(
            ProcessMemorySampler.currentPhysicalFootprintBytes()
        )
    }

    private func applyRuntimeSnapshot(_ snapshot: EdgeAIRuntimeSnapshot) {
        self.modelTag = snapshot.modelTag
        self.backendDisplayName = snapshot.backendDisplayName
        self.isSimulated = snapshot.isSimulated
        self.isModelLoaded = snapshot.isLoaded
        self.activeModelDescriptor = snapshot.activeModelDescriptor
        self.isRuntimeCompiledWithLlamaCpp = snapshot.isRuntimeCompiledWithLlamaCpp
        self.lastPerformanceMetrics = snapshot.lastPerformanceMetrics
        refreshMemoryFootprint()
    }

    public func loadTodaySynthesis(date: String? = nil) async {
        await refreshBackendStatus()

        let targetDate = date ?? defaultEvaluationDate()
        self.evaluationDate = targetDate
        self.selectedDateString = targetDate
        if let parsed = Self.parseDateString(targetDate) {
            self.selectedDate = parsed
        }
        self.errorMessage = nil

        do {
            let allEvaluations = try await database.fetchAllDailyEvaluations()
            self.availableDates = allEvaluations.map(\.evaluationDate).sorted()

            if let eval = try await database.fetchDailyEvaluation(for: targetDate) {
                hasEvaluation = true
                self.evaluationDate = eval.evaluationDate
                self.selectedDateString = eval.evaluationDate
                if let parsed = Self.parseDateString(eval.evaluationDate) {
                    self.selectedDate = parsed
                }
                self.synthesisText = eval.aiSynthesisMarkdown ?? ""
                if let tag = eval.aiModelTag, !tag.isEmpty, !self.synthesisText.isEmpty {
                    self.modelTag = tag
                }
                let episode = try? await database.fetchSleepEpisode(forDate: eval.evaluationDate)
                self.hasUpdatedRingBurstData = Self.isCoachingStaleForRingBurst(evaluation: eval, episode: episode)
            } else if date == nil, let latest = try await database.fetchLatestDailyEvaluation(before: nil) {
                hasEvaluation = true
                self.evaluationDate = latest.evaluationDate
                self.selectedDateString = latest.evaluationDate
                if let parsed = Self.parseDateString(latest.evaluationDate) {
                    self.selectedDate = parsed
                }
                self.synthesisText = latest.aiSynthesisMarkdown ?? ""
                if let tag = latest.aiModelTag, !tag.isEmpty, !self.synthesisText.isEmpty {
                    self.modelTag = tag
                }
                let episode = try? await database.fetchSleepEpisode(forDate: latest.evaluationDate)
                self.hasUpdatedRingBurstData = Self.isCoachingStaleForRingBurst(evaluation: latest, episode: episode)
            } else {
                hasEvaluation = false
                self.synthesisText = ""
                self.hasUpdatedRingBurstData = false
            }
        } catch {
            self.errorMessage = "Failed to load evaluation: \(error.localizedDescription)"
        }
    }

    public func generateSynthesis() async {
        guard !isGenerating else { return }
        guard !evaluationDate.isEmpty else {
            self.errorMessage = "No daily evaluation available to synthesize."
            return
        }

        await refreshBackendStatus()

        let previousSynthesis = self.synthesisText
        self.isGenerating = true
        self.errorMessage = nil
        self.synthesisText = ""

        do {
            let stream = try await inferenceService.synthesizeDailyRecovery(for: evaluationDate)

            for await token in stream {
                self.synthesisText.append(token)
            }

            let snapshot = await inferenceService.activeRuntimeSnapshot()
            applyRuntimeSnapshot(snapshot)
            self.isGenerating = false

            if let interruption = snapshot.lastInterruptionMessage {
                self.errorMessage = interruption
                self.synthesisText = previousSynthesis
            } else {
                self.hasUpdatedRingBurstData = false
            }
        } catch {
            self.isGenerating = false
            self.synthesisText = previousSynthesis
            refreshMemoryFootprint()
            self.errorMessage = error.localizedDescription
        }
    }

    /// Returns `true` when cached AI coaching was generated against morning Raw Sensors data (or before
    /// a newer Ring Burst evaluation superseded it) and a finalized hardware Ring Burst episode now exists.
    internal static func isCoachingStaleForRingBurst(
        evaluation: DailyEvaluationRecord,
        episode: SleepEpisodeRecord?
    ) -> Bool {
        guard let markdown = evaluation.aiSynthesisMarkdown, !markdown.isEmpty else { return false }
        guard let episode, !episode.sessionId.hasPrefix("heuristic_sleep_") else { return false }
        if evaluation.aiSynthesisSource == "raw_sensors" {
            return true
        }
        if let synthAt = evaluation.aiSynthesisGeneratedAt,
           evaluation.generatedAt > synthAt + 1_000,
           evaluation.aiSynthesisSource != "ring_burst" {
            return true
        }
        return false
    }

    public func setDirectSynthesis(text: String, modelTag: String = "simulated-mock-v0.1") {
        self.synthesisText = text
        self.modelTag = modelTag
        self.hasEvaluation = true
    }

    private func defaultEvaluationDate() -> String {
        Self.formatDateString(Date())
    }

    private static func formatDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    private static func parseDateString(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return formatter.date(from: string)
    }
}
