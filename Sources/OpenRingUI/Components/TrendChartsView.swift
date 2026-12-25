import SwiftUI
import Charts
import OpenRingCore
import OpenRingStorage

/// Multi-day rolling biometric trend charts (7d / 14d / 30d) powered by Swift Charts.
public struct TrendChartsView: View {
    public let evaluations: [DailyEvaluationRecord]
    @Binding public var selectedRange: TrendRange
    public let temperatureUnit: TemperatureUnit
    public let activitySummaries: [DailyActivitySummary]
    public let stressSummaries: [DaytimeStressSummary]
    public let onRangeChanged: ((TrendRange) -> Void)?

    public init(
        evaluations: [DailyEvaluationRecord],
        selectedRange: Binding<TrendRange>,
        temperatureUnit: TemperatureUnit = .fahrenheit,
        activitySummaries: [DailyActivitySummary] = [],
        stressSummaries: [DaytimeStressSummary] = [],
        onRangeChanged: ((TrendRange) -> Void)? = nil
    ) {
        self.evaluations = evaluations
        self._selectedRange = selectedRange
        self.temperatureUnit = temperatureUnit
        self.activitySummaries = activitySummaries
        self.stressSummaries = stressSummaries
        self.onRangeChanged = onRangeChanged
    }

    private struct TrendPoint: Identifiable {
        let id: String
        let date: Date
        let dateString: String
        let readinessScore: Int
        let sleepScore: Int
        let rhrBaseline: Double
        let hrvBaseline: Double
        let temperatureBaseline: Double?
    }

    private var allPoints: [TrendPoint] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return evaluations.compactMap { eval in
            guard let date = formatter.date(from: eval.evaluationDate) else { return nil }
            return TrendPoint(
                id: eval.evaluationDate,
                date: date,
                dateString: eval.evaluationDate,
                readinessScore: eval.readinessScore,
                sleepScore: eval.sleepScore,
                rhrBaseline: eval.rhrBaseline,
                hrvBaseline: eval.hrvBaseline,
                temperatureBaseline: eval.temperatureBaseline
            )
        }
        .sorted { $0.date < $1.date }
    }

    private struct ActivityTrendPoint: Identifiable {
        let id: String
        let date: Date
        let totalSteps: Int
        let stepGoal: Int
    }

    private var allActivityPoints: [ActivityTrendPoint] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return activitySummaries.compactMap { summary in
            guard let date = formatter.date(from: summary.dateString) else { return nil }
            return ActivityTrendPoint(
                id: summary.dateString,
                date: date,
                totalSteps: summary.totalSteps,
                stepGoal: summary.stepGoal
            )
        }
        .sorted { $0.date < $1.date }
    }

    private struct StressTrendPoint: Identifiable {
        let id: String
        let date: Date
        let restoredMinutes: Int
        let stressedMinutes: Int
    }

    private var allStressPoints: [StressTrendPoint] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return stressSummaries.compactMap { summary in
            guard summary.validBucketCount > 0,
                  let date = formatter.date(from: summary.dateString) else { return nil }
            return StressTrendPoint(
                id: summary.dateString,
                date: date,
                restoredMinutes: summary.restoredMinutes,
                stressedMinutes: summary.stressedMinutes
            )
        }
        .sorted { $0.date < $1.date }
    }

    private var windowEndDate: Date {
        let candidates = [allPoints.last?.date, allActivityPoints.last?.date, allStressPoints.last?.date].compactMap { $0 }
        return candidates.max() ?? Date()
    }

    private var windowDomain: ClosedRange<Date> {
        selectedRange.dateDomain(endingAt: windowEndDate)
    }

    /// Extends the upper bound by 1 day so `unit: .day` marks (both line/point and bar marks)
    /// for the latest day sit completely inside the plot area without crowding trailing Y-axis labels,
    /// keeping exact vertical day-for-day alignment across all 4 trend charts.
    private var paddedWindowDomain: ClosedRange<Date> {
        let domain = windowDomain
        let extendedUpper = Calendar.current.date(byAdding: .day, value: 1, to: domain.upperBound) ?? domain.upperBound
        return domain.lowerBound...extendedUpper
    }

    private var visiblePoints: [TrendPoint] {
        let domain = windowDomain
        return allPoints.filter { $0.date >= domain.lowerBound && $0.date <= domain.upperBound }
    }

    private var visibleActivityPoints: [ActivityTrendPoint] {
        let domain = windowDomain
        return allActivityPoints.filter { $0.date >= domain.lowerBound && $0.date <= domain.upperBound }
    }

    private var visibleStressPoints: [StressTrendPoint] {
        let domain = windowDomain
        return allStressPoints.filter { $0.date >= domain.lowerBound && $0.date <= domain.upperBound }
    }

    private var activeStepGoal: Int {
        visibleActivityPoints.last?.stepGoal ?? activitySummaries.last?.stepGoal ?? DailyStepGoalPreference.current
    }

    private var temperaturePoints: [(date: Date, deltaDisplay: Double)] {
        let validTemps = visiblePoints.compactMap(\.temperatureBaseline)
        guard let anchor = validTemps.first else { return [] }
        return visiblePoints.compactMap { point in
            guard let temp = point.temperatureBaseline else { return nil }
            return (date: point.date, deltaDisplay: temperatureUnit.convertDelta(temp - anchor))
        }
    }

    private var rangeSubtitle: String {
        let count = visiblePoints.count
        return "\(selectedRange.windowTitle) · \(count) recorded"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Label("Multi-Day Trends", systemImage: "chart.xyaxis.line")
                        .font(.headline)
                        .foregroundColor(.primary)

                    Text(rangeSubtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Picker("Trend Window", selection: $selectedRange) {
                    ForEach(TrendRange.allCases) { range in
                        Text(range.label).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 148)
                .onChange(of: selectedRange) { _, newValue in
                    onRangeChanged?(newValue)
                }
            }

            if visiblePoints.isEmpty {
                Text("No evaluations recorded in the \(selectedRange.windowTitle.lowercased()).")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                scoresTrendSection
                Divider().background(Theme.cardBorder)
                autonomicBaselineTrendSection
                if !temperaturePoints.isEmpty {
                    Divider().background(Theme.cardBorder)
                    temperatureTrendSection
                }
                if !visibleActivityPoints.isEmpty {
                    Divider().background(Theme.cardBorder)
                    dailyStepsTrendSection
                }
                if !visibleStressPoints.isEmpty {
                    Divider().background(Theme.cardBorder)
                    daytimeStressTrendSection
                }
            }
        }
        .animation(.easeInOut(duration: 0.22), value: selectedRange)
        .padding(16)
        .background(Theme.secondaryBackground)
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
    }

    // MARK: - Sub-Charts

    private var scoresTrendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Readiness & Sleep")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                Spacer()
                legendPill(title: "Readiness", color: Theme.optimal)
                legendPill(title: "Sleep", color: Theme.deepSleep)
            }

            Chart {
                ForEach(visiblePoints) { pt in
                    if visiblePoints.count >= 2 {
                        LineMark(
                            x: .value("Date", pt.date, unit: .day),
                            y: .value("Score", pt.readinessScore),
                            series: .value("Metric", "Readiness")
                        )
                        .foregroundStyle(Theme.optimal)
                        .interpolationMethod(.monotone)
                    }

                    PointMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Score", pt.readinessScore)
                    )
                    .foregroundStyle(Theme.optimal)
                    .symbolSize(30)

                    if visiblePoints.count >= 2 {
                        LineMark(
                            x: .value("Date", pt.date, unit: .day),
                            y: .value("Score", pt.sleepScore),
                            series: .value("Metric", "Sleep")
                        )
                        .foregroundStyle(Theme.deepSleep)
                        .interpolationMethod(.monotone)
                    }

                    PointMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Score", pt.sleepScore)
                    )
                    .foregroundStyle(Theme.deepSleep)
                    .symbolSize(30)
                }
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: paddedWindowDomain)
            .chartPlotStyle { plotArea in
                plotArea.clipped()
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 25, 50, 75, 100]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let score = value.as(Int.self) {
                            Text("\(score)")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: selectedRange.xAxisStrideDays)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(date, format: .dateTime.month(.abbreviated).day())
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .frame(height: 130)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Readiness and sleep score \(selectedRange.label) trend")
            .accessibilityValue(scoresAccessibilitySummary)
        }
    }

    private var autonomicBaselineTrendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("14d Baselines (RHR & HRV)")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                Spacer()
                legendPill(title: "RHR (bpm)", color: Theme.critical)
                legendPill(title: "HRV (ms)", color: Theme.nominal)
            }

            Chart {
                ForEach(visiblePoints) { pt in
                    if visiblePoints.count >= 2 {
                        LineMark(
                            x: .value("Date", pt.date, unit: .day),
                            y: .value("Value", pt.rhrBaseline),
                            series: .value("Metric", "RHR")
                        )
                        .foregroundStyle(Theme.critical)
                        .interpolationMethod(.monotone)

                        LineMark(
                            x: .value("Date", pt.date, unit: .day),
                            y: .value("Value", pt.hrvBaseline),
                            series: .value("Metric", "HRV")
                        )
                        .foregroundStyle(Theme.nominal)
                        .interpolationMethod(.monotone)
                    }

                    PointMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Value", pt.rhrBaseline)
                    )
                    .foregroundStyle(Theme.critical)
                    .symbolSize(26)

                    PointMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Value", pt.hrvBaseline)
                    )
                    .foregroundStyle(Theme.nominal)
                    .symbolSize(26)
                }
            }
            .chartXScale(domain: paddedWindowDomain)
            .chartPlotStyle { plotArea in
                plotArea.clipped()
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let metric = value.as(Double.self) {
                            Text("\(Int(round(metric)))")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: selectedRange.xAxisStrideDays)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(date, format: .dateTime.month(.abbreviated).day())
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .frame(height: 115)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Resting heart rate and HRV 14-day baseline trend")
            .accessibilityValue(baselinesAccessibilitySummary)
        }
    }

    private var temperatureTrendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Temperature Offset Trend")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                Spacer()
                legendPill(title: "\(temperatureUnit.symbol) Offset", color: Theme.strain)
            }

            Chart {
                RuleMark(y: .value("Zero", 0.0))
                    .foregroundStyle(Color.secondary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                ForEach(Array(temperaturePoints.enumerated()), id: \.offset) { _, pt in
                    if temperaturePoints.count >= 2 {
                        LineMark(
                            x: .value("Date", pt.date, unit: .day),
                            y: .value("Offset", pt.deltaDisplay)
                        )
                        .foregroundStyle(Theme.strain)
                        .interpolationMethod(.monotone)
                    }

                    PointMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Offset", pt.deltaDisplay)
                    )
                    .foregroundStyle(Theme.strain)
                    .symbolSize(26)
                }
            }
            .chartXScale(domain: paddedWindowDomain)
            .chartPlotStyle { plotArea in
                plotArea.clipped()
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let delta = value.as(Double.self) {
                            Text(abs(delta) < 0.05 ? "0.0" : String(format: "%+.1f", delta))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: selectedRange.xAxisStrideDays)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(date, format: .dateTime.month(.abbreviated).day())
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .frame(height: 100)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Temperature offset \(selectedRange.label) trend")
            .accessibilityValue("\(temperaturePoints.count) days of temperature baseline data")
        }
    }

    private var dailyStepsTrendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Daily Steps")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                Spacer()
                legendPill(title: "Goal \(DailyStepGoalPreference.formattedGoal(activeStepGoal))", color: Theme.optimal)
            }

            Chart {
                if activeStepGoal > 0 {
                    RuleMark(y: .value("Goal", activeStepGoal))
                        .foregroundStyle(Color.secondary.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }

                ForEach(visibleActivityPoints) { pt in
                    BarMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Steps", pt.totalSteps)
                    )
                    .foregroundStyle(pt.totalSteps >= pt.stepGoal && pt.stepGoal > 0 ? Theme.optimal : Theme.nominal)
                    .cornerRadius(3)
                }
            }
            .chartXScale(domain: paddedWindowDomain)
            .chartPlotStyle { plotArea in
                plotArea.clipped()
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let steps = value.as(Int.self) {
                            Text(Self.compactStepAxisLabel(steps))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: selectedRange.xAxisStrideDays)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(date, format: .dateTime.month(.abbreviated).day())
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .frame(height: 110)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Daily steps \(selectedRange.label) trend")
            .accessibilityValue(stepsAccessibilitySummary)
        }
    }

    private var daytimeStressTrendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Daytime Stress")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                Spacer()
                legendPill(title: "Restored", color: Theme.optimal)
                legendPill(title: "Stressed", color: Theme.critical)
            }

            Chart {
                ForEach(visibleStressPoints) { pt in
                    BarMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Minutes", pt.restoredMinutes)
                    )
                    .foregroundStyle(Theme.optimal)
                    .position(by: .value("State", "Restored"))
                    .cornerRadius(3)

                    BarMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Minutes", pt.stressedMinutes)
                    )
                    .foregroundStyle(Theme.critical)
                    .position(by: .value("State", "Stressed"))
                    .cornerRadius(3)
                }
            }
            .chartXScale(domain: paddedWindowDomain)
            .chartPlotStyle { plotArea in
                plotArea.clipped()
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let mins = value.as(Int.self) {
                            Text("\(mins)m")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: selectedRange.xAxisStrideDays)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(date, format: .dateTime.month(.abbreviated).day())
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .frame(height: 110)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Daytime stress \(selectedRange.label) trend")
            .accessibilityValue(stressAccessibilitySummary)
        }
    }

    private static func compactStepAxisLabel(_ steps: Int) -> String {
        if steps >= 1000 {
            if steps % 1000 == 0 {
                return "\(steps / 1000)k"
            }
            return String(format: "%.1fk", Double(steps) / 1000.0)
        }
        return "\(steps)"
    }

    private func legendPill(title: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private var scoresAccessibilitySummary: String {
        guard let latest = visiblePoints.last else { return "No trend points" }
        return "\(selectedRange.windowTitle), \(visiblePoints.count) days shown. Latest readiness \(latest.readinessScore), sleep \(latest.sleepScore)."
    }

    private var baselinesAccessibilitySummary: String {
        guard let latest = visiblePoints.last else { return "No baseline points" }
        return "Latest 14-day resting heart rate baseline \(Int(round(latest.rhrBaseline))) bpm, HRV baseline \(Int(round(latest.hrvBaseline))) milliseconds."
    }

    private var stepsAccessibilitySummary: String {
        guard let latest = visibleActivityPoints.last else { return "No step trend points" }
        return "\(visibleActivityPoints.count) days of step counts shown. Latest day \(DailyStepGoalPreference.formattedGoal(latest.totalSteps)) steps against a \(DailyStepGoalPreference.formattedGoal(activeStepGoal)) step goal."
    }

    private var stressAccessibilitySummary: String {
        guard let latest = visibleStressPoints.last else { return "No daytime stress trend points" }
        return "\(visibleStressPoints.count) days of daytime stress shown. Latest day \(latest.restoredMinutes) minutes restored and \(latest.stressedMinutes) minutes stressed."
    }
}
