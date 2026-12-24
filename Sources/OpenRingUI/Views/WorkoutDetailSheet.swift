import SwiftUI
import Charts
import OpenRingCore
import OpenRingStorage

/// Detailed historical workout sheet showing full HR curve, 5-zone breakdown with BPM ranges, and delete control (`v0.8`).
public struct WorkoutDetailSheet: View {
    public let session: WorkoutSessionRecord
    public let samples: [WorkoutHRSampleRecord]
    public let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showingDeleteConfirm: Bool = false

    public init(
        session: WorkoutSessionRecord,
        samples: [WorkoutHRSampleRecord],
        onDelete: @escaping () -> Void
    ) {
        self.session = session
        self.samples = samples
        self.onDelete = onDelete
    }

    private var timeRangeText: String {
        let start = Date(timeIntervalSince1970: Double(session.startTime) / 1000.0)
        let startStr = start.formatted(date: .abbreviated, time: .shortened)
        if let endMs = session.endTime {
            let end = Date(timeIntervalSince1970: Double(endMs) / 1000.0)
            return "\(startStr) – \(end.formatted(date: .omitted, time: .shortened))"
        }
        return startStr
    }

    private var dominantZoneColor: Color {
        if let dom = session.zoneBreakdown.dominantZone {
            return Theme.hrZoneColor(forZoneNumber: dom)
        }
        return Theme.nominal
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    // Header Card
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: session.activityType.sfSymbol)
                                .font(.title2)
                                .foregroundColor(dominantZoneColor)
                                .frame(width: 40, height: 40)
                                .background(dominantZoneColor.opacity(0.14))
                                .clipShape(Circle())

                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.activityType.displayName)
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                Text(timeRangeText)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Text(WorkoutViewModel.formatShortDuration(session.activeDurationSeconds))
                                .font(.subheadline)
                                .fontWeight(.bold)
                                .monospacedDigit()
                                .foregroundColor(.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Theme.tertiaryBackground)
                                .clipShape(Capsule())
                        }

                        // 2x2 Summary Metrics
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            detailTile(title: "Avg HR", value: session.averageHeartRate > 0 ? "\(Int(round(session.averageHeartRate))) bpm" : "--")
                            detailTile(title: "Max HR", value: session.maxHeartRate > 0 ? "\(session.maxHeartRate) bpm" : "--")
                            detailTile(title: "Min HR", value: session.minHeartRate > 0 ? "\(session.minHeartRate) bpm" : "--")
                            detailTile(title: "Active Burn", value: "\(Int(round(session.estimatedCalories))) kcal")
                        }
                    }
                    .padding(16)
                    .background(Theme.secondaryBackground)
                    .cornerRadius(16)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Theme.cardBorder, lineWidth: 1)
                    )

                    // Full Session HR Curve
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Heart Rate Timeline")
                                .font(.headline)
                                .foregroundColor(.primary)
                            Spacer()
                            Text("\(samples.count) samples")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }

                        if samples.count >= 2 {
                            Chart(samples) { sample in
                                let sampleDate = Date(timeIntervalSince1970: Double(sample.timestampMs) / 1000.0)
                                LineMark(
                                    x: .value("Time", sampleDate),
                                    y: .value("BPM", sample.heartRateBpm)
                                )
                                .foregroundStyle(dominantZoneColor)
                                .interpolationMethod(.monotone)

                                AreaMark(
                                    x: .value("Time", sampleDate),
                                    y: .value("BPM", sample.heartRateBpm)
                                )
                                .foregroundStyle(dominantZoneColor.opacity(0.14))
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
                            .frame(height: 165)
                        } else {
                            Text("Not enough heart rate points to plot a curve for this session.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 90)
                        }
                    }
                    .padding(16)
                    .background(Theme.secondaryBackground)
                    .cornerRadius(16)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Theme.cardBorder, lineWidth: 1)
                    )

                    // 5-Zone Breakdown Card
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Heart Rate Zones")
                                .font(.headline)
                                .foregroundColor(.primary)
                            Spacer()
                            Text("Max HR: \(session.maxHrUsed) bpm")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }

                        WorkoutStackedZoneBar(breakdown: session.zoneBreakdown)
                            .frame(height: 10)

                        VStack(spacing: 10) {
                            ForEach(HeartRateZone.allCases, id: \.rawValue) { zone in
                                zoneBreakdownRow(for: zone)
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

                    // Delete Workout Button
                    Button(role: .destructive) {
                        showingDeleteConfirm = true
                    } label: {
                        Label("Delete Workout", systemImage: "trash")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Theme.critical.opacity(0.12))
                            .foregroundColor(Theme.critical)
                            .cornerRadius(12)
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Workout Details")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Delete Workout?", isPresented: $showingDeleteConfirm, titleVisibility: .visible) {
                Button("Delete Permanently", role: .destructive) {
                    onDelete()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes the workout and all \(samples.count) recorded heart rate samples from local SQLite storage.")
            }
        }
    }

    private func detailTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.subheadline)
                .fontWeight(.bold)
                .monospacedDigit()
                .foregroundColor(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.tertiaryBackground)
        .cornerRadius(10)
    }

    private func zoneBreakdownRow(for zone: HeartRateZone) -> some View {
        let secs = session.zoneBreakdown.seconds(forZone: zone.rawValue)
        let frac = session.zoneBreakdown.fraction(forZone: zone.rawValue)
        let pct = Int(round(frac * 100.0))
        let color = Theme.hrZoneColor(for: zone)
        let range = zone.bpmRange(maxHeartRate: session.maxHrUsed)

        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text("\(zone.shortLabel) · \(zone.displayName)")
                    .font(.subheadline)
                    .foregroundColor(.primary)
                Text("\(range.lowerBound)–\(range.upperBound) bpm")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                Spacer()
                Text(WorkoutViewModel.formatShortDuration(secs))
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .foregroundColor(.primary)
                Text("\(pct)%")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundColor(color)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.14))
                    .clipShape(Capsule())
                    .fixedSize()
            }

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(color.opacity(0.18))
                WorkoutZoneBarShape(fraction: frac)
                    .fill(color)
            }
            .frame(height: 6)
        }
    }
}

private struct WorkoutZoneBarShape: Shape {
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
