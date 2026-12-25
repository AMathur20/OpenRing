import SwiftUI
import OpenRingCore
import OpenRingStorage
import OpenRingAI

/// MainActor-isolated ViewModel coordinating Settings, BLE controls, Dual Auth Keys,
/// Diagnostics, Database Maintenance, and File-Based Data Exports (Tab 4, DEC-018, DEC-021).
@MainActor
public final class SettingsViewModel: ObservableObject {

    // MARK: - Preview Limits

    /// Maximum lines rendered inside the SwiftUI export preview sheet to prevent UI freezes on large exports.
    public static let maxExportPreviewLines: Int = 200
    /// Maximum UTF-8 bytes rendered inside the SwiftUI export preview sheet.
    public static let maxExportPreviewBytes: Int = 16_384

    // MARK: - Published Properties

    // BLE & Hardware
    @Published public private(set) var bleState: BLEConnectionState = .disconnected
    @Published public private(set) var discoveredRings: [DiscoveredRing] = []
    @Published public private(set) var connectedRingName: String?
    @Published public private(set) var ringBatteryLevel: Int?
    @Published public private(set) var isRingCharging: Bool = false
    @Published public private(set) var firmwareVersion: String?
    @Published public private(set) var isScanning: Bool = false
    @Published public var isSyncing: Bool = false
    @Published public var syncProgressText: String? = nil
    @Published public private(set) var lastSyncSummary: String?

    // Gen 3 Ring Features (0x2F 0x20 / 0x2F 0x22)
    @Published public private(set) var ringFeatureStatuses: [RingFeatureStatus] = []
    @Published public private(set) var isRefreshingFeatures: Bool = false
    @Published public private(set) var isUpdatingSpO2Mode: Bool = false
    @Published public var featureStatusError: String? = nil

    /// Whether Overnight SpO2 (`0x04`) is currently reported enabled by the ring.
    public var isSpO2SensingEnabled: Bool {
        ringFeatureStatuses.first(where: { $0.feature == .spo2 })?.isEnabled ?? false
    }

    /// Convenience alias for `ringBatteryLevel`.
    public var batteryPercent: Int? { ringBatteryLevel }

    /// Whether the ring currently has an active BLE connection.
    public var isConnected: Bool {
        if case .connected = bleState {
            return true
        }
        return false
    }

    /// Whether the ring currently has an authenticated BLE connection ready for protected GATT commands.
    public var isConnectedAndAuthenticated: Bool {
        if case .connected(let authenticated) = bleState {
            return authenticated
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
    @Published public private(set) var totalActivityIntervals: Int = 0
    @Published public private(set) var totalWorkouts: Int = 0
    @Published public private(set) var totalSpO2Samples: Int = 0
    @Published public var totalRawPackets: Int = 0
    @Published public var isReprocessingRawData: Bool = false
    @Published public private(set) var databaseSizeKB: Int = 0
    @Published public private(set) var databaseProtectionLevel: String = "Apple Data Protection"
    @Published public private(set) var backgroundSyncSummary: String = "Idle (0 wakes)"
    @Published public private(set) var lastDatabaseError: String?
    @Published public private(set) var zeroNetworkVerified: Bool = true
    @Published public private(set) var networkPostureHeadline: String = "Zero-Telemetry Biometric Air-Gap"
    @Published public private(set) var networkPostureDetail: String = "Offline-First Architecture — Zero-Telemetry Biometric Air-Gap Verified (User-Triggered GGUF Download Only)"

    // Edge AI Backend Status
    @Published public private(set) var aiModelTag: String = "Unavailable"
    @Published public private(set) var aiBackendDisplayName: String = "No AI Backend Configured"
    @Published public private(set) var aiIsSimulated: Bool = true
    @Published public private(set) var aiIsLoaded: Bool = false
    @Published public private(set) var activeEdgeModelDescriptor: EdgeModelDescriptor? = nil
    @Published public private(set) var isRuntimeCompiledWithLlamaCpp: Bool = LlamaCppBackend.isRuntimeCompiledWithLlamaCpp
    @Published public private(set) var lastPerformanceMetrics: InferencePerformanceMetrics? = nil
    @Published public private(set) var currentMemoryFootprintFormatted: String = ProcessMemorySampler.formattedBytes(
        ProcessMemorySampler.currentPhysicalFootprintBytes()
    )

    /// Convenience alias for `aiIsSimulated`.
    public var isSimulatedBackend: Bool { aiIsSimulated }

    /// Concise summary displayed on top-level Settings → Edge AI Engine row.
    public var compactEdgeAIEngineSummary: String {
        if !aiIsSimulated {
            if let descriptor = activeEdgeModelDescriptor {
                switch descriptor.tier {
                case .standard: return "On-Device · Qwen3-4B"
                case .compact: return "On-Device · Qwen3-1.7B"
                }
            }
            return "On-Device · \(aiModelTag)"
        }
        return "Simulated Fallback · Download Qwen3"
    }

    // Diagnostics & Raw Event Tag Inspector
    @Published public private(set) var diagnosticEntries: [DiagnosticEntry] = []
    @Published public private(set) var rawTagSummaries: [RawTagSummary] = []
    @Published public private(set) var recentRawEvents: [RawIngestionRecord] = []
    @Published public var selectedLogSubsystem: DiagnosticLogger.Subsystem? = nil
    @Published public private(set) var diagnosticExportText: String = ""
    @Published public private(set) var rawTagReportFileURL: URL? = nil
    @Published public var isRunningWorkoutProbe: Bool = false
    @Published public var workoutProbeStatus: String? = nil
    @Published public private(set) var workoutProbeFileURL: URL? = nil

    // Export Status & Sheet Controls
    @Published public var showingKeyImportSheet: Bool = false
    @Published public var showingExportSheet: Bool = false
    @Published public var showingDiagnosticsSheet: Bool = false
    @Published public var showingOnboardingSheet: Bool = false
    @Published public private(set) var exportedDataString: String?
    @Published public private(set) var exportFileURL: URL?
    @Published public private(set) var exportPreviewText: String = ""
    @Published public private(set) var exportTitle: String = "Export"
    @Published public private(set) var exportIsTruncated: Bool = false
    @Published public private(set) var isExporting: Bool = false
    @Published public private(set) var exportFormat: String = "CSV"
    @Published public var exportErrorMessage: String? = nil

    // Alerts & Messages
    @Published public var alertMessage: String?
    @Published public var showAlert: Bool = false

    // MARK: - Dependencies

    public let modelDownloadManager: ModelDownloadManager
    private let database: DatabaseService
    private let bleEngine: BLEEngine?
    private let keyStore: any AuthKeyStoring
    private let syncCoordinator: SyncCoordinator?
    private let inferenceService: LLMInferenceService?
    private let diagnosticLogger: DiagnosticLogger
    private var bleObservationTasks: [Task<Void, Never>] = []
    private var runtimeSnapshotTask: Task<Void, Never>?
    private var lastWorkoutProbeReportText: String?

    // MARK: - Initialization

    public init(
        database: DatabaseService,
        bleEngine: BLEEngine? = nil,
        keyStore: any AuthKeyStoring = KeychainAuthKeyStore(),
        syncCoordinator: SyncCoordinator? = nil,
        inferenceService: LLMInferenceService? = nil,
        modelDownloadManager: ModelDownloadManager = ModelDownloadManager(),
        diagnosticLogger: DiagnosticLogger = .shared
    ) {
        self.database = database
        self.bleEngine = bleEngine
        self.keyStore = keyStore
        self.syncCoordinator = syncCoordinator
        self.inferenceService = inferenceService
        self.modelDownloadManager = modelDownloadManager
        self.diagnosticLogger = diagnosticLogger
    }

    deinit {
        for task in bleObservationTasks {
            task.cancel()
        }
        runtimeSnapshotTask?.cancel()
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
            self.totalActivityIntervals = stats.activityCount
            self.totalWorkouts = stats.workoutCount
            self.totalSpO2Samples = stats.spo2Count
            self.totalRawPackets = stats.rawPacketCount
            self.databaseSizeKB = stats.sizeKB
            if !stats.protectionLevel.isEmpty {
                self.databaseProtectionLevel = stats.protectionLevel
            }
            self.lastDatabaseError = nil
        } catch {
            let message = "Failed to refresh database statistics: \(error.localizedDescription)"
            self.lastDatabaseError = message
            await diagnosticLogger.log(.database, level: .error, message)
        }
        if let engine = bleEngine {
            let bg = await engine.currentBackgroundSyncTelemetry()
            if bg.wakeCount == 0 {
                self.backgroundSyncSummary = "Idle (0 wakes)"
            } else {
                let dur = bg.lastDurationSeconds.map { String(format: "%.1fs", $0) } ?? "—"
                self.backgroundSyncSummary = "\(bg.lastOutcome) • \(bg.wakeCount) wake\(bg.wakeCount == 1 ? "" : "s") (\(bg.lastEventsDrained) ev, \(dur))"
            }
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
        } else {
            do {
                if let persisted = try keyStore.loadKey() {
                    self.currentKeyHex = OuraAuthCrypto.dataToHexString(persisted)
                }
            } catch {
                await diagnosticLogger.log(
                    .app,
                    level: .warning,
                    "Failed to load persisted auth key from key store: \(error.localizedDescription)"
                )
            }
        }
    }

    public func loadAIStatus() async {
        guard let inferenceService else { return }
        let snapshot = await inferenceService.activeRuntimeSnapshot()
        applyRuntimeSnapshot(snapshot)
    }

    /// Subscribes to `LLMInferenceService.subscribeRuntimeSnapshots()` so Edge AI status stays
    /// live-synced across Settings with zero app restart when models download, activate, or delete.
    public func startObservingAIStatus() {
        guard runtimeSnapshotTask == nil, let inferenceService else { return }
        runtimeSnapshotTask = Task { [weak self] in
            let stream = await inferenceService.subscribeRuntimeSnapshots()
            for await snapshot in stream {
                guard !Task.isCancelled else { break }
                self?.applyRuntimeSnapshot(snapshot)
            }
        }
    }

    /// Cancels active Edge AI runtime snapshot subscription.
    public func stopObservingAIStatus() {
        runtimeSnapshotTask?.cancel()
        runtimeSnapshotTask = nil
    }

    /// Applies an `EdgeAIRuntimeSnapshot` directly to published Settings AI status properties.
    public func applyRuntimeSnapshot(_ snapshot: EdgeAIRuntimeSnapshot) {
        self.aiIsSimulated = snapshot.isSimulated
        self.aiModelTag = snapshot.modelTag
        self.aiBackendDisplayName = snapshot.backendDisplayName
        self.aiIsLoaded = snapshot.isLoaded
        self.activeEdgeModelDescriptor = snapshot.activeModelDescriptor
        self.isRuntimeCompiledWithLlamaCpp = snapshot.isRuntimeCompiledWithLlamaCpp
        self.lastPerformanceMetrics = snapshot.lastPerformanceMetrics
        refreshMemoryFootprint()
    }

    /// Samples current process physical memory footprint (`phys_footprint`) for live UI display.
    public func refreshMemoryFootprint() {
        self.currentMemoryFootprintFormatted = ProcessMemorySampler.formattedBytes(
            ProcessMemorySampler.currentPhysicalFootprintBytes()
        )
    }

    /// Prunes raw BLE packets older than `olderThanDays`, refreshes DB stats, and reports the result.
    @discardableResult
    public func pruneOldRawPackets(olderThanDays: Int = 30) async -> Int {
        do {
            let deleted = try await database.pruneRawPackets(olderThanDays: olderThanDays)
            await refreshDatabaseStats()
            await loadDiagnostics()
            let message: String
            if deleted > 0 {
                message = "Pruned \(deleted) raw packet\(deleted == 1 ? "" : "s") older than \(olderThanDays) days."
            } else {
                message = "No raw packets older than \(olderThanDays) days found to prune."
            }
            await diagnosticLogger.log(.database, level: .info, message)
            presentAlert(message)
            return deleted
        } catch {
            let message = "Failed to prune raw packets: \(error.localizedDescription)"
            self.lastDatabaseError = message
            await diagnosticLogger.log(.database, level: .error, message)
            presentAlert(message)
            return 0
        }
    }

    /// Re-decodes stored packets from `raw_ingestion_log` into biometrics, temperature, sleep episodes,
    /// and daily evaluations without duplicating raw rows, then refreshes DB stats and diagnostics.
    @discardableResult
    public func reprocessStoredRawPackets() async -> RawReprocessSummary? {
        guard !isReprocessingRawData else { return nil }
        guard let coordinator = syncCoordinator else {
            let message = "Cannot reprocess raw packets: sync coordinator is unavailable."
            await diagnosticLogger.log(.app, level: .warning, message)
            presentAlert(message)
            return nil
        }

        isReprocessingRawData = true
        defer { isReprocessingRawData = false }

        do {
            let summary = try await coordinator.reprocessStoredRawPackets()
            await refreshDatabaseStats()
            await loadDiagnostics()
            let episodeWord = summary.sleepEpisodesSynthesized == 1 ? "sleep episode" : "sleep episodes"
            let evalWord = summary.dailyEvaluationsUpdated == 1 ? "daily evaluation" : "daily evaluations"
            let activitySuffix = summary.activityIntervalsUpdated > 0
                ? ", \(summary.activityIntervalsUpdated) activity intervals"
                : ""
            let message = "Reprocessed \(summary.rawPacketsScanned) raw packets: \(summary.sleepEpisodesSynthesized) \(episodeWord), \(summary.dailyEvaluationsUpdated) \(evalWord)\(activitySuffix) updated."
            await diagnosticLogger.log(.sync, level: .info, message)
            presentAlert(message)
            return summary
        } catch {
            let message = "Failed to reprocess raw packets: \(error.localizedDescription)"
            self.lastDatabaseError = message
            await diagnosticLogger.log(.sync, level: .error, message)
            presentAlert(message)
            return nil
        }
    }

    // MARK: - BLE Observation

    /// Subscribes to `bleEngine.states`, `bleEngine.discoveredRings`, `bleEngine.telemetry`, and `bleEngine.syncStatuses`.
    public func startObservingBLE() {
        guard bleObservationTasks.isEmpty, let engine = bleEngine else { return }

        let stateTask = Task { [weak self] in
            let initialState = await engine.state
            self?.updateBLEState(initialState)
            for await state in engine.states {
                guard !Task.isCancelled else { break }
                self?.updateBLEState(state)
            }
        }
        let discoveryTask = Task { [weak self] in
            for await ring in engine.discoveredRings {
                guard !Task.isCancelled else { break }
                self?.recordDiscoveredRing(ring)
            }
        }
        let telemetryTask = Task { [weak self] in
            let initialTelemetry = await engine.currentTelemetry()
            self?.updateTelemetry(initialTelemetry)
            for await telemetry in engine.telemetry {
                guard !Task.isCancelled else { break }
                self?.updateTelemetry(telemetry)
            }
        }
        let syncStatusTask = Task { [weak self] in
            let initialSyncStatus = await engine.currentSyncStatus()
            self?.updateSyncStatus(initialSyncStatus)
            for await syncStatus in engine.syncStatuses {
                guard !Task.isCancelled else { break }
                self?.updateSyncStatus(syncStatus)
            }
        }
        let chargingTask = Task { [weak self] in
            let initialCharging = await engine.isRingCharging
            self?.updateChargingState(initialCharging)
            for await isCharging in engine.chargingStates {
                guard !Task.isCancelled else { break }
                self?.updateChargingState(isCharging)
            }
        }
        bleObservationTasks = [stateTask, discoveryTask, telemetryTask, syncStatusTask, chargingTask]
    }

    /// Cancels active BLE stream subscriptions.
    public func stopObservingBLE() {
        for task in bleObservationTasks {
            task.cancel()
        }
        bleObservationTasks.removeAll()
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
            if let pct = status.progressPercent {
                self.syncProgressText = "Syncing \(pct)%"
            } else {
                self.syncProgressText = "Syncing..."
            }
        } else {
            self.syncProgressText = nil
        }
    }

    public func updateChargingState(_ isCharging: Bool) {
        self.isRingCharging = isConnected ? isCharging : false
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
        if !isConnected {
            self.isRingCharging = false
            self.ringFeatureStatuses = []
            self.featureStatusError = nil
            self.isRefreshingFeatures = false
            self.isUpdatingSpO2Mode = false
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
        syncProgressText = "Syncing..."
        await diagnosticLogger.log(.app, level: .info, "User triggered unified 0x10 history + telemetry sync from Settings")
        await engine.syncDataAndTelemetry(includeFirmware: firmwareVersion == nil)
        let currentStatus = await engine.currentSyncStatus()
        updateSyncStatus(currentStatus)
    }

    public func requestFullHistoryResync() async {
        guard !isSyncing else { return }
        await syncCoordinator?.clearPersistedClockAnchor()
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

    /// Convenience alias for `requestFullHistoryResync()`.
    public func triggerFullResync() async {
        await requestFullHistoryResync()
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

    // MARK: - Gen 3 Ring Features (0x2F 0x20 / 0x2F 0x22)

    /// Queries live Gen 3 hardware feature statuses (`0x02`, `0x03`, `0x04`, `0x0B`, `0x0D`) over BLE.
    public func refreshRingFeatureStatuses() async {
        guard !isRefreshingFeatures else { return }
        guard isConnectedAndAuthenticated, let engine = bleEngine else {
            self.ringFeatureStatuses = []
            return
        }

        isRefreshingFeatures = true
        featureStatusError = nil
        defer { isRefreshingFeatures = false }

        do {
            let statuses = try await engine.queryAllFeatureStatuses()
            self.ringFeatureStatuses = statuses
            await diagnosticLogger.log(
                .ble,
                level: .info,
                "Refreshed \(statuses.count) Gen 3 ring feature statuses"
            )
        } catch {
            let message = "Failed to query Gen 3 ring features: \(error.localizedDescription)"
            self.featureStatusError = message
            await diagnosticLogger.log(.ble, level: .warning, message)
        }
    }

    /// Toggles opt-in Overnight SpO2 Sensing (`0x04`) via `0x2F 0x22 0x04 0x01/0x00` and verifies ring state.
    public func setSpO2SensingEnabled(_ enabled: Bool) async {
        guard !isUpdatingSpO2Mode else { return }
        guard isConnectedAndAuthenticated, let engine = bleEngine else {
            let message = "Connect and authenticate your Oura Ring to change Overnight SpO2 sensing."
            self.featureStatusError = message
            await diagnosticLogger.log(.ble, level: .warning, message)
            return
        }

        isUpdatingSpO2Mode = true
        defer { isUpdatingSpO2Mode = false }
        featureStatusError = nil

        let targetMode: OuraFeatureMode = enabled ? .automatic : .off
        do {
            let updated = try await engine.setFeatureMode(.spo2, mode: targetMode)
            var nextStatuses = ringFeatureStatuses
            if let existingIndex = nextStatuses.firstIndex(where: { $0.feature == .spo2 }) {
                nextStatuses[existingIndex] = updated
            } else {
                nextStatuses.append(updated)
                nextStatuses.sort { lhs, rhs in
                    let lIdx = OuraFeatureId.allCases.firstIndex(of: lhs.feature) ?? Int.max
                    let rIdx = OuraFeatureId.allCases.firstIndex(of: rhs.feature) ?? Int.max
                    return lIdx < rIdx
                }
            }
            self.ringFeatureStatuses = nextStatuses

            if updated.isEnabled != enabled {
                let message = "Ring firmware kept Overnight SpO2 sensing in \(updated.modeDisplayName) mode."
                self.featureStatusError = message
                await diagnosticLogger.log(.ble, level: .warning, message)
            } else {
                await diagnosticLogger.log(
                    .ble,
                    level: .info,
                    "Updated Overnight SpO2 sensing to \(updated.modeDisplayName)"
                )
            }
        } catch {
            let message = "Failed to update Overnight SpO2 sensing: \(error.localizedDescription)"
            self.featureStatusError = message
            await diagnosticLogger.log(.ble, level: .error, message)
        }
    }

    // MARK: - Dual AES-128 Key Flows with Keychain Persistence

    /// Validates 32 hex chars, updates `BLEEngine`, and persists to the active key store.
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

    /// Generates a new random 16-byte key, updates `BLEEngine`, and persists to the active key store.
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
    /// and saves it to the active key store on success.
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

        do {
            self.rawTagSummaries = try await database.fetchRawTagSummaries()
        } catch {
            self.rawTagSummaries = []
            await diagnosticLogger.log(.database, level: .error, "Failed to load raw tag summaries: \(error.localizedDescription)")
        }

        do {
            self.recentRawEvents = try await database.fetchRecentRawEvents(limit: 100)
        } catch {
            self.recentRawEvents = []
            await diagnosticLogger.log(.database, level: .error, "Failed to load recent raw events: \(error.localizedDescription)")
        }

        if rawTagSummaries.isEmpty && recentRawEvents.isEmpty {
            self.rawTagReportFileURL = nil
        } else {
            self.rawTagReportFileURL = rawTagInspectorShareFileURL()
        }
    }

    /// Formats a plain-text triage report of observed packet tags and recent raw payloads
    /// for clipboard copy or file sharing from the Raw Event Tag Inspector.
    public func formattedRawTagInspectorReport() -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        let bundleVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let effectiveVersion = bundleVersion ?? OpenRingVersion.appVersion
        let firmwareLabel = firmwareVersion ?? "Unknown"
        let batteryLabel = ringBatteryLevel.map { "\($0)%" } ?? "Unknown"
        let totalCount = max(totalRawPackets, rawTagSummaries.reduce(0) { $0 + $1.count })

        var lines: [String] = [
            "OpenRing Raw Event Tag Inspector Report",
            "App Version: \(effectiveVersion) (Release Tag: \(OpenRingVersion.releaseTag))",
            "Exported At: \(iso.string(from: Date()))",
            "Ring Firmware: \(firmwareLabel) | Battery: \(batteryLabel)",
            "Observed Tag Types: \(rawTagSummaries.count) | Total Raw Packets: \(totalCount)",
            "",
            "=== Observed Packet Tags (\(rawTagSummaries.count)) ==="
        ]

        if rawTagSummaries.isEmpty {
            lines.append("(none)")
        } else {
            for summary in rawTagSummaries {
                let tagHex = String(format: "0x%02X", summary.tag)
                let statusTag = summary.isRecognized ? "[Recognized]" : "[Unrecognized (.raw)]"
                let latestDate = Date(timeIntervalSince1970: Double(summary.latestReceivedMs) / 1000.0)
                lines.append("- \(tagHex) \(summary.tagName) \(statusTag) | \(summary.count)x | latest=\(iso.string(from: latestDate))")
                let hexText = summary.latestHexPreview.isEmpty ? "(empty payload)" : summary.latestHexPreview
                lines.append("  hex: \(hexText)")
            }
        }

        lines.append("")
        lines.append("=== Recent Raw Packets (\(recentRawEvents.count)) ===")

        if recentRawEvents.isEmpty {
            lines.append("(none)")
        } else {
            for event in recentRawEvents {
                let tagHex = String(format: "0x%02X", event.packetType)
                let receivedDate = Date(timeIntervalSince1970: Double(event.receivedTimestampMs) / 1000.0)
                let ringTsPart = event.ringTimestampDecisec.map { " | ringTs=\($0)" } ?? ""
                let hexText = event.hexPayload.isEmpty ? "(empty payload)" : event.hexPayload
                lines.append("- seq #\(event.sequenceId) | \(iso.string(from: receivedDate))\(ringTsPart) | \(tagHex) | \(hexText)")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes `formattedRawTagInspectorReport()` to a temporary `.txt` file for `ShareLink` export.
    public func rawTagInspectorShareFileURL() -> URL? {
        let report = formattedRawTagInspectorReport()
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("openring-raw-tags.txt")
        do {
            try report.write(to: tempURL, atomically: true, encoding: .utf8)
            return tempURL
        } catch {
            diagnosticLogger.logAsync(
                .app,
                level: .error,
                "Failed to write raw tag inspector report temp file: \(error.localizedDescription)"
            )
            return nil
        }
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

    // MARK: - File-Based Data Export Serialization

    public func exportBiometricsToCSV() async -> String {
        isExporting = true
        defer { isExporting = false }

        let header = "timestamp_ms,heart_rate_bpm,rmssd_ms,motion_intensity,signal_quality\n"
        do {
            let samples = try await database.fetchBiometrics(from: 0, to: Int64.max)
            var csv = header
            for s in samples {
                csv.append("\(s.timestamp),\(s.heartRateBpm),\(s.rmssdMs),\(s.motionIntensity),\(s.ppgSignalQuality)\n")
            }
            await finalizeExport(
                content: csv,
                filename: "openring-biometrics.csv",
                format: "CSV",
                title: "Biometric Samples (CSV)"
            )
            return csv
        } catch {
            let message = "Failed to export biometrics CSV: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: header,
                filename: "openring-biometrics.csv",
                format: "CSV",
                title: "Biometric Samples (CSV)"
            )
            return header
        }
    }

    public func exportTemperatureToCSV() async -> String {
        isExporting = true
        defer { isExporting = false }

        let header = "timestamp_ms,raw_celsius,baseline_offset_celsius\n"
        do {
            let records = try await database.fetchAllTemperatureRecords()
            var csv = header
            for r in records {
                csv.append("\(r.timestamp),\(r.rawCelsius),\(r.baselineOffsetCelsius)\n")
            }
            await finalizeExport(
                content: csv,
                filename: "openring-temperature.csv",
                format: "CSV",
                title: "Temperature Telemetry (CSV)"
            )
            return csv
        } catch {
            let message = "Failed to export temperature CSV: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: header,
                filename: "openring-temperature.csv",
                format: "CSV",
                title: "Temperature Telemetry (CSV)"
            )
            return header
        }
    }

    public func exportSleepEpisodesToJSON() async -> String {
        isExporting = true
        defer { isExporting = false }

        do {
            let episodes = try await database.fetchAllSleepEpisodes()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let jsonString: String
            if let data = try? encoder.encode(episodes), let encoded = String(data: data, encoding: .utf8) {
                jsonString = encoded
            } else {
                jsonString = "[]"
            }
            await finalizeExport(
                content: jsonString,
                filename: "openring-sleep-episodes.json",
                format: "JSON",
                title: "Sleep Episodes (JSON)"
            )
            return jsonString
        } catch {
            let message = "Failed to export sleep episodes JSON: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: "[]",
                filename: "openring-sleep-episodes.json",
                format: "JSON",
                title: "Sleep Episodes (JSON)"
            )
            return "[]"
        }
    }

    public func exportEvaluationsToJSON() async -> String {
        isExporting = true
        defer { isExporting = false }

        do {
            let evals = try await database.fetchAllDailyEvaluations()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let jsonString: String
            if let data = try? encoder.encode(evals), let encoded = String(data: data, encoding: .utf8) {
                jsonString = encoded
            } else {
                jsonString = "[]"
            }
            await finalizeExport(
                content: jsonString,
                filename: "openring-evaluations.json",
                format: "JSON",
                title: "Daily Evaluations (JSON)"
            )
            return jsonString
        } catch {
            let message = "Failed to export daily evaluations JSON: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: "[]",
                filename: "openring-evaluations.json",
                format: "JSON",
                title: "Daily Evaluations (JSON)"
            )
            return "[]"
        }
    }

    public func exportActivityToCSV() async -> String {
        isExporting = true
        defer { isExporting = false }

        let header = "timestampMs,metValue,estimatedSteps,activeSeconds,activeCalories,source\n"
        do {
            let intervals = try await database.fetchAllActivityIntervals()
            var csv = header
            for interval in intervals {
                csv.append("\(interval.timestampMs),\(interval.metValue),\(interval.estimatedSteps),\(interval.activeSeconds),\(interval.activeCalories),\(interval.source)\n")
            }
            await finalizeExport(
                content: csv,
                filename: "openring-activity.csv",
                format: "CSV",
                title: "Activity & Steps (CSV)"
            )
            return csv
        } catch {
            let message = "Failed to export activity CSV: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: header,
                filename: "openring-activity.csv",
                format: "CSV",
                title: "Activity & Steps (CSV)"
            )
            return header
        }
    }

    public func exportActivityToJSON() async -> String {
        isExporting = true
        defer { isExporting = false }

        do {
            let intervals = try await database.fetchAllActivityIntervals()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let jsonString: String
            if let data = try? encoder.encode(intervals), let encoded = String(data: data, encoding: .utf8) {
                jsonString = encoded
            } else {
                jsonString = "[]"
            }
            await finalizeExport(
                content: jsonString,
                filename: "openring-activity.json",
                format: "JSON",
                title: "Activity & Steps (JSON)"
            )
            return jsonString
        } catch {
            let message = "Failed to export activity JSON: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: "[]",
                filename: "openring-activity.json",
                format: "JSON",
                title: "Activity & Steps (JSON)"
            )
            return "[]"
        }
    }

    @discardableResult
    public func exportWorkoutsToCSV() async -> String {
        isExporting = true
        defer { isExporting = false }

        let header = "sessionId,activityType,status,startTime,endTime,activeDurationSeconds,pausedDurationSeconds,maxHrUsed,averageHeartRate,maxHeartRate,minHeartRate,sampleCount,zone1Seconds,zone2Seconds,zone3Seconds,zone4Seconds,zone5Seconds,estimatedCalories,source,notes\n"
        do {
            let sessions = try await database.fetchAllWorkoutSessions(includeIncomplete: false)
            var csv = header
            for s in sessions {
                let endTimeStr = s.endTime.map(String.init) ?? ""
                let fields: [String] = [
                    Self.escapeCSVField(s.sessionId),
                    Self.escapeCSVField(s.activityType.rawValue),
                    Self.escapeCSVField(s.status.rawValue),
                    String(s.startTime),
                    endTimeStr,
                    String(s.activeDurationSeconds),
                    String(s.pausedDurationSeconds),
                    String(s.maxHrUsed),
                    String(format: "%.1f", s.averageHeartRate),
                    String(s.maxHeartRate),
                    String(s.minHeartRate),
                    String(s.sampleCount),
                    String(s.zoneBreakdown.zone1Seconds),
                    String(s.zoneBreakdown.zone2Seconds),
                    String(s.zoneBreakdown.zone3Seconds),
                    String(s.zoneBreakdown.zone4Seconds),
                    String(s.zoneBreakdown.zone5Seconds),
                    String(format: "%.1f", s.estimatedCalories),
                    Self.escapeCSVField(s.source),
                    Self.escapeCSVField(s.notes ?? "")
                ]
                csv.append(fields.joined(separator: ",") + "\n")
            }
            await finalizeExport(
                content: csv,
                filename: "openring-workouts.csv",
                format: "CSV",
                title: "Workouts (CSV)"
            )
            return csv
        } catch {
            let message = "Failed to export workouts CSV: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: header,
                filename: "openring-workouts.csv",
                format: "CSV",
                title: "Workouts (CSV)"
            )
            return header
        }
    }

    @discardableResult
    public func exportWorkoutsToJSON() async -> String {
        isExporting = true
        defer { isExporting = false }

        do {
            let sessions = try await database.fetchAllWorkoutSessions(includeIncomplete: false)
            var bundles: [WorkoutExportBundle] = []
            bundles.reserveCapacity(sessions.count)
            for session in sessions {
                let samples = try await database.fetchWorkoutHRSamples(sessionId: session.sessionId)
                bundles.append(WorkoutExportBundle(session: session, samples: samples))
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let jsonString: String
            if let data = try? encoder.encode(bundles), let encoded = String(data: data, encoding: .utf8) {
                jsonString = encoded
            } else {
                jsonString = "[]"
            }
            await finalizeExport(
                content: jsonString,
                filename: "openring-workouts.json",
                format: "JSON",
                title: "Workouts (JSON)"
            )
            return jsonString
        } catch {
            let message = "Failed to export workouts JSON: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: "[]",
                filename: "openring-workouts.json",
                format: "JSON",
                title: "Workouts (JSON)"
            )
            return "[]"
        }
    }

    @discardableResult
    public func exportSpO2ToCSV() async -> String {
        isExporting = true
        defer { isExporting = false }

        let header = "timestampMs,date,spo2Percent,qualityOrFlags,tag\n"
        do {
            let samples = try await database.fetchAllSpO2Samples()
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = "yyyy-MM-dd"

            var csv = header
            for s in samples {
                let dateStr = formatter.string(from: Date(timeIntervalSince1970: Double(s.timestamp) / 1000.0))
                let tagHex = String(format: "0x%02X", s.tag)
                csv.append("\(s.timestamp),\(dateStr),\(String(format: "%.1f", s.spo2Percent)),\(s.qualityOrFlags),\(tagHex)\n")
            }
            await finalizeExport(
                content: csv,
                filename: "openring-spo2.csv",
                format: "CSV",
                title: "Overnight SpO2 (CSV)"
            )
            return csv
        } catch {
            let message = "Failed to export SpO2 CSV: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: header,
                filename: "openring-spo2.csv",
                format: "CSV",
                title: "Overnight SpO2 (CSV)"
            )
            return header
        }
    }

    @discardableResult
    public func exportDaytimeStressToCSV() async -> String {
        isExporting = true
        defer { isExporting = false }

        let header = "date,bucketStartMs,state,stressIndex,avgHrBpm,avgRmssdMs,tempDeltaC,sampleCount\n"
        do {
            let summaries = try await database.fetchDaytimeStressSummaries(from: "2000-01-01", to: "2099-12-31")
            var csv = header
            for summary in summaries {
                for bucket in summary.buckets {
                    let tempStr = bucket.temperatureDeltaC.map { String(format: "%.2f", $0) } ?? ""
                    csv.append("\(summary.dateString),\(bucket.bucketStartMs),\(bucket.state.rawValue),\(String(format: "%.1f", bucket.stressIndex)),\(String(format: "%.1f", bucket.averageHeartRate)),\(String(format: "%.1f", bucket.averageRmssd)),\(tempStr),\(bucket.sampleCount)\n")
                }
            }
            await finalizeExport(
                content: csv,
                filename: "openring-daytime-stress.csv",
                format: "CSV",
                title: "Daytime Stress (CSV)"
            )
            return csv
        } catch {
            let message = "Failed to export daytime stress CSV: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: header,
                filename: "openring-daytime-stress.csv",
                format: "CSV",
                title: "Daytime Stress (CSV)"
            )
            return header
        }
    }

    @discardableResult
    public func exportDaytimeStressToJSON() async -> String {
        isExporting = true
        defer { isExporting = false }

        do {
            let summaries = try await database.fetchDaytimeStressSummaries(from: "2000-01-01", to: "2099-12-31")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let jsonString: String
            if let data = try? encoder.encode(summaries), let encoded = String(data: data, encoding: .utf8) {
                jsonString = encoded
            } else {
                jsonString = "[]"
            }
            await finalizeExport(
                content: jsonString,
                filename: "openring-daytime-stress.json",
                format: "JSON",
                title: "Daytime Stress (JSON)"
            )
            return jsonString
        } catch {
            let message = "Failed to export daytime stress JSON: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            await finalizeExport(
                content: "[]",
                filename: "openring-daytime-stress.json",
                format: "JSON",
                title: "Daytime Stress (JSON)"
            )
            return "[]"
        }
    }

    private static func escapeCSVField(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    /// Generates a read-only Sleep Firmware Audit `.txt` comparing OpenRing computed nights against
    /// Gen 3 firmware summaries (`0x49`/`0x4C`/`0x4F`/`0x58`/`0x76`) and raw 30-second `0x5A` bursts.
    @discardableResult
    public func exportSleepFirmwareAuditToText() async -> String {
        isExporting = true
        defer { isExporting = false }

        do {
            let report = try await SleepFirmwareAuditBuilder.generateReport(from: database)
            await finalizeExport(
                content: report.formattedText,
                filename: "openring-sleep-audit.txt",
                format: "TXT",
                title: "Sleep Firmware Audit"
            )
            self.showingExportSheet = true
            await diagnosticLogger.log(
                .database,
                level: .info,
                "Generated Sleep Firmware Audit (nights=\(report.nightCount), firmwareSummaries=\(report.firmwareSummaryCount), bursts0x5A=\(report.rawPhaseBurstCount))"
            )
            return report.formattedText
        } catch {
            let message = "Failed to generate sleep firmware audit: \(error.localizedDescription)"
            await diagnosticLogger.log(.database, level: .error, message)
            presentAlert(message)
            return ""
        }
    }

    /// Runs the Gate 0 Gen 3 Workout HR (`0x22` / `0x2F 0x22`) diagnostic probe without mutating sync state,
    /// writes `openring-workout-probe.txt` for 1-tap sharing, and guarantees Exercise HR LED teardown.
    @discardableResult
    public func runWorkoutFeatureModeProbe(listenSeconds: Double = 45.0) async -> WorkoutFeatureProbeResult? {
        guard !isRunningWorkoutProbe else { return nil }
        isRunningWorkoutProbe = true
        exportErrorMessage = nil
        workoutProbeStatus = "Probing Gen 3 Exercise HR (0x22)..."
        defer { isRunningWorkoutProbe = false }

        guard let engine = bleEngine else {
            let message = "Cannot run Workout HR (0x22) probe: BLE engine is unavailable."
            self.workoutProbeStatus = nil
            self.exportErrorMessage = message
            await diagnosticLogger.log(.ble, level: .warning, message)
            presentAlert(message)
            return nil
        }

        do {
            let result = try await engine.runWorkoutFeatureModeProbe(listenSeconds: listenSeconds)
            await finalizeExport(
                content: result.reportText,
                filename: "openring-workout-probe.txt",
                format: "TXT",
                title: "Workout HR (0x22) Probe"
            )
            self.lastWorkoutProbeReportText = result.reportText
            self.workoutProbeFileURL = self.exportFileURL
            self.workoutProbeStatus = "Probe complete: \(result.rxCount) RX (\(result.unsolicitedPacketCount) unsolicited, \(result.polledPacketCount) polled)"
            self.showingExportSheet = true
            await diagnosticLogger.log(
                .ble,
                level: .info,
                "Workout HR (0x22) probe complete (tx=\(result.txCount), rx=\(result.rxCount), unsolicited=\(result.unsolicitedPacketCount), polled=\(result.polledPacketCount))"
            )
            return result
        } catch {
            let message = "Workout HR (0x22) probe failed: \(error.localizedDescription)"
            self.workoutProbeStatus = nil
            self.exportErrorMessage = message
            await diagnosticLogger.log(.ble, level: .error, message)
            presentAlert(message)
            return nil
        }
    }

    /// Re-opens the export preview sheet specifically for the most recent Workout HR (`0x22`) probe report.
    public func openWorkoutProbePreview() {
        if let reportText = lastWorkoutProbeReportText {
            self.exportedDataString = reportText
            self.exportFormat = "TXT"
            self.exportTitle = "Workout HR (0x22) Probe"
            self.exportFileURL = workoutProbeFileURL
            let (preview, truncated) = Self.cappedPreview(for: reportText, format: "TXT")
            self.exportPreviewText = preview
            self.exportIsTruncated = truncated
        }
        self.showingExportSheet = true
    }

    private func finalizeExport(content: String, filename: String, format: String, title: String) async {
        self.exportedDataString = content
        self.exportFormat = format
        self.exportTitle = title

        let (preview, truncated) = Self.cappedPreview(
            for: content,
            format: format,
            maxLines: Self.maxExportPreviewLines,
            maxBytes: Self.maxExportPreviewBytes
        )
        self.exportPreviewText = preview
        self.exportIsTruncated = truncated

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try content.write(to: tempURL, atomically: true, encoding: .utf8)
            self.exportFileURL = tempURL
        } catch {
            self.exportFileURL = nil
            await diagnosticLogger.log(
                .app,
                level: .error,
                "Failed to write export temp file '\(filename)': \(error.localizedDescription)"
            )
        }
    }

    internal static func cappedPreview(
        for content: String,
        format: String,
        maxLines: Int = maxExportPreviewLines,
        maxBytes: Int = maxExportPreviewBytes
    ) -> (preview: String, isTruncated: Bool) {
        guard !content.isEmpty else { return ("", false) }

        var lineCount = 0
        var byteCount = 0
        var cutIndex = content.endIndex
        var isTruncated = false

        var idx = content.startIndex
        while idx < content.endIndex {
            let ch = content[idx]
            let chBytes = ch.utf8.count
            if byteCount + chBytes > maxBytes {
                cutIndex = idx
                isTruncated = true
                break
            }
            byteCount += chBytes
            if ch == "\n" {
                lineCount += 1
                if lineCount >= maxLines {
                    let nextIdx = content.index(after: idx)
                    if nextIdx < content.endIndex {
                        cutIndex = nextIdx
                        isTruncated = true
                    }
                    break
                }
            }
            idx = content.index(after: idx)
        }

        if !isTruncated {
            return (content, false)
        }

        let prefixText = String(content[..<cutIndex]).trimmingCharacters(in: .newlines)
        let notice = "\n\n… (Preview truncated to first \(maxLines) lines / \(maxBytes / 1024) KB — full \(format) file will be shared)"
        return (prefixText + notice, true)
    }

    private func presentAlert(_ message: String) {
        self.alertMessage = message
        self.showAlert = true
    }
}
