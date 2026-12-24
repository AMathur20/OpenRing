import SwiftUI
import OpenRingCore
import OpenRingStorage

/// Tab 4: Decluttered Settings view (DEC-021, v0.7) with 5 compact top-level sections:
/// My Oura Ring, Edge AI Engine, Preferences, About OpenRing, and Advanced Options.
public struct SettingsView: View {
    @ObservedObject public var viewModel: SettingsViewModel
    @AppStorage(TemperatureUnit.defaultsKey) private var temperatureUnitRaw: String = TemperatureUnit.fahrenheit.rawValue
    @AppStorage(DistanceUnit.defaultsKey) private var distanceUnitRaw: String = DistanceUnit.miles.rawValue
    @AppStorage(DailyStepGoalPreference.defaultsKey) private var dailyStepGoal: Int = DailyStepGoalPreference.defaultGoal
    @AppStorage(HeartRateZonePreference.ageDefaultsKey) private var userAgeYears: Int = HeartRateZonePreference.defaultAge
    @AppStorage(HeartRateZonePreference.manualMaxHrOverrideDefaultsKey) private var manualMaxHrOverrideRaw: Int = 0
    private let observeBLE: Bool

    public init(viewModel: SettingsViewModel, observeBLE: Bool = true) {
        self.viewModel = viewModel
        self.observeBLE = observeBLE
    }

    public var body: some View {
        NavigationStack {
            List {
                // Section 1: My Oura Ring (Compact status entry into RingConnectionView)
                Section("My Oura Ring") {
                    NavigationLink {
                        RingConnectionView(viewModel: viewModel)
                    } label: {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(bleStatusColor)
                                .frame(width: 10, height: 10)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Ring Connection")
                                    .foregroundColor(.primary)
                                Text(compactRingSubtitle)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            if viewModel.isSyncing {
                                ProgressView()
                                    .scaleEffect(0.75)
                            } else if viewModel.isConnected && viewModel.isRingCharging {
                                HStack(spacing: 4) {
                                    Image(systemName: "battery.100.bolt")
                                        .foregroundColor(Theme.optimal)
                                    Text(viewModel.ringBatteryLevel.map { "\($0)% · Charging" } ?? "Charging")
                                        .font(.caption)
                                        .fontWeight(.semibold)
                                        .foregroundColor(Theme.optimal)
                                        .lineLimit(1)
                                }
                                .fixedSize()
                            } else if let battery = viewModel.ringBatteryLevel {
                                HStack(spacing: 4) {
                                    Image(systemName: batteryIconName(for: battery))
                                        .foregroundColor(battery > 20 ? Theme.optimal : Theme.critical)
                                    Text("\(battery)%")
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                // Section 2: Edge AI Engine (NavigationLink into EdgeAIManagerView)
                Section("Edge AI Engine") {
                    NavigationLink {
                        EdgeAIManagerView(viewModel: viewModel)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: viewModel.isSimulatedBackend ? "cpu" : "bolt.circle.fill")
                                .foregroundColor(viewModel.isSimulatedBackend ? Theme.strain : Theme.optimal)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Edge AI Models")
                                    .foregroundColor(.primary)
                                Text(viewModel.compactEdgeAIEngineSummary)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                // Section 3: Preferences
                Section("Preferences") {
                    HStack(spacing: 12) {
                        Label("Temperature Units", systemImage: "thermometer.medium")
                            .lineLimit(1)
                        Spacer()
                        Picker("Temperature Units", selection: $temperatureUnitRaw) {
                            ForEach(TemperatureUnit.allCases, id: \.rawValue) { unit in
                                Text(unit.displayName).tag(unit.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 110)
                    }

                    HStack(spacing: 12) {
                        Label("Distance Units", systemImage: "ruler")
                            .lineLimit(1)
                        Spacer()
                        Picker("Distance Units", selection: $distanceUnitRaw) {
                            ForEach(DistanceUnit.allCases, id: \.rawValue) { unit in
                                Text(unit.displayName).tag(unit.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 110)
                    }

                    HStack(spacing: 12) {
                        Label("Daily Step Goal", systemImage: "figure.walk")
                            .lineLimit(1)
                        Spacer()
                        Picker("Daily Step Goal", selection: $dailyStepGoal) {
                            ForEach(DailyStepGoalPreference.presets, id: \.self) { goal in
                                Text("\(DailyStepGoalPreference.formattedGoal(goal)) steps").tag(goal)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }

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

                    NavigationLink {
                        HeartRateZonesView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "heart.text.square")
                                .foregroundColor(Theme.critical)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Heart Rate Zones")
                                    .foregroundColor(.primary)
                                Text(heartRateZonesSubtitle)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                // Section 4: About OpenRing (Single NavigationLink above Advanced Options)
                Section("About") {
                    NavigationLink {
                        AboutOpenRingView(viewModel: viewModel)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "info.circle.fill")
                                .foregroundColor(Theme.nominal)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("About OpenRing")
                                    .foregroundColor(.primary)
                                Text(viewModel.networkPostureHeadline)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }

                            Spacer()

                            Text(OpenRingVersion.releaseTag)
                                .font(.system(.subheadline, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }

                // Section 5: Advanced Options
                Section("Advanced Options") {
                    NavigationLink {
                        AdvancedSettingsView(viewModel: viewModel)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "wrench.and.screwdriver")
                                .foregroundColor(Theme.nominal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Advanced Options")
                                    .foregroundColor(.primary)
                                Text("Keys, Data Export, Raw Diagnostics, Full Re-Sync & Database")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle("Settings")
            .task {
                if observeBLE {
                    viewModel.startObservingBLE()
                }
                viewModel.startObservingAIStatus()
                await viewModel.refresh()
            }
        }
        .alert("OpenRing", isPresented: $viewModel.showAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.alertMessage ?? "")
        }
    }

    // MARK: - Helpers

    private var heartRateZonesSubtitle: String {
        if manualMaxHrOverrideRaw > 0 {
            let clamped = min(
                HeartRateZonePreference.validMaxHrRange.upperBound,
                max(HeartRateZonePreference.validMaxHrRange.lowerBound, manualMaxHrOverrideRaw)
            )
            return "Max \(clamped) bpm (Manual) · 5 Zones"
        }
        let tanaka = SignalProcessor.defaultMaxHeartRate(ageYears: userAgeYears)
        return "Max \(tanaka) bpm · 5 Zones"
    }

    private var bleStatusColor: Color {
        switch viewModel.bleState {
        case .connected(let authenticated): return authenticated ? Theme.optimal : Theme.strain
        case .connecting, .authenticating, .discoveringServices, .scanning: return Theme.strain
        case .error, .unauthorized, .unsupported, .poweredOff: return Theme.critical
        case .disconnected: return .secondary
        }
    }

    private var compactRingSubtitle: String {
        if viewModel.isSyncing {
            return viewModel.syncProgressText ?? "Syncing..."
        }
        switch viewModel.bleState {
        case .connected(let authenticated):
            let status = authenticated ? "Connected" : "Connected (Unauthenticated)"
            if let name = viewModel.connectedRingName {
                return "\(name) • \(status)"
            }
            return status
        case .connecting: return "Connecting..."
        case .authenticating: return "Authenticating..."
        case .discoveringServices: return "Discovering..."
        case .scanning: return "Scanning..."
        case .poweredOff: return "Bluetooth Off"
        case .unauthorized: return "Bluetooth Unauthorized"
        case .unsupported: return "Bluetooth Unsupported"
        case .error(let msg): return "Error: \(msg)"
        case .disconnected: return "Disconnected"
        }
    }

    private func batteryIconName(for level: Int) -> String {
        switch level {
        case 76...100: return "battery.100"
        case 51...75: return "battery.75"
        case 26...50: return "battery.50"
        default: return "battery.25"
        }
    }
}
