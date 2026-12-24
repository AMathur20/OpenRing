import SwiftUI
import OpenRingCore
import OpenRingStorage

/// Tab 3: Live Workout Tracking (`0x22` Exercise HR + 5-Zone DSP) and Historical Workouts View (`v0.8`).
public struct WorkoutsView: View {
    private struct SelectedWorkoutDetail: Identifiable {
        let session: WorkoutSessionRecord
        let samples: [WorkoutHRSampleRecord]
        var id: String { session.sessionId }
    }

    @ObservedObject public var viewModel: WorkoutViewModel
    private let onNavigateToSettings: (() -> Void)?

    @State private var selectedWorkoutDetail: SelectedWorkoutDetail? = nil

    public init(
        viewModel: WorkoutViewModel,
        onNavigateToSettings: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.onNavigateToSettings = onNavigateToSettings
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    // Error Banner
                    if let errorText = viewModel.errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(Theme.critical)
                            Text(errorText)
                                .font(.footnote)
                                .foregroundColor(Theme.critical)
                            Spacer()
                            Button {
                                viewModel.errorMessage = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(12)
                        .background(Theme.critical.opacity(0.12))
                        .cornerRadius(10)
                    }

                    // Crash / Unfinished Session Recovery Banner
                    if let recoverable = viewModel.recoverableSession, !viewModel.isWorkoutActive {
                        recoveryBannerCard(recoverable)
                    }

                    // Live Workout Telemetry Card OR Idle Launcher
                    if viewModel.isWorkoutActive {
                        WorkoutLiveCard(viewModel: viewModel)
                    } else {
                        workoutLauncherCard
                    }

                    // Historical Workouts Section
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Workout History")
                                .font(.headline)
                                .foregroundColor(.primary)
                            Spacer()
                            if !viewModel.recentWorkouts.isEmpty {
                                Text("\(viewModel.recentWorkouts.count) total")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }

                        if viewModel.availableDates.count > 1 {
                            DateNavigationHeader(
                                selectedDateString: viewModel.selectedDateString,
                                availableDates: viewModel.availableDates,
                                canSelectPrevious: viewModel.canSelectPreviousDay,
                                canSelectNext: viewModel.canSelectNextDay,
                                previousAccessibilityLabel: "Previous workout day",
                                nextAccessibilityLabel: "Next workout day",
                                onSelectPrevious: { Task { await viewModel.selectPreviousDay() } },
                                onSelectNext: { Task { await viewModel.selectNextDay() } },
                                onSelectDate: { date in Task { await viewModel.selectDate(date) } }
                            )
                        }

                        if viewModel.workoutsForSelectedDate.isEmpty {
                            emptyHistoryCard
                        } else {
                            VStack(spacing: 12) {
                                ForEach(viewModel.workoutsForSelectedDate) { session in
                                    Button {
                                        Task {
                                            let fetchedSamples = await viewModel.fetchSamples(for: session.sessionId)
                                            selectedWorkoutDetail = SelectedWorkoutDetail(
                                                session: session,
                                                samples: fetchedSamples
                                            )
                                        }
                                    } label: {
                                        workoutSummaryCard(session)
                                    }
                                    .buttonStyle(.plain)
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
            .navigationTitle("Workouts")
            .refreshable {
                await viewModel.refreshHistory()
            }
            .task {
                await viewModel.checkForRecoverableSession()
                await viewModel.refreshHistory()
            }
            .onAppear {
                viewModel.setWorkoutsTabVisible(true)
            }
            .onDisappear {
                viewModel.setWorkoutsTabVisible(false)
            }
            .sheet(item: $selectedWorkoutDetail) { detail in
                WorkoutDetailSheet(
                    session: detail.session,
                    samples: detail.samples,
                    onDelete: {
                        Task { await viewModel.deleteWorkout(sessionId: detail.session.sessionId) }
                    }
                )
            }
        }
    }

    // MARK: - Subviews

    private var workoutLauncherCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Live Exercise HR", systemImage: "waveform.path.ecg")
                    .font(.headline)
                    .foregroundColor(.primary)
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(viewModel.isConnectedAndAuthenticated ? Theme.optimal : .secondary)
                        .frame(width: 8, height: 8)
                    Text(viewModel.isConnectedAndAuthenticated ? "Ring Ready" : "Ring Disconnected")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(viewModel.isConnectedAndAuthenticated ? Theme.optimal : .secondary)
                }
            }

            // Dropdown Activity Type Selector (avoids horizontal swipe collision with 5-tab navigation)
            HStack(spacing: 12) {
                Text("Workout Type")
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundColor(.secondary)

                Spacer(minLength: 8)

                Menu {
                    Picker("Workout Type", selection: $viewModel.selectedActivityType) {
                        ForEach(WorkoutActivityType.allCases) { activity in
                            Label(activity.displayName, systemImage: activity.sfSymbol)
                                .tag(activity)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.selectedActivityType.sfSymbol)
                            .font(.subheadline)
                            .foregroundColor(Theme.nominal)
                        Text(viewModel.selectedActivityType.displayName)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(.primary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.tertiaryBackground)
                    .cornerRadius(10)
                }
                .accessibilityLabel("Workout Type: \(viewModel.selectedActivityType.displayName)")
            }

            // Start Live Workout CTA (Strictly Ring-Gated — No Manual Fallback)
            if viewModel.isConnectedAndAuthenticated {
                Button {
                    Task { await viewModel.startWorkout() }
                } label: {
                    HStack(spacing: 8) {
                        if viewModel.isStartingWorkout {
                            ProgressView()
                                .tint(.white)
                            Text("Starting Exercise HR…")
                                .fontWeight(.semibold)
                        } else {
                            Image(systemName: "play.fill")
                            Text("Start Live Workout")
                                .fontWeight(.semibold)
                        }
                    }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(viewModel.isStartingWorkout ? Theme.optimal.opacity(0.6) : Theme.optimal)
                    .foregroundColor(.white)
                    .cornerRadius(12)
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isStartingWorkout)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Connect your authenticated Oura Ring Gen 3 to stream live Exercise HR zones and active calories.")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    if let onNavigateToSettings {
                        Button {
                            onNavigateToSettings()
                        } label: {
                            Label("Connect Ring in Settings", systemImage: "gearshape.fill")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Theme.nominal.opacity(0.16))
                                .foregroundColor(Theme.nominal)
                                .cornerRadius(10)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.secondaryBackground)
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
    }

    private func recoveryBannerCard(_ session: WorkoutSessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .foregroundColor(Theme.strain)
                Text("Unfinished Workout Found")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                Spacer()
                Text(WorkoutViewModel.formatShortDuration(session.activeDurationSeconds))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }

            Text("\(session.activityType.displayName) · \(session.sampleCount) HR samples saved before app closed.")
                .font(.caption)
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                Button("Resume") {
                    Task { await viewModel.resumeRecoveredSession() }
                }
                .font(.caption)
                .fontWeight(.semibold)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Theme.optimal.opacity(0.16))
                .foregroundColor(Theme.optimal)
                .cornerRadius(8)

                Button("Save & Finish") {
                    Task { await viewModel.saveRecoveredSessionAsCompleted() }
                }
                .font(.caption)
                .fontWeight(.semibold)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Theme.nominal.opacity(0.16))
                .foregroundColor(Theme.nominal)
                .cornerRadius(8)

                Spacer()

                Button("Discard", role: .destructive) {
                    Task { await viewModel.discardRecoveredSession() }
                }
                .font(.caption)
                .fontWeight(.semibold)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .foregroundColor(Theme.critical)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(Theme.strain.opacity(0.10))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.strain.opacity(0.32), lineWidth: 1)
        )
    }

    private func workoutSummaryCard(_ session: WorkoutSessionRecord) -> some View {
        let domZone = session.zoneBreakdown.dominantZone.flatMap(HeartRateZone.init(rawValue:))
        let accent = domZone.map { Theme.hrZoneColor(for: $0) } ?? Theme.nominal
        let startDate = Date(timeIntervalSince1970: Double(session.startTime) / 1000.0)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: session.activityType.sfSymbol)
                    .font(.subheadline)
                    .foregroundColor(accent)
                    .frame(width: 34, height: 34)
                    .background(accent.opacity(0.14))
                    .clipShape(Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(session.activityType.displayName)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.primary)
                    Text(startDate.formatted(date: .omitted, time: .shortened))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Spacer()

                if let domZone {
                    Text("\(domZone.shortLabel) · \(domZone.displayName)")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(accent.opacity(0.14))
                        .clipShape(Capsule())
                        .fixedSize()
                }

                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 14) {
                Label(WorkoutViewModel.formatShortDuration(session.activeDurationSeconds), systemImage: "clock")
                if session.averageHeartRate > 0 {
                    Label("\(Int(round(session.averageHeartRate))) avg / \(session.maxHeartRate) max", systemImage: "heart.fill")
                }
                Label("\(Int(round(session.estimatedCalories))) kcal", systemImage: "flame.fill")
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            WorkoutStackedZoneBar(breakdown: session.zoneBreakdown)
                .frame(height: 6)
        }
        .padding(14)
        .background(Theme.secondaryBackground)
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
    }

    private var emptyHistoryCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "figure.run")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("No Workouts Recorded")
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(.primary)
            Text("Start a live workout above while wearing your ring to track real-time heart rate zones and active burn locally.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, minHeight: 150)
        .padding(16)
        .background(Theme.secondaryBackground)
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
    }
}
