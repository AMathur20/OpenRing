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
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var hasEvaluation: Bool = false
    @Published public private(set) var evaluationDate: String = ""

    // MARK: - Dependencies

    private let database: DatabaseService
    private let inferenceService: LLMInferenceService

    // MARK: - Initialization

    public init(database: DatabaseService, inferenceService: LLMInferenceService) {
        self.database = database
        self.inferenceService = inferenceService
    }

    // MARK: - Actions

    /// Refreshes active backend metadata and reloads recovery synthesis for the target or latest date.
    public func refresh(for date: String? = nil) async {
        await loadTodaySynthesis(date: date)
    }

    /// Queries `LLMInferenceService.backendStatus()` to update backend labels and simulation state.
    public func refreshBackendStatus() async {
        let status = await inferenceService.backendStatus()
        self.modelTag = status.modelTag
        self.backendDisplayName = status.displayName
        self.isSimulated = status.isSimulated
        self.isModelLoaded = status.isLoaded
    }

    public func loadTodaySynthesis(date: String? = nil) async {
        await refreshBackendStatus()

        let targetDate = date ?? defaultEvaluationDate()
        self.evaluationDate = targetDate
        self.errorMessage = nil

        do {
            if let eval = try await database.fetchDailyEvaluation(for: targetDate) {
                hasEvaluation = true
                self.synthesisText = eval.aiSynthesisMarkdown ?? ""
                if let tag = eval.aiModelTag, !tag.isEmpty, !self.synthesisText.isEmpty {
                    self.modelTag = tag
                }
            } else if let latest = try await database.fetchLatestDailyEvaluation(before: nil) {
                hasEvaluation = true
                self.evaluationDate = latest.evaluationDate
                self.synthesisText = latest.aiSynthesisMarkdown ?? ""
                if let tag = latest.aiModelTag, !tag.isEmpty, !self.synthesisText.isEmpty {
                    self.modelTag = tag
                }
            } else {
                hasEvaluation = false
                self.synthesisText = ""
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

        self.isGenerating = true
        self.errorMessage = nil
        self.synthesisText = ""

        do {
            let stream = try await inferenceService.synthesizeDailyRecovery(for: evaluationDate)

            for await token in stream {
                self.synthesisText.append(token)
            }

            await refreshBackendStatus()
            self.isGenerating = false
        } catch {
            self.isGenerating = false
            self.errorMessage = error.localizedDescription
        }
    }

    public func setDirectSynthesis(text: String, modelTag: String = "simulated-mock-v0.1") {
        self.synthesisText = text
        self.modelTag = modelTag
        self.hasEvaluation = true
    }

    private func defaultEvaluationDate() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return formatter.string(from: Date())
    }
}
