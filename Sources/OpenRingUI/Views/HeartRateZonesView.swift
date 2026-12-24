import SwiftUI
import OpenRingCore

/// Settings sub-screen for configuring user Age, Tanaka Max HR estimation, optional Manual Max HR override,
/// and inspecting the 5 standard Heart Rate Zones used for live `0x22` Workout Tracking (`v0.8`).
public struct HeartRateZonesView: View {
    @AppStorage(HeartRateZonePreference.ageDefaultsKey) private var userAgeYears: Int = HeartRateZonePreference.defaultAge
    @AppStorage(HeartRateZonePreference.manualMaxHrOverrideDefaultsKey) private var manualMaxHrOverrideRaw: Int = 0

    public init() {}

    public var body: some View {
        List {
            // Section 1: Age & Max Heart Rate Configuration
            Section {
                HStack(spacing: 12) {
                    Label("Age", systemImage: "calendar")
                        .lineLimit(1)
                    Spacer()
                    Picker("Age", selection: $userAgeYears) {
                        ForEach(HeartRateZonePreference.validAgeRange, id: \.self) { age in
                            Text("\(age) yrs").tag(age)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tanaka Estimated Max HR")
                            .foregroundColor(.primary)
                        Text("208 − 0.7 × age")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Text("\(tanakaMaxHeartRate) bpm")
                        .font(.system(.subheadline, design: .rounded))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }

                Toggle(isOn: manualOverrideToggleBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Manual Max HR Override")
                            .foregroundColor(.primary)
                        Text("Use a tested or lab-measured maximum heart rate")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                if isManualOverrideEnabled {
                    HStack(spacing: 12) {
                        Label("Custom Max HR", systemImage: "heart.fill")
                            .lineLimit(1)
                        Spacer()
                        Picker("Custom Max HR", selection: manualMaxHrPickerBinding) {
                            ForEach(HeartRateZonePreference.validMaxHrRange, id: \.self) { bpm in
                                Text("\(bpm) bpm").tag(bpm)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }
                }

                HStack {
                    Text("Active Max Heart Rate")
                        .fontWeight(.medium)
                    Spacer()
                    HStack(spacing: 6) {
                        Text(isManualOverrideEnabled ? "Manual" : "Tanaka")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundColor(Theme.nominal)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Theme.nominal.opacity(0.14))
                            .clipShape(Capsule())

                        Text("\(effectiveMaxHeartRate) bpm")
                            .font(.system(.subheadline, design: .rounded))
                            .fontWeight(.bold)
                            .monospacedDigit()
                            .foregroundColor(Theme.nominal)
                    }
                }
            } header: {
                Text("Max Heart Rate")
            }

            // Section 2: Standard 5-Zone Breakdown
            Section {
                ForEach(HeartRateZone.allCases, id: \.self) { zone in
                    let zoneColor = Theme.hrZoneColor(for: zone)
                    let range = zone.bpmRange(maxHeartRate: effectiveMaxHeartRate)

                    HStack(spacing: 12) {
                        Text(zone.shortLabel)
                            .font(.system(.caption, design: .rounded))
                            .fontWeight(.bold)
                            .foregroundColor(.white)
                            .frame(width: 30, height: 24)
                            .background(zoneColor)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Zone \(zone.rawValue) · \(zone.displayName)")
                                .font(.subheadline)
                                .fontWeight(.medium)
                                .foregroundColor(.primary)
                            Text("\(zone.percentRangeLabel) of Max HR")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Text("\(range.lowerBound)–\(range.upperBound) bpm")
                            .font(.system(.subheadline, design: .rounded))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundColor(zoneColor)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Five-Zone Heart Rate Ranges")
            } footer: {
                Text("Historical workouts snapshot the Max HR used at workout start, so updating your Age or Manual Max HR applies to future workouts without rewriting past history.")
            }
        }
        .navigationTitle("Heart Rate Zones")
    }

    // MARK: - Helpers

    private var clampedAge: Int {
        min(HeartRateZonePreference.validAgeRange.upperBound, max(HeartRateZonePreference.validAgeRange.lowerBound, userAgeYears))
    }

    private var tanakaMaxHeartRate: Int {
        SignalProcessor.defaultMaxHeartRate(ageYears: clampedAge)
    }

    private var isManualOverrideEnabled: Bool {
        manualMaxHrOverrideRaw > 0
    }

    private var effectiveMaxHeartRate: Int {
        if isManualOverrideEnabled {
            return min(
                HeartRateZonePreference.validMaxHrRange.upperBound,
                max(HeartRateZonePreference.validMaxHrRange.lowerBound, manualMaxHrOverrideRaw)
            )
        }
        return tanakaMaxHeartRate
    }

    private var manualOverrideToggleBinding: Binding<Bool> {
        Binding(
            get: { manualMaxHrOverrideRaw > 0 },
            set: { enabled in
                if enabled {
                    manualMaxHrOverrideRaw = min(
                        HeartRateZonePreference.validMaxHrRange.upperBound,
                        max(HeartRateZonePreference.validMaxHrRange.lowerBound, tanakaMaxHeartRate)
                    )
                } else {
                    manualMaxHrOverrideRaw = 0
                }
            }
        )
    }

    private var manualMaxHrPickerBinding: Binding<Int> {
        Binding(
            get: { effectiveMaxHeartRate },
            set: { newValue in
                manualMaxHrOverrideRaw = min(
                    HeartRateZonePreference.validMaxHrRange.upperBound,
                    max(HeartRateZonePreference.validMaxHrRange.lowerBound, newValue)
                )
            }
        )
    }
}
