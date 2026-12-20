import SwiftUI

/// Identifies whether overnight sleep architecture came from a firmware burst (`0x5A`/`0x4B`/`0x4E`)
/// or was synthesized on-device from raw Gen 3 overnight sensor streams (`0x5D`/`0x6A`/`0x72`).
public enum OvernightDataSource: String, Equatable, Sendable {
    case ringBurst
    case rawSensors

    public init(sessionId: String) {
        self = sessionId.hasPrefix("heuristic_sleep_") ? .rawSensors : .ringBurst
    }

    public init(isHardwareBurst: Bool) {
        self = isHardwareBurst ? .ringBurst : .rawSensors
    }

    public var title: String {
        switch self {
        case .ringBurst: return "Ring Burst"
        case .rawSensors: return "Raw Sensors"
        }
    }

    public var iconName: String {
        switch self {
        case .ringBurst: return "checkmark.seal.fill"
        case .rawSensors: return "waveform.path.ecg"
        }
    }

    public var sleepDetailSubtitle: String {
        switch self {
        case .ringBurst: return "Firmware 0x5A"
        case .rawSensors: return "Preliminary · awaiting burst"
        }
    }

    public var tintColor: Color {
        switch self {
        case .ringBurst: return Theme.optimal
        case .rawSensors: return Theme.strain
        }
    }
}

/// Compact pill badge indicating whether overnight metrics came from a firmware burst or raw sensors.
public struct OvernightSourceBadge: View {
    public let source: OvernightDataSource
    public let showSleepDetail: Bool

    public init(source: OvernightDataSource, showSleepDetail: Bool = false) {
        self.source = source
        self.showSleepDetail = showSleepDetail
    }

    public var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: source.iconName)
                    .font(.caption2)
                Text(source.title)
                    .font(.caption2)
                    .fontWeight(.semibold)
            }
            .foregroundColor(source.tintColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(source.tintColor.opacity(0.14))
            .clipShape(Capsule())
            .fixedSize()

            if showSleepDetail {
                Text(source.sleepDetailSubtitle)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Overnight data source")
        .accessibilityValue(showSleepDetail ? "\(source.title), \(source.sleepDetailSubtitle)" : source.title)
    }
}
