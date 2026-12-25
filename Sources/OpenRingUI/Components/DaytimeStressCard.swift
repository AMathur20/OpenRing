import SwiftUI
import Charts
import OpenRingCore

/// Stillness-gated daytime autonomic stress card with 4-state breakdown and 15-minute intraday timeline (`v0.9`, `DEC-005` non-diagnostic).
public struct DaytimeStressCard: View {
    public let summary: DaytimeStressSummary
    public let isToday: Bool

    public init(summary: DaytimeStressSummary, isToday: Bool = false) {
        self.summary = summary
        self.isToday = isToday
    }

    private struct ChartSegmentPoint: Identifiable {
        let id: String
        let segmentId: Int
        let date: Date
        let stressIndex: Double
        let state: DaytimeStressState
    }

    /// Splits contiguous 15-minute calm buckets into separate line series so active workouts
    /// and high-motion windows render as honest visual gaps instead of bridged lines.
    private var chartPoints: [ChartSegmentPoint] {
        let sorted = summary.buckets.sorted { $0.bucketStartMs < $1.bucketStartMs }
        var points: [ChartSegmentPoint] = []
        points.reserveCapacity(sorted.count)
        var segmentId = 0
        var previousStartMs: Int64? = nil

        for bucket in sorted {
            if let prev = previousStartMs, (bucket.bucketStartMs - prev) > 1_800_000 {
                segmentId += 1
            }
            let date = Date(timeIntervalSince1970: Double(bucket.bucketStartMs) / 1000.0)
            points.append(
                ChartSegmentPoint(
                    id: "\(segmentId)_\(bucket.bucketStartMs)",
                    segmentId: segmentId,
                    date: date,
                    stressIndex: bucket.stressIndex,
                    state: bucket.state
                )
            )
            previousStartMs = bucket.bucketStartMs
        }
        return points
    }

    private var badgeState: DaytimeStressState? {
        summary.latestState ?? summary.dominantState
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header: Title + Dominant/Current State Pill + Date
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.subheadline)
                        .foregroundColor(badgeState.map { Theme.daytimeStressColor(for: $0) } ?? Theme.nominal)
                    Text("Daytime Stress")
                        .font(.headline)
                        .foregroundColor(.primary)
                }

                Spacer(minLength: 4)

                if let state = badgeState {
                    let color = Theme.daytimeStressColor(for: state)
                    Text(state.displayName)
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(color.opacity(0.14))
                        .clipShape(Capsule())
                        .fixedSize()
                } else {
                    Text(summary.dateString)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            if summary.validBucketCount == 0 {
                HStack(spacing: 10) {
                    Image(systemName: "clock.badge.checkmark")
                        .font(.title3)
                        .foregroundColor(.secondary)
                    Text(isToday
                         ? "Collecting stillness-gated daytime HR & HRV samples…"
                         : "Not enough stillness-gated daytime samples recorded for this day.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            } else {
                // Zero-GeometryReader 4-Color Stacked Bar + Minutes Legend
                VStack(alignment: .leading, spacing: 8) {
                    DaytimeStressStackedBar(summary: summary)
                        .frame(height: 10)

                    HStack(spacing: 6) {
                        stateLegendItem(state: .restored, minutes: summary.restoredMinutes)
                        stateLegendItem(state: .relaxed, minutes: summary.relaxedMinutes)
                        stateLegendItem(state: .engaged, minutes: summary.engagedMinutes)
                        stateLegendItem(state: .stressed, minutes: summary.stressedMinutes)
                    }
                }

                // Intraday 15-Minute Curve (Workouts & High-Motion Excluded as Honest Gaps)
                if !chartPoints.isEmpty {
                    Chart {
                        RuleMark(y: .value("Relaxed", 30))
                            .foregroundStyle(Color.secondary.opacity(0.16))
                            .lineStyle(StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        RuleMark(y: .value("Engaged", 50))
                            .foregroundStyle(Color.secondary.opacity(0.16))
                            .lineStyle(StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        RuleMark(y: .value("Stressed", 72))
                            .foregroundStyle(Color.secondary.opacity(0.16))
                            .lineStyle(StrokeStyle(lineWidth: 0.5, dash: [3, 3]))

                        ForEach(chartPoints) { pt in
                            LineMark(
                                x: .value("Time", pt.date),
                                y: .value("Load", pt.stressIndex),
                                series: .value("Segment", pt.segmentId)
                            )
                            .foregroundStyle(Theme.nominal.opacity(0.65))
                            .interpolationMethod(.monotone)

                            PointMark(
                                x: .value("Time", pt.date),
                                y: .value("Load", pt.stressIndex)
                            )
                            .foregroundStyle(Theme.daytimeStressColor(for: pt.state))
                            .symbolSize(26)
                        }
                    }
                    .chartYScale(domain: 0...100)
                    .chartPlotStyle { plotArea in
                        plotArea.clipped()
                    }
                    .chartYAxis {
                        AxisMarks(position: .trailing, values: [15, 40, 61, 86]) { value in
                            AxisValueLabel {
                                if let val = value.as(Int.self) {
                                    Text(Self.tierAxisLabel(for: val))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { value in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                                .foregroundStyle(Color.secondary.opacity(0.15))
                            AxisValueLabel {
                                if let date = value.as(Date.self) {
                                    Text(date, format: .dateTime.hour())
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    .frame(height: 115)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Intraday daytime stress timeline")
                    .accessibilityValue(accessibilitySummary)
                }

                // Non-Diagnostic Stillness-Gated Wellness Footer (DEC-005)
                Text("Stillness-gated autonomic trend — excludes workouts & high motion.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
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
        .accessibilityLabel("Daytime Stress")
        .accessibilityValue(accessibilitySummary)
    }

    private func stateLegendItem(state: DaytimeStressState, minutes: Int) -> some View {
        let color = Theme.daytimeStressColor(for: state)
        return VStack(spacing: 2) {
            HStack(spacing: 3) {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
                Text(state.displayName)
                    .font(.caption2)
                    .fontWeight(.medium)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text("\(minutes)m")
                .font(.caption2)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundColor(.primary)
        }
        .frame(maxWidth: .infinity)
    }

    private static func tierAxisLabel(for value: Int) -> String {
        switch value {
        case ..<30: return "Restored"
        case 30..<50: return "Relaxed"
        case 50..<72: return "Engaged"
        default: return "Stressed"
        }
    }

    private var accessibilitySummary: String {
        guard summary.validBucketCount > 0 else {
            return "No stillness-gated daytime stress buckets recorded."
        }
        return "Restored \(summary.restoredMinutes) minutes, Relaxed \(summary.relaxedMinutes) minutes, Engaged \(summary.engagedMinutes) minutes, Stressed \(summary.stressedMinutes) minutes."
    }
}

/// Zero-GeometryReader proportional 4-state daytime stress bar using Canvas.
private struct DaytimeStressStackedBar: View {
    let summary: DaytimeStressSummary

    var body: some View {
        ZStack {
            Capsule()
                .fill(Theme.tertiaryBackground)

            if summary.totalTrackedMinutes > 0 {
                Canvas { context, size in
                    let total = Double(summary.totalTrackedMinutes)
                    guard total > 0, size.width > 0 else { return }
                    let slices: [(DaytimeStressState, Int)] = [
                        (.restored, summary.restoredMinutes),
                        (.relaxed, summary.relaxedMinutes),
                        (.engaged, summary.engagedMinutes),
                        (.stressed, summary.stressedMinutes)
                    ]
                    var cursorX: CGFloat = 0
                    for (state, mins) in slices where mins > 0 {
                        let width = size.width * CGFloat(Double(mins) / total)
                        let rect = CGRect(x: cursorX, y: 0, width: width, height: size.height)
                        context.fill(Path(rect), with: .color(Theme.daytimeStressColor(for: state)))
                        cursorX += width
                    }
                }
                .clipShape(Capsule())
            }
        }
    }
}
