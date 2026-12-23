import SwiftUI
import OpenRingCore
import OpenRingStorage

/// Tab 2: Sleep Architecture and 60 FPS Hypnogram View (DEC-018).
public struct SleepArchitectureView: View {
    @ObservedObject public var viewModel: SleepViewModel
    @AppStorage(TemperatureUnit.defaultsKey) private var temperatureUnitRaw: String = TemperatureUnit.fahrenheit.rawValue
    @Binding private var isScrubbingHypnogram: Bool
    private let onNavigateToSettings: (() -> Void)?

    private var temperatureUnit: TemperatureUnit {
        TemperatureUnit(rawValue: temperatureUnitRaw) ?? .fahrenheit
    }

    public init(
        viewModel: SleepViewModel,
        isScrubbingHypnogram: Binding<Bool> = .constant(false),
        onNavigateToSettings: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self._isScrubbingHypnogram = isScrubbingHypnogram
        self.onNavigateToSettings = onNavigateToSettings
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let errorText = viewModel.lastErrorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(Theme.critical)
                            Text(errorText)
                                .font(.footnote)
                                .foregroundColor(Theme.critical)
                            Spacer()
                        }
                        .padding(12)
                        .background(Theme.critical.opacity(0.12))
                        .cornerRadius(10)
                    }

                    if viewModel.availableDates.count > 1 {
                        dateNavigationHeader
                    }

                    if !viewModel.hasSleepSession {
                        emptyStateCard
                    } else {
                        // Central Sleep Score Gauge + Overnight Source Pill
                        VStack(spacing: 10) {
                            ScoreGaugeView(
                                score: viewModel.sleepScore,
                                title: "Sleep Score",
                                subtitle: viewModel.sleepTierLabel,
                                size: 190,
                                lineWidth: 16
                            )

                            if let source = viewModel.overnightDataSource {
                                OvernightSourceBadge(source: source, showSleepDetail: source == .rawSensors)
                            }
                        }
                        .padding(.top, 6)
                        .padding(.bottom, 12)

                        // 60 FPS Interactive Hypnogram Chart (SwiftUI Charts)
                        VStack(alignment: .leading, spacing: 8) {
                            HypnogramChartView(
                                epochs: viewModel.hypnogramEpochs,
                                selectedEpoch: $viewModel.selectedEpoch,
                                isScrubbing: $isScrubbingHypnogram
                            )

                            HStack(spacing: 8) {
                                stageSummaryChip(label: "Deep", percent: viewModel.deepSleepPercent, color: Theme.deepSleep)
                                stageSummaryChip(label: "REM", percent: viewModel.remSleepPercent, color: Theme.remSleep)
                                stageSummaryChip(label: "Light", percent: viewModel.lightSleepPercent, color: Theme.lightSleep)
                                stageSummaryChip(label: "Awake", percent: viewModel.awakePercent, color: Theme.awake)
                            }
                            .padding(.horizontal, 2)
                        }

                        // Sleep Architecture Stage Durations Breakdown
                        stageBreakdownCard

                        // DEC-024 Sleep Contributors Breakdown Card
                        if let contributors = viewModel.sleepContributors {
                            sleepContributorsCard(contributors)
                        }

                        // Nocturnal Vitals Summary Card
                        nocturnalVitalsCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Sleep")
            .refreshable {
                await viewModel.loadSleep(forDate: viewModel.availableDates.isEmpty ? nil : viewModel.selectedDateString)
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
            .accessibilityLabel("Previous sleep night")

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
            .accessibilityLabel("Next sleep night")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.secondaryBackground)
        .cornerRadius(10)
    }

    private var stageBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Stage Breakdown")
                    .font(.headline)
                    .foregroundColor(.primary)

                Spacer()

                Text(viewModel.durationString)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
            }

            VStack(spacing: 10) {
                stageProgressRow(
                    title: "Deep Sleep",
                    durationSec: viewModel.deepSleepSeconds,
                    color: Theme.deepSleep,
                    targetText: "Target: ≥ 1h 30m"
                )

                stageProgressRow(
                    title: "REM Sleep",
                    durationSec: viewModel.remSleepSeconds,
                    color: Theme.remSleep,
                    targetText: "Target: ≥ 1h 30m"
                )

                stageProgressRow(
                    title: "Light Sleep",
                    durationSec: viewModel.lightSleepSeconds,
                    color: Theme.lightSleep,
                    targetText: "Core restorative sleep"
                )

                stageProgressRow(
                    title: "Awake",
                    durationSec: viewModel.awakeSeconds,
                    color: Theme.awake,
                    targetText: "Time awake in bed"
                )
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

    private func stageSummaryChip(label: String, percent: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text("\(label) \(percent)%")
                .font(.caption2)
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(Theme.secondaryBackground)
        .cornerRadius(8)
    }

    private func stageProgressRow(
        title: String,
        durationSec: Int,
        color: Color,
        targetText: String
    ) -> some View {
        let total = max(1, viewModel.totalTimeInBedSeconds)
        let fraction = min(1.0, Double(durationSec) / Double(total))
        let hours = durationSec / 3600
        let mins = (durationSec % 3600) / 60
        let timeStr = hours > 0 ? "\(hours)h \(mins)m" : "\(mins)m"
        let pct = viewModel.stagePercentage(for: durationSec)

        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(color)
                        .frame(width: 8, height: 8)
                    Text(title)
                        .font(.subheadline)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                }

                Spacer()

                Text(timeStr)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .foregroundColor(.primary)

                Text("\(pct)%")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.14))
                    .clipShape(Capsule())
            }

            progressBar(fraction: fraction, color: color)

            HStack {
                Text(targetText)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue("\(timeStr), \(pct) percent")
    }

    private func sleepContributorsCard(_ contributors: SleepContributors) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Sleep Contributors")
                    .font(.headline)
                    .foregroundColor(.primary)
                Spacer()
                Text(contributors.tier.label)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(tierColor(for: contributors.tier))
                    .lineLimit(1)
            }

            VStack(spacing: 12) {
                contributorRow(title: "Total Sleep", score: contributors.totalSleep)
                contributorRow(title: "Efficiency", score: contributors.efficiency)
                contributorRow(title: "Deep Sleep", score: contributors.deepSleep)
                contributorRow(title: "REM Sleep", score: contributors.remSleep)
                contributorRow(title: "Latency", score: contributors.latency)
                contributorRow(title: "Timing", score: contributors.timing)
                contributorRow(title: "Restfulness", score: contributors.restfulness)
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

    private func contributorRow(
        title: String,
        score: Int
    ) -> some View {
        let clamped = min(max(score, 0), 100)
        let tier = ScoreTier(score: clamped)
        let color = tierColor(for: tier)
        let fraction = Double(clamped) / 100.0

        return VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 8)

                Text(tier.label)
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.12))
                    .clipShape(Capsule())

                Text("\(clamped)")
                    .font(.subheadline)
                    .fontWeight(.bold)
                    .monospacedDigit()
                    .foregroundColor(.primary)
                    .frame(minWidth: 28, alignment: .trailing)
            }

            progressBar(fraction: fraction, color: color)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue("\(clamped) out of 100, \(tier.label)")
    }

    private func progressBar(fraction: Double, color: Color) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(color.opacity(0.18))
            SleepProgressBarShape(fraction: fraction)
                .fill(color)
        }
        .frame(height: 6)
    }

    private func tierColor(for tier: ScoreTier) -> Color {
        switch tier {
        case .optimal: return Theme.optimal
        case .good: return Theme.nominal
        case .fair: return Theme.strain
        case .payAttention: return Theme.critical
        }
    }

    private var nocturnalVitalsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Nocturnal Vitals")
                .font(.headline)
                .foregroundColor(.primary)

            Divider()
                .background(Theme.cardBorder)

            HStack {
                vitalMetricItem(
                    title: "Lowest HR",
                    value: "\(viewModel.lowestHeartRate) bpm",
                    icon: "heart.fill",
                    color: Theme.optimal
                )

                Spacer()

                vitalMetricItem(
                    title: "Avg HR",
                    value: String(format: "%.0f bpm", viewModel.averageHeartRate),
                    icon: "waveform.path",
                    color: Theme.nominal
                )

                Spacer()

                vitalMetricItem(
                    title: "Avg HRV",
                    value: String(format: "%.0f ms", viewModel.averageRmssd),
                    icon: "waveform.path.ecg",
                    color: Theme.nominal
                )

                Spacer()

                vitalMetricItem(
                    title: "Temp Offset",
                    value: viewModel.formattedTemperatureOffset(unit: temperatureUnit),
                    icon: "thermometer.medium",
                    color: viewModel.temperatureDeviation >= 0.5 ? Theme.strain : Theme.optimal
                )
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

    private func vitalMetricItem(
        title: String,
        value: String,
        icon: String,
        color: Color
    ) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundColor(color)
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.subheadline)
                .fontWeight(.bold)
                .foregroundColor(.primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var emptyStateCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "bed.double")
                .font(.system(size: 44))
                .foregroundColor(.secondary)

            Text("No Sleep Sessions Recorded")
                .font(.headline)
                .foregroundColor(.primary)

            Text("Wear your ring overnight. Once synced, your interactive hypnogram and sleep stage breakdown will render here at 60 FPS.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)

            if let onNavigateToSettings {
                Button {
                    onNavigateToSettings()
                } label: {
                    Label("Open Ring Settings", systemImage: "gearshape.fill")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Theme.nominal)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 280)
        .padding(20)
        .background(Theme.secondaryBackground)
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
    }
}

/// Zero-GeometryReader capsule progress bar eliminating 0-width first-pass layout flashes inside ScrollView.
private struct SleepProgressBarShape: Shape {
    var fraction: Double

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let clamped = max(0.0, min(1.0, fraction))
        guard clamped > 0, rect.width > 0 else { return Path() }
        let fillWidth = min(rect.width, max(rect.height, rect.width * CGFloat(clamped)))
        let fillRect = CGRect(x: rect.minX, y: rect.minY, width: fillWidth, height: rect.height)
        return Capsule().path(in: fillRect)
    }
}
