import SwiftUI
import OpenRingCore
import OpenRingStorage
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Tab 4: Unified Settings, Interactive BLE Controls, Dual Key Provisioning,
/// Local Diagnostics, and Data Sovereignty View (DEC-006, DEC-014, DEC-018).
public struct SettingsView: View {
    @ObservedObject public var viewModel: SettingsViewModel
    private let observeBLE: Bool

    public init(viewModel: SettingsViewModel, observeBLE: Bool = true) {
        self.viewModel = viewModel
        self.observeBLE = observeBLE
    }

    public var body: some View {
        NavigationStack {
            List {
                // Section 1: Ring Hardware & Interactive BLE Connectivity
                Section("Ring Hardware & Connectivity") {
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
                        Task { await viewModel.requestFullHistoryResync() }
                    } label: {
                        Label("Full Re-Sync from Start (0x10)", systemImage: "arrow.counterclockwise.circle")
                    }
                    .disabled(!viewModel.isConnected || viewModel.isSyncing)

                    Button {
                        Task { await viewModel.readBatteryAndFirmware() }
                    } label: {
                        Label("Read Battery (0x0C) & Firmware (0x08)", systemImage: "battery.100.bolt")
                    }
                    .disabled(!viewModel.isConnected)

                    Button(role: .destructive) {
                        Task { await viewModel.disconnect() }
                    } label: {
                        Label("Disconnect Ring", systemImage: "xmark.circle")
                    }
                    .disabled(viewModel.bleState == .disconnected)
                }

                // Section 2: Cryptographic Security & Dual Auth Key Flows (Keychain Persisted)
                Section("Cryptographic Handshake (AES-128)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Active 16-Byte Secret Key")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Text(viewModel.currentKeyHex)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .textSelection(.enabled)

                        if let status = viewModel.keyStatusMessage {
                            Text(status)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 2)

                    Button {
                        viewModel.showingKeyImportSheet = true
                    } label: {
                        Label("Import 16-Byte Hex Key...", systemImage: "key.fill")
                    }

                    Button {
                        Task { _ = await viewModel.generateRandomKey() }
                    } label: {
                        Label("Generate Random 16-Byte Key", systemImage: "dice")
                    }

                    Button {
                        Task { _ = await viewModel.provisionKeyToRing(generateNew: false) }
                    } label: {
                        HStack {
                            Label("Provision Key to Ring (0x24)", systemImage: "antenna.radiowaves.left.and.right")
                            Spacer()
                            if viewModel.isProvisioningKey {
                                ProgressView().scaleEffect(0.75)
                            }
                        }
                    }
                    .disabled(viewModel.isProvisioningKey)

                    Button {
                        Task { _ = await viewModel.provisionKeyToRing(generateNew: true) }
                    } label: {
                        Label("Factory-Reset: Generate & Provision Key (0x24)", systemImage: "key.radiowaves.forward")
                    }
                    .disabled(viewModel.isProvisioningKey)
                }

                // Section 3: Local Diagnostics & Raw Event Tag Inspector
                Section("Diagnostics & Hardware Triage") {
                    Button {
                        Task {
                            await viewModel.loadDiagnostics()
                            viewModel.showingDiagnosticsSheet = true
                        }
                    } label: {
                        HStack {
                            Image(systemName: "waveform.path.ecg.rectangle")
                                .foregroundColor(Theme.nominal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("View Local Diagnostic Logs & Raw Packets")
                                    .foregroundColor(.primary)
                                Text("Subsystem logs & raw_ingestion_log tag inspector")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                // Section 4: Data Sovereignty & Honest Offline Architecture Posture
                Section("Data Sovereignty & Local Storage") {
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
                        Text("Local Database Engine")
                        Spacer()
                        Text("SQLite 3 (WAL Mode)")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Biometric Samples Stored")
                        Spacer()
                        Text("\(viewModel.totalBiometricSamples)")
                            .fontWeight(.medium)
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Temperature Samples Stored")
                        Spacer()
                        Text("\(viewModel.totalTemperatureSamples)")
                            .fontWeight(.medium)
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Sleep Episodes Stored")
                        Spacer()
                        Text("\(viewModel.totalSleepEpisodes)")
                            .fontWeight(.medium)
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Daily Evaluations Stored")
                        Spacer()
                        Text("\(viewModel.totalDailyEvaluations)")
                            .fontWeight(.medium)
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Database File Size")
                        Spacer()
                        Text("\(viewModel.databaseSizeKB) KB")
                            .fontWeight(.medium)
                            .foregroundColor(.secondary)
                    }
                }

                // Section 5: Data Portability & Export
                Section("Data Portability & Raw Export") {
                    Button {
                        Task {
                            _ = await viewModel.exportBiometricsToCSV()
                            viewModel.showingExportSheet = true
                        }
                    } label: {
                        HStack {
                            Image(systemName: "tablecells")
                            Text("Export Biometric Samples (CSV)")
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    Button {
                        Task {
                            _ = await viewModel.exportEvaluationsToJSON()
                            viewModel.showingExportSheet = true
                        }
                    } label: {
                        HStack {
                            Image(systemName: "doc.text")
                            Text("Export Daily Evaluations (JSON)")
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                // Section 6: Honest Edge AI Backend Configuration
                Section("Edge AI Engine Status") {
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

                // Section 7: About, Licenses & Credits
                Section("Open Source & Legal") {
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

                    NavigationLink("Roadmap: v2 Workout Tracking") {
                        workoutRoadmapView
                    }
                }
            }
            .navigationTitle("Settings")
            .sheet(isPresented: $viewModel.showingKeyImportSheet) {
                keyImportSheet
            }
            .sheet(isPresented: $viewModel.showingExportSheet) {
                exportDataSheet
            }
            .sheet(isPresented: $viewModel.showingDiagnosticsSheet) {
                DiagnosticsInspectorSheet(viewModel: viewModel)
            }
            .alert("OpenRing", isPresented: $viewModel.showAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.alertMessage ?? "")
            }
            .task {
                if observeBLE {
                    viewModel.startObservingBLE()
                }
                await viewModel.refresh()
            }
        }
    }

    // MARK: - Sheets & Detail Views

    private var keyImportSheet: some View {
        NavigationStack {
            Form {
                Section("Enter 16-Byte Hexadecimal Key") {
                    TextField("32 hex characters (e.g. 01020304...)", text: $viewModel.importKeyInput)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        #if canImport(UIKit)
                        .textInputAutocapitalization(.never)
                        #endif
                }

                Section {
                    Button("Save Key to BLE Engine & Keychain") {
                        Task {
                            let ok = await viewModel.importSecretKey()
                            if ok {
                                viewModel.showingKeyImportSheet = false
                            }
                        }
                    }
                    .disabled(viewModel.importKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Import Key")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { viewModel.showingKeyImportSheet = false }
                }
            }
        }
    }

    private var exportDataSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Exported \(viewModel.exportFormat) Telemetry")
                    .font(.headline)

                ScrollView {
                    Text(viewModel.exportedDataString ?? "")
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.secondaryBackground)
                        .cornerRadius(8)
                }

                if let exportText = viewModel.exportedDataString {
                    ShareLink(item: exportText) {
                        Label("Share / Save \(viewModel.exportFormat)", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Theme.nominal)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                    }
                }
            }
            .padding(16)
            .navigationTitle("Export Data")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { viewModel.showingExportSheet = false }
                }
            }
        }
    }

    private var creditsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("OpenRing Sovereignty Project")
                    .font(.title3)
                    .fontWeight(.bold)

                Text("OpenRing is built under the GNU General Public License Version 3 (GPLv3) with an explicit Section 7 Mobile Distribution Exception granting rights to distribute through the Apple App Store and Google Play Store while legally requiring all source code modifications to remain 100% free and open source.")
                    .font(.body)
                    .foregroundColor(.secondary)

                Divider()

                Text("Third-Party Acknowledgments")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 10) {
                    Text("• **open_oura** (by Th0rgal): Essential protocol reverse engineering and hardware research.")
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

    private var workoutRoadmapView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "figure.run.circle.fill")
                        .font(.largeTitle)
                        .foregroundColor(Theme.optimal)
                    VStack(alignment: .leading) {
                        Text("Workout Tracking")
                            .font(.headline)
                        Text("Planned for OpenRing v2.0")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Text("OpenRing v2.0 will introduce a dedicated 5th tab for real-time and post-activity workout tracking:")
                    .font(.body)
                    .foregroundColor(.secondary)

                VStack(alignment: .leading, spacing: 10) {
                    Text("• **Live Heart Rate Tracking:** Continuous high-frequency optical PPG streaming during activities.")
                    Text("• **Activity Strain Score:** Heart rate zone distribution (Zones 1–5) and EPOC exertion modeling.")
                    Text("• **Automatic Workout Detection:** Motion intensity segmentation from ring accelerometer tags.")
                    Text("• **Custom GGUF Model Swapping:** User-selectable edge AI models via the iOS Files app.")
                }
                .font(.footnote)
                .foregroundColor(.secondary)
            }
            .padding(16)
        }
        .navigationTitle("v2 Roadmap")
    }

    // MARK: - Helpers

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

// MARK: - Local Diagnostic Logs & Raw Event Tag Inspector Sheet

@MainActor
private final class DiagnosticsSheetState: ObservableObject {
    enum InspectorTab: String, CaseIterable, Identifiable {
        case logs = "Subsystem Logs"
        case rawTags = "Raw Event Tag Inspector"
        var id: String { rawValue }
    }

    @Published var activeTab: InspectorTab = .logs
    @Published var copiedConfirmation: Bool = false
}

private struct DiagnosticsInspectorSheet: View {
    @ObservedObject var viewModel: SettingsViewModel
    @StateObject private var sheetState = DiagnosticsSheetState()

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Inspector Mode", selection: $sheetState.activeTab) {
                    ForEach(DiagnosticsSheetState.InspectorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                if sheetState.activeTab == .logs {
                    subsystemLogsPane
                } else {
                    rawEventInspectorPane
                }
            }
            .padding(.top, 8)
            .navigationTitle("Local Diagnostics")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Refresh") {
                        Task { await viewModel.loadDiagnostics() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        viewModel.showingDiagnosticsSheet = false
                    }
                }
            }
            .task {
                await viewModel.loadDiagnostics()
            }
        }
    }

    private var subsystemLogsPane: some View {
        VStack(spacing: 10) {
            // Subsystem filter strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    subsystemFilterPill(title: "All", subsystem: nil)
                    ForEach(DiagnosticLogger.Subsystem.allCases, id: \.self) { subsystem in
                        subsystemFilterPill(title: subsystem.rawValue, subsystem: subsystem)
                    }
                }
                .padding(.horizontal, 16)
            }

            // Action bar: Copy, Share, Clear
            HStack(spacing: 12) {
                Button {
                    copyToClipboard(viewModel.diagnosticExportText)
                    sheetState.copiedConfirmation = true
                } label: {
                    Label(sheetState.copiedConfirmation ? "Copied" : "Copy Logs", systemImage: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.diagnosticExportText.isEmpty)

                if !viewModel.diagnosticExportText.isEmpty {
                    ShareLink(item: viewModel.diagnosticExportText) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button(role: .destructive) {
                    Task { await viewModel.clearDiagnostics() }
                } label: {
                    Label("Clear", systemImage: "trash")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 16)

            if viewModel.diagnosticEntries.isEmpty {
                ContentUnavailableView(
                    "No Diagnostic Logs",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Local BLE, sync, SQLite, and AI diagnostic events will appear here.")
                )
            } else {
                List(viewModel.diagnosticEntries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(entry.level.rawValue)
                                .font(.caption2)
                                .fontWeight(.bold)
                                .foregroundColor(levelColor(entry.level))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(levelColor(entry.level).opacity(0.14))
                                .clipShape(Capsule())

                            Text(entry.subsystem.rawValue)
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .foregroundColor(.secondary)

                            Spacer()

                            Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(.secondary)
                        }

                        Text(entry.message)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.primary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var rawEventInspectorPane: some View {
        List {
            Section("Observed Packet Tags (\(viewModel.rawTagSummaries.count))") {
                if viewModel.rawTagSummaries.isEmpty {
                    Text("No raw packets stored in raw_ingestion_log yet. Sync your ring to inspect firmware event tags.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(viewModel.rawTagSummaries) { summary in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(String(format: "0x%02X", summary.tag))
                                    .font(.system(.subheadline, design: .monospaced))
                                    .fontWeight(.bold)

                                Text(summary.tagName)
                                    .font(.subheadline)
                                    .foregroundColor(.primary)

                                Spacer()

                                Text("\(summary.count)x")
                                    .font(.system(.caption, design: .monospaced))
                                    .fontWeight(.semibold)
                                    .foregroundColor(.secondary)
                            }

                            HStack(spacing: 6) {
                                Text(summary.isRecognized ? "Recognized" : "Unrecognized (.raw)")
                                    .font(.caption2)
                                    .fontWeight(.semibold)
                                    .foregroundColor(summary.isRecognized ? Theme.optimal : Theme.strain)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((summary.isRecognized ? Theme.optimal : Theme.strain).opacity(0.14))
                                    .clipShape(Capsule())

                                Spacer()
                            }

                            if !summary.latestHexPreview.isEmpty {
                                Text(summary.latestHexPreview)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }

            Section("Recent Raw Packets (\(viewModel.recentRawEvents.count))") {
                if viewModel.recentRawEvents.isEmpty {
                    Text("No recent raw packets recorded.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(viewModel.recentRawEvents) { event in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(String(format: "0x%02X", event.packetType))
                                    .font(.system(.caption, design: .monospaced))
                                    .fontWeight(.bold)
                                Text("seq #\(event.sequenceId)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text(Date(timeIntervalSince1970: Double(event.receivedTimestampMs) / 1000.0).formatted(date: .abbreviated, time: .standard))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }

                            Text(event.hexPayload.isEmpty ? "(empty payload)" : event.hexPayload)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func subsystemFilterPill(title: String, subsystem: DiagnosticLogger.Subsystem?) -> some View {
        let isSelected = (viewModel.selectedLogSubsystem == subsystem)
        return Button {
            sheetState.copiedConfirmation = false
            Task { await viewModel.selectLogSubsystem(subsystem) }
        } label: {
            Text(title)
                .font(.caption)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundColor(isSelected ? .white : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? Theme.nominal : Theme.secondaryBackground)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func levelColor(_ level: DiagnosticLogger.Level) -> Color {
        switch level {
        case .debug: return .secondary
        case .info: return Theme.nominal
        case .warning: return Theme.strain
        case .error: return Theme.critical
        }
    }

    private func copyToClipboard(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
