import SwiftUI
import Charts
import OpenRingStorage

/// Multi-day rolling biometric trend charts (7d / 14d / 30d) powered by Swift Charts.
public struct TrendChartsView: View {
    public let evaluations: [DailyEvaluationRecord]
    @Binding public var selectedRange: TrendRange
    public let temperatureUnit: TemperatureUnit
    public let onRangeChanged: ((TrendRange) -> Void)?

    public init(
        evaluations: [DailyEvaluationRecord],
        selectedRange: Binding<TrendRange>,
        temperatureUnit: TemperatureUnit = .fahrenheit,
        onRangeChanged: ((TrendRange) -> Void)? = nil
    ) {
        self.evaluations = evaluations
        self._selectedRange = selectedRange
        self.temperatureUnit = temperatureUnit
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

    private var points: [TrendPoint] {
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

    private var temperaturePoints: [(date: Date, deltaDisplay: Double)] {
        let validTemps = points.compactMap(\.temperatureBaseline)
        guard let anchor = validTemps.first else { return [] }
        return points.compactMap { point in
            guard let temp = point.temperatureBaseline else { return nil }
            return (date: point.date, deltaDisplay: temperatureUnit.convertDelta(temp - anchor))
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Multi-Day Trends", systemImage: "chart.xyaxis.line")
                    .font(.headline)
                    .foregroundColor(.primary)

                Spacer()

                Picker("Trend Window", selection: $selectedRange) {
                    ForEach(TrendRange.allCases) { range in
                        Text(range.label).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .onChange(of: selectedRange) { _, newValue in
                    onRangeChanged?(newValue)
                }
            }

            if points.count < 2 {
                Text("Sync at least 2 days to view \(selectedRange.label) rolling trends.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                scoresTrendSection
                Divider().background(Theme.cardBorder)
                autonomicBaselineTrendSection
                if temperaturePoints.count >= 2 {
                    Divider().background(Theme.cardBorder)
                    temperatureTrendSection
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
                ForEach(points) { pt in
                    LineMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Score", pt.readinessScore),
                        series: .value("Metric", "Readiness")
                    )
                    .foregroundStyle(Theme.optimal)
                    .interpolationMethod(.catmullRom)

                    PointMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Score", pt.readinessScore)
                    )
                    .foregroundStyle(Theme.optimal)
                    .symbolSize(24)

                    LineMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Score", pt.sleepScore),
                        series: .value("Metric", "Sleep")
                    )
                    .foregroundStyle(Theme.deepSleep)
                    .interpolationMethod(.catmullRom)

                    PointMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Score", pt.sleepScore)
                    )
                    .foregroundStyle(Theme.deepSleep)
                    .symbolSize(24)
                }
            }
            .chartYScale(domain: 0...100)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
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
                ForEach(points) { pt in
                    LineMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Value", pt.rhrBaseline),
                        series: .value("Metric", "RHR")
                    )
                    .foregroundStyle(Theme.critical)
                    .interpolationMethod(.catmullRom)

                    LineMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Value", pt.hrvBaseline),
                        series: .value("Metric", "HRV")
                    )
                    .foregroundStyle(Theme.nominal)
                    .interpolationMethod(.catmullRom)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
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
                    LineMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Offset", pt.deltaDisplay)
                    )
                    .foregroundStyle(Theme.strain)
                    .interpolationMethod(.catmullRom)

                    PointMark(
                        x: .value("Date", pt.date, unit: .day),
                        y: .value("Offset", pt.deltaDisplay)
                    )
                    .foregroundStyle(Theme.strain)
                    .symbolSize(22)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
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
        guard let latest = points.last else { return "No trend points" }
        return "\(points.count) days shown. Latest readiness \(latest.readinessScore), sleep \(latest.sleepScore)."
    }

    private var baselinesAccessibilitySummary: String {
        guard let latest = points.last else { return "No baseline points" }
        return "Latest 14-day resting heart rate baseline \(Int(round(latest.rhrBaseline))) bpm, HRV baseline \(Int(round(latest.hrvBaseline))) milliseconds."
    }
}
