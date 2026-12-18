import SwiftUI
import OpenRingCore
import OpenRingStorage
import OpenRingAI

/// Tab 3: On-Device Edge AI Recovery Coach View (DEC-004, DEC-005, DEC-012, DEC-018).
public struct RecoveryCoachView: View {
    @ObservedObject public var viewModel: CoachViewModel
    private let onNavigateToSettings: (() -> Void)?

    public init(
        viewModel: CoachViewModel,
        onNavigateToSettings: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.onNavigateToSettings = onNavigateToSettings
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Historical Date Stepper when multiple evaluations exist
                    if viewModel.availableDates.count > 1 {
                        dateNavigationHeader
                    }

                    // Honest Simulated Backend Banner when running MockInferenceBackend
                    if viewModel.isSimulated {
                        simulatedBackendBanner
                    }

                    // Header Card: Active AI Backend Specs
                    engineHeaderCard

                    // Main Recovery Synthesis Card with Live Typewriter Rendering
                    TypewriterTextCard(
                        text: viewModel.synthesisText,
                        isStreaming: viewModel.isGenerating,
                        modelTag: viewModel.modelTag,
                        isSimulated: viewModel.isSimulated
                    )

                    // Error message display
                    if let err = viewModel.errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(Theme.critical)
                            Text(err)
                                .font(.footnote)
                                .foregroundColor(Theme.critical)
                        }
                        .padding(12)
                        .background(Theme.critical.opacity(0.12))
                        .cornerRadius(10)
                    }

                    // Action Trigger Button
                    Button {
                        Task {
                            await viewModel.generateSynthesis()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if viewModel.isGenerating {
                                ProgressView()
                                    .tint(.white)
                                Text("Synthesizing Offline...")
                                    .fontWeight(.semibold)
                            } else {
                                Image(systemName: "sparkles")
                                Text(viewModel.synthesisText.isEmpty ? "Synthesize Morning Recovery" : "Regenerate Coaching")
                                    .fontWeight(.semibold)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .foregroundColor(.white)
                        .background(
                            viewModel.isGenerating || !viewModel.hasEvaluation ? Theme.nominal.opacity(0.55) : Theme.nominal
                        )
                        .cornerRadius(14)
                    }
                    .disabled(viewModel.isGenerating || !viewModel.hasEvaluation)

                    if !viewModel.hasEvaluation {
                        VStack(spacing: 10) {
                            Text("Sync nightly telemetry to enable AI recovery synthesis.")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            if let onNavigateToSettings {
                                Button {
                                    onNavigateToSettings()
                                } label: {
                                    Label("Open Ring Settings", systemImage: "gearshape.fill")
                                        .font(.caption)
                                        .fontWeight(.semibold)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(Theme.secondaryBackground)
                                        .foregroundColor(Theme.nominal)
                                        .cornerRadius(8)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Recovery")
            .refreshable {
                await viewModel.refresh(for: viewModel.availableDates.isEmpty ? nil : viewModel.selectedDateString)
            }
            .task {
                await viewModel.refresh()
            }
        }
    }

    // MARK: - Subviews

    private var dateNavigationHeader: some View {
        HStack {
            Button {
                Task { await viewModel.selectPreviousDay() }
            } label: {
                Image(systemName: "chevron.left.circle.fill")
                    .font(.title3)
                    .foregroundColor(viewModel.canSelectPreviousDay ? Theme.nominal : .secondary.opacity(0.35))
            }
            .disabled(!viewModel.canSelectPreviousDay)
            .accessibilityLabel("Previous evaluation day")

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "calendar")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(viewModel.selectedDateString)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
            }

            Spacer()

            Button {
                Task { await viewModel.selectNextDay() }
            } label: {
                Image(systemName: "chevron.right.circle.fill")
                    .font(.title3)
                    .foregroundColor(viewModel.canSelectNextDay ? Theme.nominal : .secondary.opacity(0.35))
            }
            .disabled(!viewModel.canSelectNextDay)
            .accessibilityLabel("Next evaluation day")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.secondaryBackground)
        .cornerRadius(10)
    }

    private var simulatedBackendBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundColor(Theme.strain)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text("Simulated AI (Mock Backend — On-Device llama.cpp Deferred)")
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundColor(Theme.strain)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Responses are generated offline by the deterministic mock backend during hardware triage. Real on-device llama.cpp + Metal GPU inference is deferred to Phase 6B.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Theme.strain.opacity(0.12))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Theme.strain.opacity(0.35), lineWidth: 1)
        )
    }

    private var engineHeaderCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill((viewModel.isSimulated ? Theme.strain : Theme.nominal).opacity(0.15))
                    .frame(width: 44, height: 44)
                Image(systemName: viewModel.isSimulated ? "flask.fill" : "apple.terminal")
                    .font(.system(size: 20))
                    .foregroundColor(viewModel.isSimulated ? Theme.strain : Theme.nominal)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(viewModel.isSimulated ? "Simulated Recovery Engine" : "Edge AI Engine")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.primary)

                    Text(viewModel.isSimulated ? "Mock Backend" : "100% Offline")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .foregroundColor(viewModel.isSimulated ? Theme.strain : Theme.optimal)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((viewModel.isSimulated ? Theme.strain : Theme.optimal).opacity(0.12))
                        .clipShape(Capsule())
                }

                Text(
                    viewModel.backendDisplayName.isEmpty
                        ? (viewModel.modelTag.isEmpty ? "Checking AI backend..." : viewModel.modelTag)
                        : viewModel.backendDisplayName
                )
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                if !viewModel.modelTag.isEmpty {
                    Text("Model Tag: \(viewModel.modelTag)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()
        }
        .padding(14)
        .background(Theme.secondaryBackground)
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
    }
}
