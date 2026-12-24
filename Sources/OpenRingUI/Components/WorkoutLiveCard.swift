import SwiftUI
import Charts
import OpenRingCore
import OpenRingStorage

/// Live workout telemetry hero card: real-time BPM, Zone 1–5 pill, rolling HR sparkline,
/// zero-GeometryReader stacked zone bar, opt-in screen-awake toggle, and Pause/Resume/Finish controls (`v0.8`).
public struct WorkoutLiveCard: View {
    @ObservedObject public var viewModel: WorkoutViewModel
    @State private var showingFinishDialog: Bool = false

    public init(viewModel: WorkoutViewModel) {
        self.viewModel = viewModel
    }

    private var activeZone: HeartRateZone {
        viewModel.currentZone ?? .zone1
    }

    private var activeZoneColor: Color {
        viewModel.currentZone.map { Theme.hrZoneColor(for: $0) } ?? Theme.nominal
    }

    private var percentOfMaxText: String? {
        guard let bpm = viewModel.currentBpm, viewModel.activeMaxHeartRateUsed > 0 else { return nil }
        let pct = Int(round((Double(bpm) / Double(viewModel.activeMaxHeartRateUsed)) * 100.0))
        return "\(pct)% Max"
    }

    private var statusBadge: (label: String, color: Color) {
        if viewModel.isReconnecting {
            return ("RECONNECTING…", Theme.strain)
        }
        if viewModel.isPaused {
            return ("PAUSED", Theme.strain)
        }
        if viewModel.workoutStreamState == .starting {
            return ("STARTING…", Theme.nominal)
        }
        return ("LIVE", Theme.optimal)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. Status Header Strip
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusBadge.color)
                        .frame(width: 8, height: 8)
                    Text(statusBadge.label)
                        .font(.caption2)
                        .fontWeight(.bold)
                        .foregroundColor(statusBadge.color)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(statusBadge.color.opacity(0.14))
                .clipShape(Capsule())
                .fixedSize()

                HStack(spacing: 4) {
                    Image(systemName: viewModel.selectedActivityType.sfSymbol)
                        .font(.caption)
                    Text(viewModel.selectedActivityType.displayName)
                        .font(.caption)
                        .fontWeight(.semibold)
                }
                .foregroundColor(.primary)
                .lineLimit(1)

                Spacer(minLength: 4)

                if let battery = viewModel.ringBattery {
                    HStack(spacing: 3) {
                        Image(systemName: viewModel.isRingCharging ? "battery.100.bolt" : "battery.75")
                            .font(.caption2)
                        Text("\(battery)%")
                            .font(.caption2)
                            .monospacedDigit()
                    }
                    .foregroundColor(battery > 20 ? .secondary : Theme.critical)
                    .fixedSize()
                }
            }

            // 2. Hero BPM + Zone 1–5 Pill
            VStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "heart.fill")
                        .font(.title2)
                        .foregroundColor(viewModel.currentBpm != nil ? activeZoneColor : .secondary)

                    Text(viewModel.currentBpm.map { "\($0)" } ?? "--")
                        .font(.system(size: 62, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(viewModel.isReconnecting ? .secondary : .primary)

                    Text("bpm")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)
                }

                if let zone = viewModel.currentZone {
                    HStack(spacing: 6) {
                        Text("Zone \(zone.rawValue) · \(zone.displayName)")
                            .font(.caption)
                            .fontWeight(.semibold)
                        if let pct = percentOfMaxText {
                            Text("· \(pct)")
                                .font(.caption)
                                .monospacedDigit()
                        }
                    }
                    .foregroundColor(activeZoneColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(activeZoneColor.opacity(0.14))
                    .clipShape(Capsule())
                } else {
                    Text(viewModel.isReconnecting ? "Ring disconnected — reconnecting automatically…" : "Waiting for Gen 3 Exercise HR (~6s intervals)…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)

            // 3. 3-Column Live Metrics Strip
            HStack(spacing: 10) {
                liveMetricTile(
                    title: "Elapsed",
                    value: WorkoutViewModel.formatElapsed(viewModel.elapsedActiveSeconds)
                )
                liveMetricTile(
                    title: "Avg / Max",
                    value: viewModel.liveAverageHeartRate > 0
                        ? "\(Int(round(viewModel.liveAverageHeartRate))) / \(viewModel.liveMaxHeartRate)"
                        : "-- / --"
                )
                liveMetricTile(
                    title: "Active Burn",
                    value: "\(Int(round(viewModel.liveEstimatedCalories))) kcal"
                )
            }

            // 4. Rolling Live HR Sparkline (Swift Charts)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Live Heart Rate")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)
                    Spacer()
                    if let lastTs = viewModel.lastSampleTimestamp {
                        Text("Last reading \(lastTs.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                if viewModel.liveSamples.count >= 2 {
                    let displaySamples = Array(viewModel.liveSamples.suffix(120))
                    Chart(displaySamples) { sample in
                        let sampleDate = Date(timeIntervalSince1970: Double(sample.timestampMs) / 1000.0)
                        LineMark(
                            x: .value("Time", sampleDate),
                            y: .value("BPM", sample.heartRateBpm)
                        )
                        .foregroundStyle(activeZoneColor)
                        .interpolationMethod(.monotone)

                        AreaMark(
                            x: .value("Time", sampleDate),
                            y: .value("BPM", sample.heartRateBpm)
                        )
                        .foregroundStyle(activeZoneColor.opacity(0.14))
                        .interpolationMethod(.monotone)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartPlotStyle { plotArea in
                        plotArea.clipped()
                    }
                    .chartYAxis {
                        AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                                .foregroundStyle(Color.secondary.opacity(0.15))
                            AxisValueLabel {
                                if let bpm = value.as(Double.self) {
                                    Text("\(Int(round(bpm)))")
                                        .font(.caption2)
                                        .monospacedDigit()
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { value in
                            AxisValueLabel {
                                if let date = value.as(Date.self) {
                                    Text(date, format: .dateTime.hour().minute())
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    .frame(height: 120)
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.75)
                        Text("Collecting live HR trace from ring…")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 88)
                    .background(Theme.tertiaryBackground.opacity(0.6))
                    .cornerRadius(10)
                }
            }

            // 5. Live 5-Zone Stacked Bar + Compact Legend
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Heart Rate Zones")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("Max \(viewModel.activeMaxHeartRateUsed) bpm")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }

                WorkoutStackedZoneBar(breakdown: viewModel.liveZoneBreakdown)
                    .frame(height: 10)

                HStack(spacing: 6) {
                    ForEach(HeartRateZone.allCases, id: \.rawValue) { zone in
                        let secs = viewModel.liveZoneBreakdown.seconds(forZone: zone.rawValue)
                        VStack(spacing: 2) {
                            HStack(spacing: 3) {
                                Circle()
                                    .fill(Theme.hrZoneColor(for: zone))
                                    .frame(width: 6, height: 6)
                                Text(zone.shortLabel)
                                    .font(.caption2)
                                    .fontWeight(.semibold)
                                    .foregroundColor(.primary)
                            }
                            Text(WorkoutViewModel.formatShortDuration(secs))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }

            // 6. Opt-In Keep Screen Awake Toggle
            #if os(iOS)
            Toggle(isOn: $viewModel.keepScreenAwake) {
                Label("Keep Screen Awake", systemImage: "sun.max")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .tint(Theme.nominal)
            #endif

            // 7. Pause / Resume & Finish Controls
            HStack(spacing: 12) {
                Button {
                    Task {
                        if viewModel.isPaused {
                            await viewModel.resumeWorkout()
                        } else {
                            await viewModel.pauseWorkout()
                        }
                    }
                } label: {
                    Label(
                        viewModel.isPaused ? "Resume" : "Pause",
                        systemImage: viewModel.isPaused ? "play.fill" : "pause.fill"
                    )
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background((viewModel.isPaused ? Theme.optimal : Theme.strain).opacity(0.18))
                    .foregroundColor(viewModel.isPaused ? Theme.optimal : Theme.strain)
                    .cornerRadius(12)
                }
                .buttonStyle(.plain)

                Button {
                    showingFinishDialog = true
                } label: {
                    Label("Finish", systemImage: "stop.fill")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.critical)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(Theme.secondaryBackground)
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(activeZoneColor.opacity(0.35), lineWidth: 1)
        )
        .confirmationDialog(
            viewModel.isShortSession ? "Workout Under 1 Minute" : "Finish Workout?",
            isPresented: $showingFinishDialog,
            titleVisibility: .visible
        ) {
            Button("Save Workout") {
                Task { await viewModel.finishWorkout(discard: false) }
            }
            Button("Discard Workout", role: .destructive) {
                Task { await viewModel.finishWorkout(discard: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if viewModel.isShortSession {
                Text("This session is under 60 seconds (\(WorkoutViewModel.formatElapsed(viewModel.elapsedActiveSeconds))). Save it or discard?")
            } else {
                Text("This will stop live Exercise HR streaming on your ring and save your workout locally.")
            }
        }
    }

    private func liveMetricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.subheadline)
                .fontWeight(.bold)
                .monospacedDigit()
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.tertiaryBackground)
        .cornerRadius(10)
    }
}

/// Zero-GeometryReader proportional 5-zone stacked capsule bar (eliminates first-frame 0-width flashes inside ScrollView).
public struct WorkoutStackedZoneBar: View {
    public let breakdown: HRZoneBreakdown

    public init(breakdown: HRZoneBreakdown) {
        self.breakdown = breakdown
    }

    public var body: some View {
        ZStack {
            Capsule()
                .fill(Theme.tertiaryBackground)

            if breakdown.totalSeconds > 0 {
                Canvas { context, size in
                    let total = Double(breakdown.totalSeconds)
                    guard total > 0, size.width > 0 else { return }
                    var cursorX: CGFloat = 0
                    for zone in HeartRateZone.allCases {
                        let secs = breakdown.seconds(forZone: zone.rawValue)
                        guard secs > 0 else { continue }
                        let width = size.width * CGFloat(Double(secs) / total)
                        let rect = CGRect(x: cursorX, y: 0, width: width, height: size.height)
                        context.fill(Path(rect), with: .color(Theme.hrZoneColor(for: zone)))
                        cursorX += width
                    }
                }
                .clipShape(Capsule())
            }
        }
    }
}
