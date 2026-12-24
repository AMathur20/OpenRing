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
                VStack(spacing: 18) {
                    // Historical Date Stepper when multiple evaluations exist
                    if viewModel.availableDates.count > 1 {
                        dateNavigationHeader
                    }

                    // Single compact fallback card only when running Simulated Fallback (no redundant header when real Qwen3 is active)
                    if viewModel.isSimulatedBackend {
                        simulatedFallbackCard
                    }

                    // Subtle notice when afternoon Ring Burst superseded morning Raw Sensors coaching
                    if viewModel.hasUpdatedRingBurstData && !viewModel.isGenerating {
                        ringBurstUpdateBanner
                    }

                    // Main Recovery Synthesis Card with Structured Sections, Live Telemetry & Typewriter Rendering
                    TypewriterTextCard(
                        text: viewModel.synthesisText,
                        isStreaming: viewModel.isGenerating,
                        modelTag: viewModel.modelTag,
                        isSimulated: viewModel.isSimulatedBackend,
                        performanceMetrics: viewModel.lastPerformanceMetrics,
                        liveMemoryFootprint: viewModel.currentMemoryFootprintFormatted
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
                                Text(generatingButtonLabel)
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
                .padding(.bottom, 36)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Recovery")
            .refreshable {
                await viewModel.refresh(for: viewModel.availableDates.isEmpty ? nil : viewModel.selectedDateString)
            }
            .task {
                viewModel.startObservingRuntime()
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

    private var ringBurstUpdateBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .font(.subheadline)
                .foregroundColor(Theme.optimal)

            VStack(alignment: .leading, spacing: 2) {
                Text("Updated Ring Burst Data Available")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                Text("Finalized overnight sleep stages arrived — tap Regenerate Coaching to refresh.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)
        }
        .padding(12)
        .background(Theme.optimal.opacity(0.10))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Theme.optimal.opacity(0.28), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private var generatingButtonLabel: String {
        if !viewModel.isSimulatedBackend {
            return viewModel.isAwaitingFirstToken
                ? "Loading Qwen3 onto Metal GPU..."
                : "Synthesizing on Metal GPU..."
        }
        return "Synthesizing Offline..."
    }

    private var simulatedFallbackCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "flask.fill")
                    .font(.subheadline)
                    .foregroundColor(Theme.strain)

                Text("Simulated AI Fallback")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)

                Spacer()

                Text("Offline")
                    .font(.caption2)
                    .fontWeight(.bold)
                    .foregroundColor(Theme.strain)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.strain.opacity(0.14))
                    .clipShape(Capsule())
            }

            Text("No on-device Qwen3 model is active yet. Download a local Apache 2.0 model in Settings to run real Metal GPU coaching.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let onNavigateToSettings {
                Button {
                    onNavigateToSettings()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("Download On-Device Model")
                            .fontWeight(.semibold)
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Theme.strain.opacity(0.18))
                    .foregroundColor(Theme.strain)
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Theme.strain.opacity(0.10))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.strain.opacity(0.32), lineWidth: 1)
        )
    }
}
