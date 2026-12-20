import SwiftUI
import OpenRingCore
import OpenRingStorage

/// Tab 4: Decluttered Settings view (DEC-021) with calm top-level sections:
/// My Oura Ring (Ring Connection sub-page), Edge AI Engine, Preferences, About OpenRing, and Advanced Options.
public struct SettingsView: View {
    @ObservedObject public var viewModel: SettingsViewModel
    @AppStorage(TemperatureUnit.defaultsKey) private var temperatureUnitRaw: String = TemperatureUnit.fahrenheit.rawValue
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
                }

                // Section 4: About OpenRing
                Section("About OpenRing") {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.title2)
                            .foregroundColor(Theme.nominal)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(viewModel.networkPostureHeadline)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundColor(.primary)
                            Text(viewModel.networkPostureDetail)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)

                    HStack {
                        Text("App Version")
                        Spacer()
                        Text(appVersionString)
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Release Tag")
                        Spacer()
                        Link(destination: OpenRingVersion.githubReleaseURL) {
                            HStack(spacing: 4) {
                                Text(OpenRingVersion.releaseTag)
                                    .font(.system(.subheadline, design: .monospaced))
                                    .fontWeight(.medium)
                                Image(systemName: "arrow.up.right.square")
                                    .font(.caption)
                            }
                            .foregroundColor(Theme.nominal)
                        }
                    }

                    HStack {
                        Text("License")
                        Spacer()
                        Text("GNU GPLv3 + App Store Exception")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }

                    NavigationLink("Licenses & Credits") {
                        creditsView
                    }

                    NavigationLink {
                        roadmapView
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Product Roadmap (v1.0 – v3.0)")
                                .foregroundColor(.primary)
                            Text("Milestones to v1.0, v2.0 & v3.0")
                                .font(.caption2)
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

    // MARK: - Subviews

    private var creditsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("OpenRing Sovereignty Project")
                        .font(.title3)
                        .fontWeight(.bold)
                    Text("OpenRing \(OpenRingVersion.releaseTag) (\(appVersionString)) • Author & Maintainer: AMathur20")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Link(destination: OpenRingVersion.githubRepoURL) {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .foregroundColor(Theme.nominal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Source Code on GitHub")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundColor(.primary)
                            Text("github.com/AMathur20/OpenRing")
                                .font(.caption)
                                .foregroundColor(Theme.nominal)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .foregroundColor(Theme.nominal)
                    }
                    .padding(12)
                    .background(Theme.secondaryBackground)
                    .cornerRadius(10)
                }

                Text("OpenRing is built under the GNU General Public License Version 3 (GPLv3) with an explicit Section 7 Mobile Distribution Exception granting rights to distribute through the Apple App Store and Google Play Store while legally requiring all source code modifications to remain 100% free and open source.")
                    .font(.body)
                    .foregroundColor(.secondary)

                Divider()

                Text("Third-Party Acknowledgments")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 10) {
                    Text("• **Th0rgal/open_oura**: Essential Oura Ring BLE protocol reverse engineering and hardware research.")
                    Text("• **llama.cpp** (by Georgi Gerganov & contributors): Target Phase 6B on-device Metal GPU tensor runtime.")
                    Text("• **Apple Accelerate**: Vectorized DSP (vDSP) signal processing.")
                    Text("• **Apple SQLite3**: Native Write-Ahead Logging embedded storage.")
                }
                .font(.footnote)
                .foregroundColor(.secondary)
            }
            .padding(16)
        }
        .navigationTitle("Licenses & Credits")
    }

    private var roadmapView: some View {
        List {
            Section {
                roadmapMilestoneRow(
                    icon: "checkmark.seal.fill",
                    color: Theme.optimal,
                    title: "v0.4 — Current Release (Edge AI)",
                    badge: "Shipped",
                    items: [
                        "Phase 6B On-Device Edge AI: real llama.cpp b13556 + Apple Metal GPU inference, explicit user-triggered SHA-256 in-app downloader for Qwen3-1.7B (~1.11 GB, Compact) & Qwen3-4B (~2.50 GB, Standard) in Apache 2.0 /no_think mode, and automatic MockInferenceBackend fallback with zero app restart.",
                        "UI polish pass (v0.3.3): generous gauge & tier badge spacing on Readiness & Sleep, interactive 7d / 14d / 30d trend chart window scaling, explicit sleep stage percentages across all 4 stages (Deep, REM, Light, Awake), and Raw Sensors vs. Ring Burst overnight data-source pill.",
                        "DEC-024 scoring calibration (v0.3.2): 7-contributor Sleep Score (Total, Efficiency, Deep, REM, Latency U-curve, Timing, Restfulness), Recovery Index 6-hour rule, ±2.5 bpm RHR deadband, two-sided ±0.5 °C temperature deviation, 14d/60d dual-window HRV & Sleep Balance, 85/70/60 qualitative tiers, 0x58 contributor decoder, and v3 launch auto-recompute.",
                        "Gen 3 overnight decoders (v0.3.1–v0.3.1.1): 0x5A MSB-first 30-second hardware hypnogram + 0x76 bedtime anchoring, 0x6A / 0x72 / 0x60 decoders, 0x75 30-second spacing fix, 0x80 adjacent-beat HRV filter, heuristic 4-stage sleep synthesis, lossless raw-packet reprocessing, and dedicated Ring Connection sub-page.",
                        "Core foundation (v0.1–v0.3): CoreBluetooth GATT 98ED + AES-128-ECB PKCS#7 + Keychain, Gen 3 odd response tags, strict FIFO BLE framing & GATT error recovery, zero-dependency SQLite WAL + v3 raw dedupe/pruning, 64-event cursor sync + percentage progress + auto-reconnect, live daytime HR/Temp, 7d/14d/30d trends, °F/°C toggle, Advanced Options, Onboarding Wizard, file-based CSV/JSON exports, dual Swift 6.1/6.4 parity, and CI."
                    ]
                )
            } header: {
                Text("Current Release")
            }

            Section {
                roadmapMilestoneRow(
                    icon: "lock.shield.fill",
                    color: Theme.strain,
                    title: "v1.0 — Production Sideload Release",
                    badge: "Up Next",
                    items: [
                        "Background willRestoreState BLE sync (< 30 s execution, 30–60 MB RAM).",
                        "Native Apple SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN encryption at rest.",
                        "Dedicated App Icon & Launch Screen, zero-telemetry biometric air-gap audit, and wellness copy review."
                    ]
                )
            } header: {
                Text("Road to v1.0")
            }

            Section {
                roadmapMilestoneRow(
                    icon: "figure.run.circle.fill",
                    color: Theme.remSleep,
                    title: "v2.0 — Future",
                    badge: "v2.0",
                    items: [
                        "Daily Steps Counter derived from on-ring motion & activity packets.",
                        "Opt-in in-app model updater for similar-size model upgrades.",
                        "Custom .gguf model swapping via the iOS Files app.",
                        "5th Workout Tracking tab, iPad / macOS adaptive layouts, and native Android client."
                    ]
                )

                roadmapMilestoneRow(
                    icon: "heart.text.square.fill",
                    color: Theme.critical,
                    title: "v3.0 — Ecosystem Integrations",
                    badge: "v3.0",
                    items: [
                        "Write to Apple Health (HealthKit): opt-in on-device sync of sleep stages, resting heart rate, HRV, skin temperature, and daily steps while preserving zero cloud egress."
                    ]
                )
            } header: {
                Text("Beyond v1.0")
            }
        }
        .navigationTitle("Product Roadmap")
    }

    private func roadmapMilestoneRow(
        icon: String,
        color: Color,
        title: String,
        badge: String,
        items: [String]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundColor(color)

                Text(title)
                    .font(.headline)

                Spacer()

                Text(badge)
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor(color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(color.opacity(0.14))
                    .clipShape(Capsule())
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .foregroundColor(.secondary)
                        Text(item)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Helpers

    private var appVersionString: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? OpenRingVersion.appVersion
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
