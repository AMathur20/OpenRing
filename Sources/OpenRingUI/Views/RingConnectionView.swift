import SwiftUI
import OpenRingCore

/// Dedicated Ring Connection & Hardware Control sub-screen navigated from Settings.
/// Houses connection status, BLE scan & peripheral picker, history sync, pairing guide, and disconnect.
public struct RingConnectionView: View {
    @ObservedObject public var viewModel: SettingsViewModel

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        List {
            // Section 1: Ring Status Summary
            Section("Ring Status") {
                HStack {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundColor(bleStatusColor)
                    Text("Status")
                    Spacer()
                    Text(bleStatusTitle)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.trailing)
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
                        Image(systemName: (viewModel.isConnected && viewModel.isRingCharging) ? "battery.100.bolt" : batteryIconName(for: battery))
                            .foregroundColor((viewModel.isConnected && viewModel.isRingCharging) ? Theme.optimal : (battery > 20 ? Theme.optimal : Theme.critical))
                        Text("Ring Battery")
                        Spacer()
                        if viewModel.isConnected && viewModel.isRingCharging {
                            HStack(spacing: 4) {
                                Image(systemName: "bolt.fill")
                                    .font(.caption2)
                                    .foregroundColor(Theme.optimal)
                                Text("\(battery)% · Charging")
                                    .fontWeight(.semibold)
                                    .foregroundColor(Theme.optimal)
                                    .lineLimit(1)
                            }
                        } else {
                            Text("\(battery)%")
                                .fontWeight(.semibold)
                                .foregroundColor(.primary)
                        }
                    }
                } else if viewModel.isConnected && viewModel.isRingCharging {
                    HStack {
                        Image(systemName: "battery.100.bolt")
                            .foregroundColor(Theme.optimal)
                        Text("Ring Battery")
                        Spacer()
                        HStack(spacing: 4) {
                            Image(systemName: "bolt.fill")
                                .font(.caption2)
                                .foregroundColor(Theme.optimal)
                            Text("Charging")
                                .fontWeight(.semibold)
                                .foregroundColor(Theme.optimal)
                        }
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

                if case .error(let errorMsg) = viewModel.bleState {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(Theme.critical)
                        Text(errorMsg)
                            .font(.caption)
                            .foregroundColor(Theme.critical)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
            }

            // Section 2: Scan & Discover Nearby Rings
            Section("Scan & Connect") {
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
            }

            // Section 3: Gen 3 Ring Features (visible when connected & authenticated)
            if viewModel.isConnectedAndAuthenticated {
                Section {
                    Toggle(isOn: spo2ToggleBinding) {
                        HStack(spacing: 10) {
                            Image(systemName: "lungs.fill")
                                .foregroundColor(Theme.nominal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Overnight SpO2 Sensing")
                                    .foregroundColor(.primary)
                                Text(spo2StatusSubtitle)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            if viewModel.isUpdatingSpO2Mode {
                                Spacer()
                                ProgressView()
                                    .scaleEffect(0.75)
                            }
                        }
                    }
                    .disabled(isFeatureToggleDisabled)

                    if let featureError = viewModel.featureStatusError {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(Theme.critical)
                            Text(featureError)
                                .font(.caption2)
                                .foregroundColor(Theme.critical)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HStack {
                        Text("Gen 3 Ring Features")
                        Spacer()
                        if viewModel.isRefreshingFeatures {
                            ProgressView()
                                .scaleEffect(0.7)
                        } else {
                            Button {
                                Task { await viewModel.refreshRingFeatureStatuses() }
                            } label: {
                                Label("Refresh", systemImage: "arrow.clockwise")
                                    .font(.caption2)
                                    .textCase(nil)
                            }
                            .disabled(
                                viewModel.isUpdatingSpO2Mode
                                || viewModel.isRunningWorkoutProbe
                                || viewModel.isSyncing
                            )
                        }
                    }
                } footer: {
                    Text("Enabling red/infrared Blood Oxygen sensing during sleep increases overnight ring battery usage.")
                }
            }

            // Section 4: Sync, Pairing Guide & Disconnect
            Section("Ring Controls") {
                Button {
                    Task { await viewModel.requestHistorySync() }
                } label: {
                    HStack {
                        Label(
                            viewModel.isSyncing ? (viewModel.syncProgressText ?? "Syncing...") : "Sync History (0x10)",
                            systemImage: "arrow.down.circle"
                        )
                        Spacer()
                        if viewModel.isSyncing {
                            ProgressView()
                                .scaleEffect(0.75)
                        }
                    }
                }
                .disabled(!viewModel.isConnected || viewModel.isSyncing)

                Button {
                    viewModel.showingOnboardingSheet = true
                } label: {
                    Label("Pairing & Setup Guide...", systemImage: "sparkles.rectangle.stack")
                }

                Button(role: .destructive) {
                    Task { await viewModel.disconnect() }
                } label: {
                    Label("Disconnect Ring", systemImage: "xmark.circle")
                }
                .disabled(viewModel.bleState == .disconnected)
            }
        }
        .navigationTitle("Ring Connection")
        .task(id: viewModel.isConnectedAndAuthenticated) {
            if viewModel.isConnectedAndAuthenticated && viewModel.ringFeatureStatuses.isEmpty {
                await viewModel.refreshRingFeatureStatuses()
            }
        }
        .sheet(isPresented: $viewModel.showingOnboardingSheet) {
            PairingOnboardingSheet(viewModel: viewModel) {
                viewModel.showingOnboardingSheet = false
            }
        }
    }

    // MARK: - Helpers

    private var isFeatureToggleDisabled: Bool {
        viewModel.isUpdatingSpO2Mode
        || viewModel.isRefreshingFeatures
        || viewModel.isRunningWorkoutProbe
        || viewModel.isSyncing
    }

    private var spo2ToggleBinding: Binding<Bool> {
        Binding(
            get: { viewModel.isSpO2SensingEnabled },
            set: { enabled in
                Task { await viewModel.setSpO2SensingEnabled(enabled) }
            }
        )
    }

    private var spo2StatusSubtitle: String {
        if let status = viewModel.ringFeatureStatuses.first(where: { $0.feature == .spo2 }) {
            return "Hardware Mode: \(status.modeDisplayName) (0x04)"
        }
        return viewModel.isRefreshingFeatures ? "Querying ring feature status..." : "Hardware Mode: Unknown (0x04)"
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

    private func batteryIconName(for level: Int) -> String {
        switch level {
        case 76...100: return "battery.100"
        case 51...75: return "battery.75"
        case 26...50: return "battery.50"
        default: return "battery.25"
        }
    }
}
