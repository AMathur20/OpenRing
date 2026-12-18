import SwiftUI
import OpenRingCore
import OpenRingStorage
import OpenRingAI

/// MainActor-isolated ViewModel coordinating Settings, BLE controls, Dual Auth Keys,
/// Diagnostics, and Data Sovereignty (Tab 4, DEC-018).
@MainActor
public final class SettingsViewModel: ObservableObject {

    // MARK: - Published Properties

    // BLE & Hardware
    @Published public private(set) var bleState: BLEConnectionState = .disconnected
    @Published public private(set) var discoveredRings: [DiscoveredRing] = []
    @Published public private(set) var connectedRingName: String?
    @Published public private(set) var ringBatteryLevel: Int?
    @Published public private(set) var firmwareVersion: String?
    @Published public private(set) var isScanning: Bool = false
    @Published public var isSyncing: Bool = false
    @Published public var syncProgressText: String? = nil
    @Published public private(set) var lastSyncSummary: String?

    /// Convenience alias for `ringBatteryLevel`.
    public var batteryPercent: Int? { ringBatteryLevel }

    /// Whether the ring currently has an active BLE connection.
    public var isConnected: Bool {
        if case .connected = bleState {
            return true
        }
        return false
    }

    // Cryptography & Pairing Key
    @Published public private(set) var currentKeyHex: String = "••••••••••••••••••••••••••••••••"
    @Published public var importKeyInput: String = ""
    @Published public private(set) var keyStatusMessage: String?
    @Published public private(set) var isProvisioningKey: Bool = false

    // Data Sovereignty & SQLite WAL Stats
    @Published public private(set) var totalBiometricSamples: Int = 0
    @Published public var totalTemperatureSamples: Int = 0
    @Published public private(set) var totalSleepEpisodes: Int = 0
    @Published public private(set) var totalDailyEvaluations: Int = 0
    @Published public private(set) var databaseSizeKB: Int = 0
    @Published public private(set) var zeroNetworkVerified: Bool = false
    @Published public private(set) var networkPostureHeadline: String = "Offline-First Architecture"
    @Published public private(set) var networkPostureDetail: String = "Offline-First Architecture (No Network APIs in Code; Sandbox Audit Pending Phase 8)"

    // Edge AI Backend Status
    @Published public private(set) var aiModelTag: String = "Unavailable"
    @Published public private(set) var aiBackendDisplayName: String = "No AI Backend Configured"
    @Published public private(set) var aiIsSimulated: Bool = true
    @Published public private(set) var aiIsLoaded: Bool = false

    // Diagnostics & Raw Event Tag Inspector
    @Published public private(set) var diagnosticEntries: [DiagnosticEntry] = []
    @Published public private(set) var rawTagSummaries: [RawTagSummary] = []
    @Published public private(set) var recentRawEvents: [RawIngestionRecord] = []
    @Published public var selectedLogSubsystem: DiagnosticLogger.Subsystem? = nil
    @Published public private(set) var diagnosticExportText: String = ""

    // Export Status & Sheet Controls
    @Published public var showingKeyImportSheet: Bool = false
    @Published public var showingExportSheet: Bool = false
    @Published public var showingDiagnosticsSheet: Bool = false
    @Published public private(set) var exportedDataString: String?
    @Published public private(set) var isExporting: Bool = false
    @Published public private(set) var exportFormat: String = "CSV"

    // Alerts & Messages
    @Published public var alertMessage: String?
    @Published public var showAlert: Bool = false

    // MARK: - Dependencies

    private let database: DatabaseService
    private let bleEngine: BLEEngine?
    private let keyStore: KeychainAuthKeyStore
    private let syncCoordinator: SyncCoordinator?
    private let inferenceService: LLMInferenceService?
    private let diagnosticLogger: DiagnosticLogger
    private var bleObservationTask: Task<Void, Never>?

    // MARK: - Initialization

    public init(
        database: DatabaseService,
        bleEngine: BLEEngine? = nil,
        keyStore: KeychainAuthKeyStore = KeychainAuthKeyStore(),
        syncCoordinator: SyncCoordinator? = nil,
        inferenceService: LLMInferenceService? = nil,
        diagnosticLogger: DiagnosticLogger = .shared
    ) {
        self.database = database
        self.bleEngine = bleEngine
        self.keyStore = keyStore
        self.syncCoordinator = syncCoordinator
        self.inferenceService = inferenceService
        self.diagnosticLogger = diagnosticLogger
    }

    deinit {
        bleObservationTask?.cancel()
    }

    // MARK: - Lifecycle & Data Loading

    /// Refreshes database statistics, active auth key hex, AI backend status, and diagnostic logs.
    public func refresh() async {
        await loadSettingsAndStats()
        await loadDiagnostics()
    }

    public func refreshDatabaseStats() async {
        do {
            let stats = try await database.fetchDatabaseStats()
            self.totalBiometricSamples = stats.biometricCount
            self.totalTemperatureSamples = stats.temperatureCount
            self.totalSleepEpisodes = stats.sleepCount
            self.totalDailyEvaluations = stats.evalCount
            self.databaseSizeKB = stats.sizeKB
        } catch {
            // Keep existing stats on failure
        }
    }

    public func loadSettingsAndStats() async {
        await refreshDatabaseStats()
        await loadCurrentAuthKey()
        await loadAIStatus()
    }

    public func loadCurrentAuthKey() async {
        if let engine = bleEngine {
            let keyData = await engine.currentAuthKey()
            self.currentKeyHex = OuraAuthCrypto.dataToHexString(keyData)
        } else if let persisted = try? keyStore.loadKey() {
            self.currentKeyHex = OuraAuthCrypto.dataToHexString(persisted)
        }
    }

    public func loadAIStatus() async {
        guard let inferenceService else { return }
        let status = await inferenceService.backendStatus()
        self.aiModelTag = status.modelTag
        self.aiBackendDisplayName = status.displayName
        self.aiIsSimulated = status.isSimulated
        self.aiIsLoaded = status.isLoaded
    }

    // MARK: - BLE Observation

    /// Subscribes to `bleEngine.states`, `bleEngine.discoveredRings`, `bleEngine.telemetry`, and `bleEngine.syncStatuses`.
    public func startObservingBLE() {
        guard bleObservationTask == nil, let engine = bleEngine else { return }

        bleObservationTask = Task { [weak self] in
            let initialState = await engine.state
            let initialTelemetry = await engine.currentTelemetry()
            let initialSyncStatus = await engine.currentSyncStatus()
            self?.updateBLEState(initialState)
            self?.updateTelemetry(initialTelemetry)
            self?.updateSyncStatus(initialSyncStatus)

            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in
                    for await state in engine.states {
                        guard !Task.isCancelled else { break }
                        await MainActor.run {
                            self?.updateBLEState(state)
                        }
                    }
                }
                group.addTask { [weak self] in
                    for await ring in engine.discoveredRings {
                        guard !Task.isCancelled else { break }
                        await MainActor.run {
                            self?.recordDiscoveredRing(ring)
                        }
                    }
                }
                group.addTask { [weak self] in
                    for await telemetry in engine.telemetry {
                        guard !Task.isCancelled else { break }
                        await MainActor.run {
                            self?.updateTelemetry(telemetry)
                        }
                    }
                }
                group.addTask { [weak self] in
                    for await syncStatus in engine.syncStatuses {
                        guard !Task.isCancelled else { break }
                        await MainActor.run {
                            self?.updateSyncStatus(syncStatus)
                        }
                    }
                }
            }
        }
    }

    /// Cancels active BLE stream subscriptions.
    public func stopObservingBLE() {
        bleObservationTask?.cancel()
        bleObservationTask = nil
    }

    /// Deduplicates discovered rings by `id`, updating RSSI and name in place.
    public func recordDiscoveredRing(_ ring: DiscoveredRing) {
        if let index = discoveredRings.firstIndex(where: { $0.id == ring.id }) {
            discoveredRings[index] = ring
        } else {
            discoveredRings.append(ring)
        }
        discoveredRings.sort { $0.rssi > $1.rssi }
    }

    public func updateTelemetry(_ telemetry: RingTelemetry) {
        if let battery = telemetry.batteryPercent {
            self.ringBatteryLevel = battery
        }
        if let firmware = telemetry.firmwareVersion {
            self.firmwareVersion = firmware
        }
    }

    public func updateSyncStatus(_ status: HistorySyncStatus) {
        self.isSyncing = status.isSyncing
        if status.isSyncing {
            var summary = "Page \(status.pagesCompleted) • \(status.eventsReceived) events"
            if let bytes = status.bytesRemaining {
                summary += " • \(String(format: "%.1f", Double(bytes) / 1024.0)) KB left"
            }
            self.syncProgressText = summary
        } else {
            self.syncProgressText = nil
        }
    }

    public func updateBLEState(_ state: BLEConnectionState, name: String? = nil, battery: Int? = nil) {
        self.bleState = state
        self.isScanning = (state == .scanning)
        if let name = name {
            self.connectedRingName = name
        }
        if let battery = battery {
            self.ringBatteryLevel = battery
        }
        if state == .disconnected {
            self.isScanning = false
            self.isSyncing = false
            self.syncProgressText = nil
        }
    }

    /// Records a human-readable summary when `SyncCoordinator` finishes a sync batch.
    public func recordSyncCompletion(_ event: SyncCompletionEvent) {
        let dateSuffix = event.evaluationDate.map { " (\($0))" } ?? ""
        self.lastSyncSummary = "\(event.eventsProcessed) events synced\(dateSuffix)"
    }

    // MARK: - Explicit Interactive BLE Actions

    public func startScan() async {
        guard let engine = bleEngine else {
            presentAlert("BLE engine is unavailable in this environment.")
            return
        }
        discoveredRings.removeAll()
        isScanning = true
        await engine.start()
        await engine.startScanning()
        let updatedState = await engine.state
        updateBLEState(updatedState)
    }

    public func stopScan() async {
        guard let engine = bleEngine else { return }
        await engine.stopScanning()
        let updatedState = await engine.state
        updateBLEState(updatedState)
    }

    public func triggerScan() {
        Task {
            await startScan()
        }
    }

    public func connect(to ring: DiscoveredRing) async {
        guard let engine = bleEngine else { return }
        connectedRingName = ring.name
        await engine.stopScanning()
        await engine.connect(to: ring.id)
        let updatedState = await engine.state
        updateBLEState(updatedState)
    }

    public func requestHistorySync() async {
        guard !isSyncing else { return }
        guard let engine = bleEngine else {
            presentAlert("BLE engine is unavailable.")
            return
        }
        isSyncing = true
        await diagnosticLogger.log(.app, level: .info, "User triggered 0x10 history sync from Settings")
        await engine.requestHistorySync()
        let currentStatus = await engine.currentSyncStatus()
        updateSyncStatus(currentStatus)
    }

    public func requestFullHistoryResync() async {
        guard !isSyncing else { return }
        guard let engine = bleEngine else {
            presentAlert("BLE engine is unavailable.")
            return
        }
        isSyncing = true
        await diagnosticLogger.log(.app, level: .info, "User triggered full 0x10 history re-sync from start in Settings")
        await engine.resetSyncCursor()
        await engine.requestHistorySync(startTimestamp: 0)
        let currentStatus = await engine.currentSyncStatus()
        updateSyncStatus(currentStatus)
    }

    public func readBatteryAndFirmware() async {
        guard let engine = bleEngine else {
            presentAlert("BLE engine is unavailable.")
            return
        }
        await diagnosticLogger.log(.app, level: .info, "User requested battery (0x0C) and firmware (0x08) from Settings")
        await engine.requestBatteryStatus()
        // Space back-to-back GATT writes so Oura Ring Gen 3 Nordic firmware does not drop the second command.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        await engine.requestFirmwareVersion()
    }

    public func disconnect() async {
        guard let engine = bleEngine else { return }
        await engine.disconnect()
        let updatedState = await engine.state
        updateBLEState(updatedState)
    }

    public func disconnectRing() {
        Task {
            await disconnect()
        }
    }

    // MARK: - Dual AES-128 Key Flows with Keychain Persistence

    /// Validates 32 hex chars, updates `BLEEngine`, and persists to Keychain.
    @discardableResult
    public func importSecretKey() async -> Bool {
        let cleanHex = importKeyInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .lowercased()

        guard cleanHex.count == 32,
              let keyData = OuraAuthCrypto.hexStringToData(cleanHex),
              keyData.count == 16 else {
            self.keyStatusMessage = "Invalid key: must be exactly 32 hex characters (16 bytes)."
            presentAlert(self.keyStatusMessage!)
            return false
        }

        if let engine = bleEngine {
            do {
                try await engine.updateAuthKey(keyData)
            } catch {
                self.keyStatusMessage = "Failed to update BLE auth key: \(error.localizedDescription)"
                presentAlert(self.keyStatusMessage!)
                return false
            }
        }

        let keychainNote = persistKeyToKeychain(keyData)
        self.currentKeyHex = OuraAuthCrypto.dataToHexString(keyData)
        self.importKeyInput = ""
        self.keyStatusMessage = "16-byte cryptographic key imported successfully\(keychainNote)."
        await diagnosticLogger.log(.app, level: .info, "Imported 16-byte AES-128 auth key\(keychainNote)")
        presentAlert(self.keyStatusMessage!)
        return true
    }

    /// Generates a new random 16-byte key, updates `BLEEngine`, and persists to Keychain.
    @discardableResult
    public func generateRandomKey() async -> Bool {
        do {
            let newKey = try OuraAuthCrypto.generateRandomKey()
            if let engine = bleEngine {
                try await engine.updateAuthKey(newKey)
            }
            let keychainNote = persistKeyToKeychain(newKey)
            let hex = OuraAuthCrypto.dataToHexString(newKey)
            self.currentKeyHex = hex
            self.keyStatusMessage = "Generated new random 16-byte pairing key\(keychainNote)."
            await diagnosticLogger.log(.app, level: .info, "Generated random 16-byte AES-128 auth key\(keychainNote)")
            presentAlert(self.keyStatusMessage!)
            return true
        } catch {
            self.keyStatusMessage = "Failed to generate key: \(error.localizedDescription)"
            presentAlert(self.keyStatusMessage!)
            return false
        }
    }

    /// Factory-Reset Provisioning Flow (`Packet 0x24`): writes a 16-byte AES-128 key to a connected ring
    /// and saves it to Keychain on success.
    @discardableResult
    public func provisionKeyToRing(generateNew: Bool = false) async -> Bool {
        guard let engine = bleEngine else {
            self.keyStatusMessage = "Cannot provision key (0x24): BLE engine unavailable."
            presentAlert(self.keyStatusMessage!)
            return false
        }

        isProvisioningKey = true
        defer { isProvisioningKey = false }

        let keyData: Data
        do {
            if generateNew {
                keyData = try OuraAuthCrypto.generateRandomKey()
            } else if let parsed = OuraAuthCrypto.hexStringToData(currentKeyHex), parsed.count == 16 {
                keyData = parsed
            } else {
                keyData = await engine.currentAuthKey()
            }
        } catch {
            self.keyStatusMessage = "Failed to prepare key for 0x24 provisioning: \(error.localizedDescription)"
            presentAlert(self.keyStatusMessage!)
            return false
        }

        do {
            try await engine.provisionAuthKey(keyData)
            let keychainNote = persistKeyToKeychain(keyData)
            self.currentKeyHex = OuraAuthCrypto.dataToHexString(keyData)
            self.keyStatusMessage = "Provisioned 16-byte key to ring via Packet 0x24\(keychainNote)."
            await diagnosticLogger.log(.app, level: .info, "Provisioned AES-128 key via Packet 0x24\(keychainNote)")
            presentAlert(self.keyStatusMessage!)
            return true
        } catch {
            self.keyStatusMessage = "Key provisioning (0x24) failed: \(error.localizedDescription)"
            await diagnosticLogger.log(.app, level: .error, "Packet 0x24 provisioning failed: \(error.localizedDescription)")
            presentAlert(self.keyStatusMessage!)
            return false
        }
    }

    private func persistKeyToKeychain(_ keyData: Data) -> String {
        do {
            try keyStore.saveKey(keyData)
            return " and saved to Keychain"
        } catch {
            diagnosticLogger.logAsync(
                .app,
                level: .warning,
                "Keychain persistence unavailable (\(error.localizedDescription)); key active in memory"
            )
            return " (Keychain unavailable; active in memory)"
        }
    }

    // MARK: - Local Diagnostic Logs & Raw Event Tag Inspector

    public func loadDiagnostics() async {
        self.diagnosticEntries = await diagnosticLogger.entries(subsystem: selectedLogSubsystem)
        self.diagnosticExportText = await diagnosticLogger.exportText(subsystem: selectedLogSubsystem)
        self.rawTagSummaries = (try? await database.fetchRawTagSummaries()) ?? []
        self.recentRawEvents = (try? await database.fetchRecentRawEvents(limit: 50)) ?? []
    }

    public func clearDiagnostics() async {
        await diagnosticLogger.clear()
        self.diagnosticEntries = []
        self.diagnosticExportText = ""
    }

    public func selectLogSubsystem(_ subsystem: DiagnosticLogger.Subsystem?) async {
        self.selectedLogSubsystem = subsystem
        self.diagnosticEntries = await diagnosticLogger.entries(subsystem: subsystem)
        self.diagnosticExportText = await diagnosticLogger.exportText(subsystem: subsystem)
    }

    // MARK: - Data Export Serialization

    public func exportBiometricsToCSV() async -> String {
        isExporting = true
        defer { isExporting = false }

        do {
            let samples = try await database.fetchBiometrics(from: 0, to: Int64.max)
            var csv = "timestamp_ms,heart_rate_bpm,rmssd_ms,motion_intensity,signal_quality\n"
            for s in samples {
                csv.append("\(s.timestamp),\(s.heartRateBpm),\(s.rmssdMs),\(s.motionIntensity),\(s.ppgSignalQuality)\n")
            }
            self.exportedDataString = csv
            self.exportFormat = "CSV"
            return csv
        } catch {
            return "timestamp_ms,heart_rate_bpm,rmssd_ms,motion_intensity,signal_quality\n"
        }
    }

    public func exportEvaluationsToJSON() async -> String {
        isExporting = true
        defer { isExporting = false }

        do {
            let evals = try await database.fetchAllDailyEvaluations()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(evals), let jsonString = String(data: data, encoding: .utf8) {
                self.exportedDataString = jsonString
                self.exportFormat = "JSON"
                return jsonString
            }
            return "[]"
        } catch {
            return "[]"
        }
    }

    private func presentAlert(_ message: String) {
        self.alertMessage = message
        self.showAlert = true
    }
}
