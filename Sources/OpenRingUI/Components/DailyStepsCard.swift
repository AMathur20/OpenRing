import SwiftUI
import Charts
import OpenRingStorage

/// Daily steps, goal progress, active metrics, and 24-hour activity distribution card (DEC-022, v0.7).
public struct DailyStepsCard: View {
    public let summary: DailyActivitySummary
    public let distanceUnit: DistanceUnit

    public init(
        summary: DailyActivitySummary,
        distanceUnit: DistanceUnit = .miles
    ) {
        self.summary = summary
        self.distanceUnit = distanceUnit
    }

    private struct HourlyStepPoint: Identifiable {
        let hour: Int
        let steps: Int
        var id: Int { hour }
    }

    private var hourlyPoints: [HourlyStepPoint] {
        (0..<24).map { hour in
            let count = hour < summary.hourlySteps.count ? max(0, summary.hourlySteps[hour]) : 0
            return HourlyStepPoint(hour: hour, steps: count)
        }
    }

    private var isGoalMet: Bool {
        summary.stepGoal > 0 && summary.totalSteps >= summary.stepGoal
    }

    private var accentColor: Color {
        isGoalMet ? Theme.optimal : Theme.nominal
    }

    private var sourceColor: Color {
        summary.usesActivityMetPackets ? Theme.optimal : Theme.strain
    }

    private var sourceTitle: String {
        summary.usesActivityMetPackets ? "Ring Activity" : "Motion Est."
    }

    private var sourceIcon: String {
        summary.usesActivityMetPackets ? "checkmark.seal.fill" : "waveform.path"
    }

    private var goalPercent: Int {
        Int(round(summary.goalProgress * 100.0))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header: Title + Honest Source Pill
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "figure.walk")
                        .font(.subheadline)
                        .foregroundColor(Theme.nominal)
                    Text("Daily Steps")
                        .font(.headline)
                        .foregroundColor(.primary)
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Image(systemName: sourceIcon)
                        .font(.caption2)
                    Text(sourceTitle)
                        .font(.caption2)
                        .fontWeight(.semibold)
                }
                .foregroundColor(sourceColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(sourceColor.opacity(0.14))
                .clipShape(Capsule())
                .fixedSize()
            }

            // Hero Step Total + Goal Progress Bar
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(DailyStepGoalPreference.formattedGoal(summary.totalSteps))
                        .font(.system(.title, design: .rounded))
                        .fontWeight(.bold)
                        .monospacedDigit()
                        .foregroundColor(.primary)

                    Text("of \(DailyStepGoalPreference.formattedGoal(summary.stepGoal)) goal")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Spacer(minLength: 4)

                    Text("\(goalPercent)%")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundColor(accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(accentColor.opacity(0.14))
                        .clipShape(Capsule())
                        .fixedSize()
                }

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(accentColor.opacity(0.18))
                    StepsProgressBarShape(fraction: summary.goalProgress)
                        .fill(accentColor)
                }
                .frame(height: 8)
            }

            // 3-Column Metrics Strip
            HStack(spacing: 10) {
                metricTile(
                    title: "Distance",
                    value: distanceUnit.formatDistance(meters: summary.estimatedDistanceMeters)
                )
                metricTile(
                    title: "Active",
                    value: "\(summary.totalActiveMinutes) min"
                )
                metricTile(
                    title: "Active Burn",
                    value: "\(Int(round(summary.activeCalories))) kcal"
                )
            }

            // Compact 24-Hour Steps Distribution Chart
            Chart(hourlyPoints) { point in
                BarMark(
                    x: .value("Hour", point.hour),
                    y: .value("Steps", point.steps)
                )
                .foregroundStyle(accentColor)
                .cornerRadius(2)
            }
            .chartXScale(domain: -0.5...23.5)
            .chartXAxis {
                AxisMarks(values: [0, 6, 12, 18]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let hour = value.as(Int.self) {
                            Text(Self.hourLabel(for: hour))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let steps = value.as(Int.self) {
                            Text(steps >= 1000 ? String(format: "%.1fk", Double(steps) / 1000.0) : "\(steps)")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .frame(height: 88)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Hourly steps distribution")
            .accessibilityValue(hourlyChartAccessibilitySummary)

            // Intensity Breakdown Footer
            if summary.totalActiveMinutes > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "flame.fill")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text("Low \(summary.lowActivityMinutes)m · Med \(summary.mediumActivityMinutes)m · High \(summary.highActivityMinutes)m")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Daily steps")
        .accessibilityValue(cardAccessibilitySummary)
    }

    private func metricTile(title: String, value: String) -> some View {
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
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.tertiaryBackground)
        .cornerRadius(10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var cardAccessibilitySummary: String {
        "\(DailyStepGoalPreference.formattedGoal(summary.totalSteps)) of \(DailyStepGoalPreference.formattedGoal(summary.stepGoal)) steps, \(goalPercent) percent of goal, \(distanceUnit.formatDistance(meters: summary.estimatedDistanceMeters)), \(summary.totalActiveMinutes) active minutes, \(Int(round(summary.activeCalories))) active kilocalories, source \(sourceTitle)."
    }

    private var hourlyChartAccessibilitySummary: String {
        guard let peak = hourlyPoints.max(by: { $0.steps < $1.steps }), peak.steps > 0 else {
            return "No hourly steps recorded."
        }
        return "Peak hour \(Self.hourSpokenLabel(for: peak.hour)) with \(DailyStepGoalPreference.formattedGoal(peak.steps)) steps."
    }

    private static func hourLabel(for hour: Int) -> String {
        switch hour {
        case 0: return "12A"
        case 6: return "6A"
        case 12: return "12P"
        case 18: return "6P"
        default: return "\(hour)"
        }
    }

    private static func hourSpokenLabel(for hour: Int) -> String {
        switch hour {
        case 0: return "12 AM"
        case 1..<12: return "\(hour) AM"
        case 12: return "12 PM"
        default: return "\(hour - 12) PM"
        }
    }
}

/// Zero-GeometryReader capsule progress bar eliminating 0-width first-pass layout flashes inside ScrollView.
private struct StepsProgressBarShape: Shape {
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
