import SwiftUI

/// Status direction for physiological comparisons against rolling 14-day baselines.
public enum MetricDeltaStatus: Sendable {
    case optimal
    case nominal
    case warning
    
    public var color: Color {
        switch self {
        case .optimal: return Theme.optimal
        case .nominal: return Theme.nominal
        case .warning: return Theme.strain
        }
    }
}

/// Reusable biometric card displaying measured nocturnal values alongside 14-day baseline deltas.
public struct MetricDeltaCard: View {
    public let title: String
    public let iconName: String
    public let valueString: String
    public let baselineString: String
    public let deltaString: String
    public let status: MetricDeltaStatus
    
    public init(
        title: String,
        iconName: String,
        valueString: String,
        baselineString: String,
        deltaString: String,
        status: MetricDeltaStatus = .nominal
    ) {
        self.title = title
        self.iconName = iconName
        self.valueString = valueString
        self.baselineString = baselineString
        self.deltaString = deltaString
        self.status = status
    }
    
    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Icon + Title (single-line, never wraps mid-word)
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(.subheadline)
                    .foregroundColor(status.color)

                Text(title)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            // Row 2: Measured Value
            Text(valueString)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            // Row 3: Status Pill (single-line, zero hyphenation)
            Text(deltaString)
                .font(.caption2)
                .fontWeight(.semibold)
                .foregroundColor(status.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(status.color.opacity(0.12))
                .clipShape(Capsule())

            // Row 4: Baseline Reference
            Text(baselineString)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.secondaryBackground)
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue("\(valueString), \(deltaString), \(baselineString)")
    }
}

