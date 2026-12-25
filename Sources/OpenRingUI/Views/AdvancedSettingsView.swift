import SwiftUI
import OpenRingCore
import OpenRingStorage
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Advanced technical settings sub-screen (DEC-021):
/// AES-128 Cryptographic Handshake, File-Based Data Export, Local Diagnostics & Raw Packets,
/// Sync Maintenance, and SQLite WAL Management.
public struct AdvancedSettingsView: View {
    @ObservedObject public var viewModel: SettingsViewModel

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        List {
            // Section 1: Cryptographic Handshake (AES-128)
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
                .disabled(!viewModel.isConnected || viewModel.isProvisioningKey)

                Button {
                    Task { _ = await viewModel.provisionKeyToRing(generateNew: true) }
                } label: {
                    Label("Factory-Reset: Generate & Provision Key (0x24)", systemImage: "key.radiowaves.forward")
                }
                .disabled(!viewModel.isConnected || viewModel.isProvisioningKey)
            }

            // Section 2: Data Export (File-Based Temp URLs)
            Section("Data Export") {
                Button {
                    Task {
                        _ = await viewModel.exportBiometricsToCSV()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "Biometrics (CSV)", icon: "tablecells")
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        _ = await viewModel.exportTemperatureToCSV()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "Temperature (CSV)", icon: "thermometer.medium")
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        _ = await viewModel.exportSleepEpisodesToJSON()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "Sleep Episodes (JSON)", icon: "bed.double")
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        _ = await viewModel.exportEvaluationsToJSON()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "Daily Evaluations (JSON)", icon: "doc.text")
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        _ = await viewModel.exportActivityToCSV()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "Activity & Steps (CSV)", icon: "figure.walk")
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        _ = await viewModel.exportActivityToJSON()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "Activity & Steps (JSON)", icon: "figure.walk.circle")
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        _ = await viewModel.exportWorkoutsToCSV()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "Workouts (CSV)", icon: "figure.run")
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        _ = await viewModel.exportWorkoutsToJSON()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "Workouts (JSON)", icon: "figure.run.circle")
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        _ = await viewModel.exportSpO2ToCSV()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "SpO2 (CSV)", icon: "lungs.fill")
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        _ = await viewModel.exportDaytimeStressToCSV()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "Daytime Stress (CSV)", icon: "waveform.path.ecg")
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        _ = await viewModel.exportDaytimeStressToJSON()
                        viewModel.showingExportSheet = true
                    }
                } label: {
                    exportRowLabel(title: "Daytime Stress (JSON)", icon: "waveform.path.ecg.rectangle")
                }
                .disabled(viewModel.isExporting)
            }

            // Section 3: Diagnostics & Hardware Triage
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

                Button {
                    Task {
                        await viewModel.exportSleepFirmwareAuditToText()
                    }
                } label: {
                    HStack {
                        Image(systemName: "bed.double")
                            .foregroundColor(Theme.nominal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Export Sleep Firmware Audit (.txt)")
                                .foregroundColor(.primary)
                            Text("Compare OpenRing scores vs. Gen 3 firmware 0x49/0x4C/0x58 & raw 30s 0x5A")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        if viewModel.isExporting {
                            ProgressView()
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .disabled(viewModel.isExporting)

                Button {
                    Task {
                        await viewModel.runWorkoutFeatureModeProbe()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: "waveform.path.ecg")
                                .foregroundColor(Theme.nominal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Workout HR (0x22) Probe (~45s)")
                                    .foregroundColor(.primary)
                                Text(viewModel.isRunningWorkoutProbe
                                     ? "Probing Gen 3 Exercise HR (0x22)..."
                                     : "Runs Exercise HR for 45s (polls at 15/30/45s + stop) & auto-stops LED")
                                    .font(.caption2)
                                    .foregroundColor(viewModel.isRunningWorkoutProbe ? Theme.nominal : .secondary)
                            }
                            Spacer()
                            if viewModel.isRunningWorkoutProbe {
                                ProgressView()
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "play.circle")
                                    .font(.subheadline)
                                    .foregroundColor(viewModel.isConnectedAndAuthenticated ? Theme.nominal : .secondary)
                            }
                        }

                        if let status = viewModel.workoutProbeStatus, !viewModel.isRunningWorkoutProbe {
                            Text(status)
                                .font(.caption2)
                                .foregroundColor(Theme.optimal)
                        }

                        if let error = viewModel.exportErrorMessage, !viewModel.isRunningWorkoutProbe {
                            Text(error)
                                .font(.caption2)
                                .foregroundColor(Theme.critical)
                        }
                    }
                }
                .disabled(viewModel.isRunningWorkoutProbe || !viewModel.isConnectedAndAuthenticated)

                if let probeURL = viewModel.workoutProbeFileURL, !viewModel.isRunningWorkoutProbe {
                    HStack(spacing: 12) {
                        ShareLink(item: probeURL) {
                            Label("Share Probe (.txt)", systemImage: "square.and.arrow.up")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            viewModel.openWorkoutProbePreview()
                        } label: {
                            Label("Preview", systemImage: "doc.text.magnifyingglass")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 2)
                }
            }

            // Section 4: Sync Maintenance
            Section {
                HStack {
                    Text("Background BLE Sync")
                    Spacer()
                    Text(viewModel.backgroundSyncSummary)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.trailing)
                }

                Button {
                    Task { await viewModel.requestFullHistoryResync() }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("Full Re-Sync from Start (0x10)", systemImage: "arrow.counterclockwise.circle")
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
            } header: {
                Text("Sync Maintenance")
            } footer: {
                Text("Resets the local sync cursor and re-requests all stored telemetry from ring flash memory starting at timestamp 0.")
            }

            // Section 5: Local Database (SQLite WAL)
            Section("Local Database (SQLite WAL)") {
                HStack {
                    Text("Local Database Engine")
                    Spacer()
                    Text("SQLite 3 (WAL Mode)")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("Encryption at Rest")
                    Spacer()
                    Text(viewModel.databaseProtectionLevel)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.trailing)
                }

                HStack {
                    Text("Biometric Samples")
                    Spacer()
                    Text("\(viewModel.totalBiometricSamples)")
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("Temperature Samples")
                    Spacer()
                    Text("\(viewModel.totalTemperatureSamples)")
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("Sleep Episodes")
                    Spacer()
                    Text("\(viewModel.totalSleepEpisodes)")
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("Daily Evaluations")
                    Spacer()
                    Text("\(viewModel.totalDailyEvaluations)")
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("Activity Intervals")
                    Spacer()
                    Text("\(viewModel.totalActivityIntervals)")
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("Workouts")
                    Spacer()
                    Text("\(viewModel.totalWorkouts)")
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("SpO2 Samples")
                    Spacer()
                    Text("\(viewModel.totalSpO2Samples)")
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("Raw Packets Stored")
                    Spacer()
                    Text("\(viewModel.totalRawPackets)")
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("Database Size")
                    Spacer()
                    Text(formattedDatabaseSize(viewModel.databaseSizeKB))
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                }

                if let dbError = viewModel.lastDatabaseError {
                    Text(dbError)
                        .font(.caption2)
                        .foregroundColor(Theme.critical)
                }

                Button {
                    Task { _ = await viewModel.reprocessStoredRawPackets() }
                } label: {
                    HStack {
                        Label("Reprocess Stored Raw Packets", systemImage: "arrow.triangle.2.circlepath.circle")
                        Spacer()
                        if viewModel.isReprocessingRawData {
                            ProgressView()
                                .scaleEffect(0.75)
                        }
                    }
                }
                .disabled(viewModel.isReprocessingRawData || viewModel.totalRawPackets == 0)

                Button(role: .destructive) {
                    Task { _ = await viewModel.pruneOldRawPackets(olderThanDays: 30) }
                } label: {
                    Label("Prune Raw Packets (> 30 Days)", systemImage: "trash")
                }
                .disabled(viewModel.totalRawPackets == 0)
            }
        }
        .navigationTitle("Advanced Options")
        .sheet(isPresented: $viewModel.showingKeyImportSheet) {
            keyImportSheet
        }
        .sheet(isPresented: $viewModel.showingExportSheet) {
            exportDataSheet
        }
        .sheet(isPresented: $viewModel.showingDiagnosticsSheet) {
            DiagnosticsInspectorSheet(viewModel: viewModel)
        }
        .task {
            await viewModel.refreshDatabaseStats()
            await viewModel.loadCurrentAuthKey()
        }
    }

    // MARK: - Data Export Helpers & Sheet

    private func formattedDatabaseSize(_ sizeKB: Int) -> String {
        if sizeKB >= 1024 {
            return String(format: "%.1f MB", Double(sizeKB) / 1024.0)
        }
        return "\(sizeKB) KB"
    }

    private func exportRowLabel(title: String, icon: String) -> some View {
        HStack {
            Image(systemName: icon)
            Text(title)
            Spacer()
            if viewModel.isExporting {
                ProgressView()
                    .scaleEffect(0.75)
            } else {
                Image(systemName: "square.and.arrow.up")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var exportDataSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                VStack(spacing: 4) {
                    Text(viewModel.exportTitle)
                        .font(.headline)

                    if let url = viewModel.exportFileURL {
                        Text(url.lastPathComponent)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    if viewModel.exportIsTruncated {
                        Text("Showing capped preview — Share sends the complete file.")
                            .font(.caption2)
                            .foregroundColor(Theme.nominal)
                    }
                }

                ScrollView {
                    Text(viewModel.exportPreviewText)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.secondaryBackground)
                        .cornerRadius(8)
                        .textSelection(.enabled)
                }

                if let fileURL = viewModel.exportFileURL {
                    ShareLink(item: fileURL) {
                        Label("Share / Save \(viewModel.exportFormat) File", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Theme.nominal)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                    }
                } else if let exportText = viewModel.exportedDataString {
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

    // MARK: - Key Import Sheet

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
    @Published var copiedRawConfirmation: Bool = false
}

struct DiagnosticsInspectorSheet: View {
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
        let hasRawData = !viewModel.rawTagSummaries.isEmpty || !viewModel.recentRawEvents.isEmpty
        return VStack(spacing: 10) {
            // Action bar: Copy Report & Share
            HStack(spacing: 12) {
                Button {
                    copyToClipboard(viewModel.formattedRawTagInspectorReport())
                    sheetState.copiedRawConfirmation = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(1500))
                        guard !Task.isCancelled else { return }
                        sheetState.copiedRawConfirmation = false
                    }
                } label: {
                    Label(sheetState.copiedRawConfirmation ? "Copied" : "Copy Report", systemImage: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .disabled(!hasRawData)

                if hasRawData {
                    if let fileURL = viewModel.rawTagReportFileURL {
                        ShareLink(item: fileURL) {
                            Label("Share", systemImage: "square.and.arrow.up")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    } else {
                        ShareLink(item: viewModel.formattedRawTagInspectorReport()) {
                            Label("Share", systemImage: "square.and.arrow.up")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Spacer()
            }
            .padding(.horizontal, 16)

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
