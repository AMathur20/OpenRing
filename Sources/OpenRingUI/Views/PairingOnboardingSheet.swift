import SwiftUI
import OpenRingCore

/// Interactive 3-step first-run onboarding and Oura Ring pairing wizard (DEC-021):
/// Step 1: Welcome & Bluetooth preparation
/// Step 2: Scan & Connect to Ring
/// Step 3: Pair Key (Factory-Reset 0x24 OR Import 16-Byte Hex Key) & First Sync
public struct PairingOnboardingSheet: View {
    @ObservedObject public var viewModel: SettingsViewModel
    private let onComplete: () -> Void

    private enum WizardStep: Int, CaseIterable {
        case welcome = 1
        case findRing = 2
        case pairAndSync = 3

        var title: String {
            switch self {
            case .welcome: return "Welcome to OpenRing"
            case .findRing: return "Find Your Ring"
            case .pairAndSync: return "Pair & First Sync"
            }
        }
    }

    private enum KeyFlowSelection: String, CaseIterable, Identifiable {
        case factoryReset = "Factory-Reset Ring"
        case existingKey = "Already Have Key"
        var id: String { rawValue }
    }

    @State private var currentStep: WizardStep = .welcome
    @State private var keyFlow: KeyFlowSelection = .factoryReset

    public init(viewModel: SettingsViewModel, onComplete: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onComplete = onComplete
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                stepProgressHeader
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 8)

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch currentStep {
                        case .welcome:
                            welcomeStepView
                        case .findRing:
                            findRingStepView
                        case .pairAndSync:
                            pairAndSyncStepView
                        }
                    }
                    .padding(20)
                }

                Divider()

                footerNavigationBar
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
            }
            .navigationTitle(currentStep.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        onComplete()
                    }
                }
            }
        }
    }

    // MARK: - Step Progress Header

    private var stepProgressHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Step \(currentStep.rawValue) of \(WizardStep.allCases.count)")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(Theme.nominal)
                Spacer()
                Text(currentStep.title)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 6) {
                ForEach(WizardStep.allCases, id: \.rawValue) { step in
                    Capsule()
                        .fill(step.rawValue <= currentStep.rawValue ? Theme.nominal : Theme.secondaryBackground)
                        .frame(height: 5)
                }
            }
        }
    }

    // MARK: - Step 1: Welcome & Bluetooth

    private var welcomeStepView: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "circle.dotted.circle")
                    .font(.system(size: 40))
                    .foregroundColor(Theme.nominal)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Local-First Ring Telemetry")
                        .font(.title3)
                        .fontWeight(.bold)
                    Text("No cloud accounts. No subscriptions. All biometrics stay in your on-device SQLite vault.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 14) {
                checklistRow(
                    icon: "bolt.circle.fill",
                    color: Theme.optimal,
                    title: "Place Your Ring on Its Charger",
                    detail: "Set your Oura Ring Gen 3 on its charging dock until the LED pulses gently so it advertises over Bluetooth Low Energy."
                )

                checklistRow(
                    icon: "dot.radiowaves.left.and.right",
                    color: Theme.nominal,
                    title: "Enable Bluetooth",
                    detail: "Keep Bluetooth turned on and grant OpenRing permission when prompted so it can scan for your ring."
                )

                checklistRow(
                    icon: "lock.shield.fill",
                    color: Theme.deepSleep,
                    title: "AES-128 Hardware Security",
                    detail: "You can either provision a brand-new 16-byte key to a factory-reset ring (0x24) or import an existing 32-character hex key."
                )
            }
            .padding(16)
            .background(Theme.secondaryBackground)
            .cornerRadius(12)
        }
    }

    private func checklistRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(color)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Step 2: Find Your Ring

    private var findRingStepView: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Live Connection Status Card
            HStack(spacing: 12) {
                Image(systemName: viewModel.isConnected ? "checkmark.circle.fill" : "dot.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundColor(bleStatusColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(bleStatusTitle)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    if let name = viewModel.connectedRingName {
                        Text(name)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("Tap Scan below to discover nearby Oura Rings.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                if viewModel.isScanning {
                    ProgressView()
                }
            }
            .padding(14)
            .background(Theme.secondaryBackground)
            .cornerRadius(12)

            // Scan / Stop Scan Primary Button
            if viewModel.isScanning {
                Button {
                    Task { await viewModel.stopScan() }
                } label: {
                    Label("Stop Scanning", systemImage: "stop.circle")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    Task { await viewModel.startScan() }
                } label: {
                    Label("Scan for Oura Ring", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.nominal)
            }

            // Discovered Rings List
            VStack(alignment: .leading, spacing: 10) {
                Text("Discovered Rings (\(viewModel.discoveredRings.count))")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)

                if viewModel.discoveredRings.isEmpty {
                    Text(viewModel.isScanning
                         ? "Listening for nearby Oura Ring advertisements..."
                         : "No rings discovered yet. Place your ring on its charger and tap Scan.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Theme.secondaryBackground)
                        .cornerRadius(10)
                } else {
                    ForEach(viewModel.discoveredRings) { ring in
                        HStack(spacing: 12) {
                            Image(systemName: "circle.circle")
                                .font(.title3)
                                .foregroundColor(Theme.nominal)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(ring.name)
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                Text("Signal: \(ring.rssi) dBm")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Button("Connect") {
                                Task { await viewModel.connect(to: ring) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(Theme.nominal)
                        }
                        .padding(12)
                        .background(Theme.secondaryBackground)
                        .cornerRadius(10)
                    }
                }
            }
        }
    }

    // MARK: - Step 3: Pair & First Sync

    private var pairAndSyncStepView: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Key Pairing Method", selection: $keyFlow) {
                ForEach(KeyFlowSelection.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)

            if keyFlow == .factoryReset {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Factory-Reset Ring Provisioning", systemImage: "key.radiowaves.forward")
                        .font(.subheadline)
                        .fontWeight(.semibold)

                    Text("Generates a cryptographically secure 16-byte AES-128 key, provisions it to your connected ring over Packet 0x24, and saves it locally to Keychain.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        Task { _ = await viewModel.provisionKeyToRing(generateNew: true) }
                    } label: {
                        HStack {
                            Label("Generate & Provision Key (0x24)", systemImage: "antenna.radiowaves.left.and.right")
                            if viewModel.isProvisioningKey {
                                Spacer()
                                ProgressView().scaleEffect(0.8)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.nominal)
                    .disabled(!viewModel.isConnected || viewModel.isProvisioningKey)

                    if !viewModel.isConnected {
                        Text("Connect to your ring in Step 2 before provisioning a key.")
                            .font(.caption2)
                            .foregroundColor(Theme.strain)
                    }
                }
                .padding(14)
                .background(Theme.secondaryBackground)
                .cornerRadius(12)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Import Existing 16-Byte Hex Key", systemImage: "key.fill")
                        .font(.subheadline)
                        .fontWeight(.semibold)

                    Text("Enter your 32-character hexadecimal authentication key to pair without resetting your ring.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    TextField("32 hex characters (e.g. 01020304...)", text: $viewModel.importKeyInput)
                        .font(.system(.footnote, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        #if canImport(UIKit)
                        .textInputAutocapitalization(.never)
                        #endif

                    Button {
                        Task { _ = await viewModel.importSecretKey() }
                    } label: {
                        Label("Import 16-Byte Hex Key", systemImage: "checkmark.shield")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.nominal)
                    .disabled(viewModel.importKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(14)
                .background(Theme.secondaryBackground)
                .cornerRadius(12)
            }

            if let keyStatus = viewModel.keyStatusMessage {
                Text(keyStatus)
                    .font(.caption)
                    .foregroundColor(Theme.optimal)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // First History Sync
            VStack(alignment: .leading, spacing: 10) {
                Label("Run Your First Sync", systemImage: "arrow.down.circle")
                    .font(.subheadline)
                    .fontWeight(.semibold)

                Text("Pulls stored heart rate, HRV, temperature, and sleep staging packets directly from ring flash memory into your local database.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    Task { await viewModel.requestHistorySync() }
                } label: {
                    HStack {
                        Label(viewModel.isSyncing ? "Syncing History..." : "Sync History (0x10)", systemImage: "arrow.triangle.2.circlepath")
                        if viewModel.isSyncing {
                            Spacer()
                            ProgressView().scaleEffect(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .disabled(!viewModel.isConnected || viewModel.isSyncing)

                if let progress = viewModel.syncProgressText {
                    Text(progress)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                if let lastSync = viewModel.lastSyncSummary {
                    Label(lastSync, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(Theme.optimal)
                }
            }
            .padding(14)
            .background(Theme.secondaryBackground)
            .cornerRadius(12)
        }
    }

    // MARK: - Footer Navigation

    private var footerNavigationBar: some View {
        HStack {
            if currentStep != .welcome {
                Button("Back") {
                    if let prev = WizardStep(rawValue: currentStep.rawValue - 1) {
                        currentStep = prev
                    }
                }
                .buttonStyle(.bordered)
            }

            Spacer()

            switch currentStep {
            case .welcome:
                Button("Next: Find Ring") {
                    currentStep = .findRing
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.nominal)
            case .findRing:
                Button("Next: Pair & Sync") {
                    currentStep = .pairAndSync
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.nominal)
            case .pairAndSync:
                Button("Done") {
                    onComplete()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.optimal)
            }
        }
    }

    // MARK: - BLE Status Helpers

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
        case .discoveringServices: return "Discovering Services..."
        case .scanning: return "Scanning for Ring..."
        case .poweredOff: return "Bluetooth Off"
        case .unauthorized: return "Bluetooth Unauthorized"
        case .unsupported: return "Bluetooth Unsupported"
        case .error(let msg): return "Error: \(msg)"
        case .disconnected: return "Not Connected"
        }
    }
}
