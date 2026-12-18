import SwiftUI
import OpenRingCore
import OpenRingStorage

/// Tab 4: Decluttered Settings view (DEC-021) with calm top-level sections:
/// My Oura Ring, Edge AI Engine, Preferences, About OpenRing, and Advanced Options.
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
                // Section 1: My Oura Ring
                Section("My Oura Ring") {
                    HStack {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .foregroundColor(bleStatusColor)
                        Text("Status")
                        Spacer()
                        Text(bleStatusTitle)
                            .foregroundColor(.secondary)
                    }

                    if let ringName = viewModel.connectedRingName {
                        HStack {
                            Image(systemName: "circle.circle")
                                .foregroundColor(Theme.nominal)
                            Text("Selected Ring")
                            Spacer()
                            Text(ringName)
                                .foregroundColor(.secondary)
                        }
                    }

                    if let battery = viewModel.ringBatteryLevel {
                        HStack {
                            Image(systemName: "battery.100")
                                .foregroundColor(battery > 20 ? Theme.optimal : Theme.critical)
                            Text("Ring Battery")
                            Spacer()
                            Text("\(battery)%")
                                .fontWeight(.semibold)
                                .foregroundColor(.primary)
                        }
                    }

                    if let firmware = viewModel.firmwareVersion {
                        HStack {
                            Image(systemName: "memorychip")
                                .foregroundColor(.secondary)
                            Text("Firmware")
                            Spacer()
                            Text(firmware)
                                .font(.system(.subheadline, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }

                    if let lastSync = viewModel.lastSyncSummary {
                        HStack {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .foregroundColor(Theme.optimal)
                            Text("Last Sync")
                            Spacer()
                            Text(lastSync)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    // Scan / Stop Scan Control
                    if viewModel.isScanning {
                        Button {
                            Task { await viewModel.stopScan() }
                        } label: {
                            HStack {
                                Image(systemName: "stop.circle")
                                    .foregroundColor(Theme.strain)
                                Text("Stop Scanning")
                                Spacer()
                                ProgressView()
                                    .scaleEffect(0.75)
                            }
                        }
                    } else {
                        Button {
                            Task { await viewModel.startScan() }
                        } label: {
                            HStack {
                                Image(systemName: "magnifyingglass")
                                Text("Scan for Oura Ring")
                                Spacer()
                            }
                        }
                    }

                    // Discovered Ring Picker (Name + RSSI + Connect button)
                    if !viewModel.discoveredRings.isEmpty {
                        ForEach(viewModel.discoveredRings) { ring in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ring.name)
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                    Text("RSSI: \(ring.rssi) dBm")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                Button("Connect") {
                                    Task { await viewModel.connect(to: ring) }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    // Connected Ring Actions
                    Button {
                        Task { await viewModel.requestHistorySync() }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Label("Sync History (0x10)", systemImage: "arrow.down.circle")
                                Spacer()
                                if viewModel.isSyncing {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                }
                            }
                            if let progressText = viewModel.syncProgressText {
                                Text(progressText)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .disabled(!viewModel.isConnected || viewModel.isSyncing)

                    Button {
                        Task { await viewModel.readBatteryAndFirmware() }
                    } label: {
                        Label("Read Battery & Firmware", systemImage: "battery.100.bolt")
                    }
                    .disabled(!viewModel.isConnected)

                    Button(role: .destructive) {
                        Task { await viewModel.disconnect() }
                    } label: {
                        Label("Disconnect Ring", systemImage: "xmark.circle")
                    }
                    .disabled(viewModel.bleState == .disconnected)

                    Button {
                        viewModel.showingOnboardingSheet = true
                    } label: {
                        Label("Pairing & Setup Guide...", systemImage: "sparkles.rectangle.stack")
                    }
                }

                // Section 2: Edge AI Engine
                Section("Edge AI Engine") {
                    HStack {
                        Text("Backend Mode")
                        Spacer()
                        Text(viewModel.aiIsSimulated ? "Simulated (Mock)" : "On-Device Runtime")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(viewModel.aiIsSimulated ? Theme.strain : Theme.optimal)
                    }

                    HStack {
                        Text("Active Model Tag")
                        Spacer()
                        Text(viewModel.aiModelTag)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Runtime Details")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(viewModel.aiBackendDisplayName)
                            .font(.footnote)
                            .foregroundColor(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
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
                            Text("Product Roadmap (v1.0 & v2.0)")
                                .foregroundColor(.primary)
                            Text("Milestones to v1.0 & future v2.0")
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
            .sheet(isPresented: $viewModel.showingOnboardingSheet) {
                PairingOnboardingSheet(viewModel: viewModel) {
                    viewModel.showingOnboardingSheet = false
                }
            }
            .task {
                if observeBLE {
                    viewModel.startObservingBLE()
                }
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
                    title: "v0.3 — Current Release",
                    badge: "Shipped",
                    items: [
                        "CoreBluetooth GATT 98ED + AES-128-ECB PKCS#7 auth + iOS Keychain key persistence, with real Gen 3 odd response tags (0x0D / 0x09 / 0x11 / 0x13 / 0x25), strict FIFO BLE framing & GATT error recovery.",
                        "Native zero-dependency SQLite WAL storage + lossless raw_ingestion_log (with v3 raw dedupe & pruning) and fast 64-event incremental sync with persistent per-page cursor & foreground auto-reconnect.",
                        "Deterministic DSP Sleep & Readiness scoring with 14-day RHR / HRV / Temp EMA baselines, live daytime HR & skin temperature vitals, 7d / 14d / 30d trend charts, floating 5-minute hypnogram bands, and °F / °C toggle.",
                        "4-tab SwiftUI app (Readiness, Sleep, Recovery, Settings), offline simulated Edge AI prompt & lifecycle framework, DiagnosticLogger + Raw Packet Tag Inspector, decluttered Settings + Advanced Options, 3-step Pairing Onboarding Wizard, file-based CSV/JSON exports, dual Swift 6.1 / 6.4 parity, and CI."
                    ]
                )
            } header: {
                Text("Current Release")
            }

            Section {
                roadmapMilestoneRow(
                    icon: "moon.stars.fill",
                    color: Theme.deepSleep,
                    title: "v0.3.1 — Overnight Decoders",
                    badge: "Next",
                    items: [
                        "Physical overnight sleep packet triage on real Gen 3 hardware.",
                        "Binary decoders for 0x44 / 0x60 (nocturnal IBI), 0x49 / 0x4C / 0x4F / 0x58 (sleep summaries), 0x6F / 0x70 (SpO2), and 0x47 / 0x6B / 0x72 (motion / MAD) + overnight fixture replay tests."
                    ]
                )

                roadmapMilestoneRow(
                    icon: "cpu.fill",
                    color: Theme.nominal,
                    title: "v0.4 — On-Device Edge AI (Phase 6B)",
                    badge: "Planned",
                    items: [
                        "Real llama.cpp + Apple Metal GPU inference replacing the simulated mock backend.",
                        "User-triggered, RAM-recommended in-app .gguf download (~2.02 GB Llama-3.2-3B for 8 GB+ iPhones vs ~0.80 GB Llama-3.2-1B for 4–6 GB iPhones, SHA-256 verified, zero biometric egress)."
                    ]
                )

                roadmapMilestoneRow(
                    icon: "lock.shield.fill",
                    color: Theme.strain,
                    title: "v1.0 — Production Sideload Release",
                    badge: "v1.0 Target",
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
                        "Opt-in in-app model updater for similar-size model upgrades.",
                        "Custom .gguf model swapping via the iOS Files app.",
                        "5th Workout Tracking tab, iPad / macOS adaptive layouts, and native Android client."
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

    private var bleStatusTitle: String {
        switch viewModel.bleState {
        case .connected(let authenticated): return authenticated ? "Connected (Authenticated)" : "Connected (Unauthenticated)"
        case .connecting: return "Connecting..."
        case .authenticating: return "Authenticating..."
        case .discoveringServices: return "Discovering..."
        case .scanning: return "Scanning..."
        case .poweredOff: return "Bluetooth Off"
        case .unauthorized: return "Unauthorized"
        case .unsupported: return "Unsupported"
        case .error(let msg): return "Error: \(msg)"
        case .disconnected: return "Disconnected"
        }
    }
}
