import SwiftUI
import OpenRingCore

/// Overnight Blood Oxygen (SpO2) and Breathing Regularity wellness card for Tab 2 (`v0.9`, `DEC-005` non-diagnostic).
public struct OvernightSpO2Card: View {
    public let averageSpO2: Double?
    public let lowestSpO2: Double?
    public let highestSpO2: Double?
    public let sampleCount: Int
    public let regularityTier: BreathingRegularityTier?
    private let onNavigateToSettings: (() -> Void)?

    public init(
        averageSpO2: Double?,
        lowestSpO2: Double? = nil,
        highestSpO2: Double? = nil,
        sampleCount: Int = 0,
        regularityTier: BreathingRegularityTier? = nil,
        onNavigateToSettings: (() -> Void)? = nil
    ) {
        self.averageSpO2 = averageSpO2
        self.lowestSpO2 = lowestSpO2
        self.highestSpO2 = highestSpO2
        self.sampleCount = sampleCount
        self.regularityTier = regularityTier
        self.onNavigateToSettings = onNavigateToSettings
    }

    private var rangeText: String {
        guard let low = lowestSpO2 else { return "--" }
        let lowInt = Int(round(low))
        if let high = highestSpO2 {
            let highInt = Int(round(high))
            return "\(lowInt)–\(highInt)%"
        }
        return "Min \(lowInt)%"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let avg = averageSpO2 {
                let tier = regularityTier ?? .optimal
                let tierColor = Theme.breathingRegularityColor(for: tier)

                // Header: Title + Non-Diagnostic Breathing Regularity Pill
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "lungs.fill")
                            .font(.subheadline)
                            .foregroundColor(Theme.nominal)
                        Text("Blood Oxygen (SpO2)")
                            .font(.headline)
                            .foregroundColor(.primary)
                    }

                    Spacer(minLength: 4)

                    Text(tier.displayName)
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(tierColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(tierColor.opacity(0.14))
                        .clipShape(Capsule())
                        .fixedSize()
                }

                // Hero Average % + 90–100% Scale Bar
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(String(format: "%.1f%%", avg))
                            .font(.system(.title, design: .rounded))
                            .fontWeight(.bold)
                            .monospacedDigit()
                            .foregroundColor(.primary)

                        Text("overnight average")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Spacer()
                    }

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(tierColor.opacity(0.18))
                        SpO2ScaleBarShape(spo2Percent: avg)
                            .fill(tierColor)
                    }
                    .frame(height: 8)

                    HStack {
                        Text("90%")
                        Spacer()
                        Text("95%")
                        Spacer()
                        Text("100%")
                    }
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                }

                // 3-Tile Summary Strip
                HStack(spacing: 10) {
                    metricTile(title: "Range", value: rangeText)
                    metricTile(title: "Readings", value: "\(sampleCount)")
                    metricTile(title: "Regularity", value: tier.displayName)
                }

                // Mandatory Non-Diagnostic Wellness Disclaimer (DEC-005)
                Text("General wellness estimate — not for medical use.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            } else {
                // Honest Compact Empty State
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "lungs")
                        .font(.title3)
                        .foregroundColor(.secondary)
                        .frame(width: 32)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("No Overnight SpO2 Recorded")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(.primary)
                        Text("Blood Oxygen Sensing may be off on your ring or not yet synced for this night.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    if let onNavigateToSettings {
                        Button("Ring Features") {
                            onNavigateToSettings()
                        }
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Theme.nominal.opacity(0.14))
                        .foregroundColor(Theme.nominal)
                        .clipShape(Capsule())
                        .buttonStyle(.plain)
                        .fixedSize()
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Overnight Blood Oxygen")
        .accessibilityValue(accessibilitySummary)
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
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.tertiaryBackground)
        .cornerRadius(10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var accessibilitySummary: String {
        guard let avg = averageSpO2 else {
            return "No overnight SpO2 recorded."
        }
        let tierName = (regularityTier ?? .optimal).displayName
        return String(format: "%.1f percent average, range %@, %d readings, breathing regularity %@.", avg, rangeText, sampleCount, tierName)
    }
}

/// Zero-GeometryReader capsule bar mapping 90%–100% SpO2 onto 0.0–1.0 width.
private struct SpO2ScaleBarShape: Shape {
    var spo2Percent: Double

    var animatableData: Double {
        get { spo2Percent }
        set { spo2Percent = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let normalized = max(0.0, min(1.0, (spo2Percent - 90.0) / 10.0))
        guard normalized > 0, rect.width > 0 else { return Path() }
        let fillWidth = min(rect.width, max(rect.height, rect.width * CGFloat(normalized)))
        let fillRect = CGRect(x: rect.minX, y: rect.minY, width: fillWidth, height: rect.height)
        return Capsule().path(in: fillRect)
    }
}
