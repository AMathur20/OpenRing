import SwiftUI
import OpenRingCore
import OpenRingStorage
import OpenRingAI
import OpenRingUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(UIKit)
/// Lightweight UIKit AppDelegate bridging CoreBluetooth `willRestoreState` background launches
/// and bounded `UIBackgroundTaskIdentifier` lifecycles into `OpenRingApp` (`v1.0`, FR-BLE-02).
@MainActor
final class OpenRingAppDelegate: NSObject, UIApplicationDelegate {
    private var activeBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var onExpiration: (@MainActor () -> Void)?
    private(set) var launchedForBluetoothRestoration: Bool = false

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if let restoredCentralIDs = launchOptions?[.bluetoothCentrals] as? [String],
           !restoredCentralIDs.isEmpty {
            launchedForBluetoothRestoration = true
            DiagnosticLogger.shared.logAsync(
                .ble,
                level: .info,
                "iOS cold-launched app in background for CoreBluetooth restoration: \(restoredCentralIDs.joined(separator: ", "))"
            )
            beginBoundedBackgroundSyncTask()
        }
        return true
    }

    func beginBoundedBackgroundSyncTask(onExpiration: (@MainActor () -> Void)? = nil) {
        if let onExpiration {
            self.onExpiration = onExpiration
        }
        guard activeBackgroundTaskID == .invalid else { return }
        activeBackgroundTaskID = UIApplication.shared.beginBackgroundTask(
            withName: "org.openring.ble.backgroundSync"
        ) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onExpiration?()
                self.endBoundedBackgroundSyncTask()
            }
        }
    }

    func endBoundedBackgroundSyncTask() {
        guard activeBackgroundTaskID != .invalid else { return }
        let taskID = activeBackgroundTaskID
        activeBackgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(taskID)
    }
}
#endif

/// OpenRing iOS & macOS Application Entry Point (DEC-001, DEC-018, FR-BLE-02).
@main
struct OpenRingApp: App {

    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(OpenRingAppDelegate.self) private var appDelegate
    #endif

    private struct CoreSubsystem {
        let database: DatabaseService
        let bleEngine: BLEEngine
        let syncCoordinator: SyncCoordinator
        let evaluationEngine: DailyEvaluationEngine
        let inferenceService: LLMInferenceService
        let modelDownloadManager: ModelDownloadManager
    }

    @Environment(\.scenePhase) private var scenePhase

    // Core Actors & Services
    private let diagnosticLogger: DiagnosticLogger
    private let keyStore: KeychainAuthKeyStore
    private let subsystem: CoreSubsystem?
    private let databaseInitError: String?

    init() {
        let logger = DiagnosticLogger.shared
        self.diagnosticLogger = logger

        let store = KeychainAuthKeyStore()
        self.keyStore = store

        do {
            // 1. Initialize SQLite Database in WAL mode with shared diagnostic logging
            let db = try DatabaseService(inMemory: false, logger: logger)

            // 2. Load persisted 16-byte AES-128 key from Keychain, falling back gracefully if unavailable
            let authKey: Data
            do {
                let loaded = try store.loadOrCreateKey()
                authKey = loaded.key
                logger.logAsync(
                    .app,
                    level: .info,
                    loaded.isNewlyGenerated
                        ? "Generated and stored new 16-byte AES-128 auth key in Keychain"
                        : "Loaded persisted 16-byte AES-128 auth key from Keychain"
                )
            } catch {
                authKey = (try? OuraAuthCrypto.generateRandomKey()) ?? Data(repeating: 0x01, count: 16)
                logger.logAsync(
                    .app,
                    level: .warning,
                    "Keychain unavailable on launch (\(error.localizedDescription)); using ephemeral fallback AES-128 key"
                )
            }

            let ble = BLEEngine(
                authKey: authKey,
                logger: logger,
                syncCursorDefaultsKey: "org.openring.ble.lastSyncedRingTimestamp",
                lastRingUUIDDefaultsKey: "org.openring.ble.lastRingUUID",
                autoSyncOnConnect: true
            )

            // 3. Initialize Daily Evaluation Engine & Sync Coordinator
            let evalEngine = DailyEvaluationEngine(database: db)

            let coordinator = SyncCoordinator(
                database: db,
                evaluationEngine: evalEngine,
                logger: logger
            )

            // 4. Initialize Edge AI Inference Service & On-Device Model Download Manager (Phase 6B: Qwen3 Metal + Mock Fallback)
            // Start with actual UIApplication foreground state so background CoreBluetooth wakes never load Metal weights (FR-BLE-02).
            let initialIsForeground: Bool
            #if canImport(UIKit)
            initialIsForeground = UIApplication.shared.applicationState == .active
            #else
            initialIsForeground = true
            #endif
            let fallbackBackend = MockInferenceBackend(isLoadedInitially: true)
            let infService = LLMInferenceService(
                backend: fallbackBackend,
                database: db,
                isForeground: initialIsForeground,
                logger: logger
            )
            let downloadManager = ModelDownloadManager()
            downloadManager.onActiveModelChanged = { [infService] descriptor, fileURL in
                await infService.configureActiveModel(descriptor: descriptor, fileURL: fileURL)
            }

            self.subsystem = CoreSubsystem(
                database: db,
                bleEngine: ble,
                syncCoordinator: coordinator,
                evaluationEngine: evalEngine,
                inferenceService: infService,
                modelDownloadManager: downloadManager
            )
            self.databaseInitError = nil

            logger.logAsync(.app, level: .info, "Initialized OpenRing v1.0 (1.0.0) with dynamic Edge AI runtime (isForeground=\(initialIsForeground))")

            // 5. Connect BLE event stream to SyncCoordinator and start CBCentralManager immediately so
            // iOS background `willRestoreState` handoffs never wait for SwiftUI `.task` (FR-BLE-02).
            Task {
                await coordinator.startSync(from: ble.events)
                await ble.setBackgroundMode(!initialIsForeground)
                await ble.start(restoreIdentifier: "OpenRingCentralRestoreID")
            }
        } catch {
            self.subsystem = nil
            self.databaseInitError = error.localizedDescription
            logger.logAsync(.app, level: .error, "Failed to initialize OpenRing SQLite database: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        WindowGroup {
            if let subsystem {
                MainTabView(
                    database: subsystem.database,
                    bleEngine: subsystem.bleEngine,
                    inferenceService: subsystem.inferenceService,
                    syncCoordinator: subsystem.syncCoordinator,
                    keyStore: keyStore,
                    modelDownloadManager: subsystem.modelDownloadManager,
                    diagnosticLogger: diagnosticLogger
                )
                .task {
                    // Wire bounded background BLE sync completion & iOS expiration handling (FR-BLE-02)
                    #if canImport(UIKit)
                    appDelegate.beginBoundedBackgroundSyncTask { [subsystem] in
                        Task {
                            await subsystem.bleEngine.handleBackgroundTaskExpiring()
                            try? await subsystem.database.checkpointWAL()
                        }
                    }
                    await subsystem.bleEngine.setBackgroundSyncCompletionHandler { [subsystem, diagnosticLogger] telemetry in
                        // Allow SyncCoordinator debounce/persistence to settle before WAL checkpoint
                        try? await Task.sleep(for: .milliseconds(350))
                        try? await subsystem.database.checkpointWAL()
                        let rssText = ProcessMemorySampler.formattedBytes(
                            ProcessMemorySampler.currentPhysicalFootprintBytes()
                        )
                        await diagnosticLogger.log(
                            .ble,
                            level: .info,
                            "Background BLE sync finalized: outcome=\(telemetry.lastOutcome), events=\(telemetry.lastEventsDrained), ram=\(rssText)"
                        )
                        await MainActor.run {
                            appDelegate.endBoundedBackgroundSyncTask()
                        }
                    }
                    if scenePhase == .active {
                        appDelegate.endBoundedBackgroundSyncTask()
                    }
                    #endif

                    // Activate any previously downloaded Qwen3 GGUF model (or fall back seamlessly to MockInferenceBackend)
                    await subsystem.inferenceService.configureActiveModel(
                        descriptor: subsystem.modelDownloadManager.activeModelDescriptor(),
                        fileURL: subsystem.modelDownloadManager.activeModelFileURL()
                    )
                    // Ensure CBCentralManager is started and reconnect last ring when foregrounded
                    await subsystem.bleEngine.start(restoreIdentifier: "OpenRingCentralRestoreID")
                    let isActive = (scenePhase == .active)
                    await subsystem.bleEngine.setBackgroundMode(!isActive)
                    await subsystem.inferenceService.setForeground(isActive)
                    if isActive {
                        _ = await subsystem.bleEngine.reconnectLastRing()
                        Task {
                            _ = await subsystem.inferenceService.preloadModelIfAwaitingOvernightData()
                        }
                    }
                }
                .task {
                    await runOneTimeRawReprocessIfNeeded(
                        database: subsystem.database,
                        syncCoordinator: subsystem.syncCoordinator
                    )
                }
                .onChange(of: scenePhase) { _, newPhase in
                    let isForeground = (newPhase == .active)
                    Task {
                        await diagnosticLogger.log(
                            .app,
                            level: .info,
                            "ScenePhase changed to \(String(describing: newPhase)) (isForeground=\(isForeground))"
                        )
                        await subsystem.bleEngine.setBackgroundMode(!isForeground)
                        await subsystem.inferenceService.setForeground(isForeground)
                        if isForeground {
                            #if canImport(UIKit)
                            appDelegate.endBoundedBackgroundSyncTask()
                            #endif
                            _ = await subsystem.bleEngine.reconnectLastRing()
                            if !(await subsystem.inferenceService.isWorkoutActive) {
                                Task {
                                    _ = await subsystem.inferenceService.preloadModelIfAwaitingOvernightData()
                                }
                            }
                        } else {
                            // Flush WAL on background transition so restored/locked wakes start clean
                            try? await subsystem.database.checkpointWAL()
                        }
                    }
                }
                #if canImport(UIKit)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    Task {
                        await diagnosticLogger.log(
                            .app,
                            level: .warning,
                            "Received iOS didReceiveMemoryWarningNotification; unloading AI model"
                        )
                        await subsystem.inferenceService.unloadModel(reason: .memoryWarning)
                    }
                }
                #endif
                #if os(macOS)
                .frame(minWidth: 700, minHeight: 600)
                #endif
            } else {
                DatabaseRecoveryView(errorMessage: databaseInitError ?? "Unknown SQLite initialization failure.")
                    #if os(macOS)
                    .frame(minWidth: 500, minHeight: 400)
                    #endif
            }
        }
    }

    /// Runs a one-time local raw-packet reprocessing pass on upgrade to heal/rebuild sleep episodes,
    /// evaluations, activity intervals, and SpO2 samples whenever stored raw packets exist (v10 backfills
    /// archived 0x6F/0x70 SpO2 & Gen 3 v0.9 tags while preserving existing AI syntheses, 0x6A respiratory
    /// rate, and workout_sessions untouched).
    private func runOneTimeRawReprocessIfNeeded(
        database: DatabaseService,
        syncCoordinator: SyncCoordinator
    ) async {
        let defaultsKey = "org.openring.rawReprocessVersion"
        let targetVersion = 10
        guard UserDefaults.standard.integer(forKey: defaultsKey) < targetVersion else { return }

        do {
            let stats = try await database.fetchDatabaseStats()
            guard stats.rawPacketCount > 0 else { return }

            await diagnosticLogger.log(
                .app,
                level: .info,
                "Starting one-time v\(targetVersion) raw packet reprocess (\(stats.rawPacketCount) raw packets, \(stats.sleepCount) existing sleep episodes)"
            )
            let summary = try await syncCoordinator.reprocessStoredRawPackets()
            await diagnosticLogger.log(
                .app,
                level: .info,
                "Completed one-time v\(targetVersion) raw reprocess: scanned=\(summary.rawPacketsScanned), sleepEpisodes=\(summary.sleepEpisodesSynthesized), dailyEvaluations=\(summary.dailyEvaluationsUpdated), activityIntervals=\(summary.activityIntervalsUpdated)"
            )
            UserDefaults.standard.set(targetVersion, forKey: defaultsKey)
        } catch {
            await diagnosticLogger.log(
                .app,
                level: .error,
                "One-time v\(targetVersion) raw packet reprocess failed: \(error.localizedDescription)"
            )
        }
    }
}

private struct DatabaseRecoveryView: View {
    let errorMessage: String
    @State private var copiedError: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 52))
                    .foregroundColor(Theme.critical)

                Text("Local Storage Unavailable")
                    .font(.title2)
                    .fontWeight(.bold)
                    .foregroundColor(.primary)

                Text("OpenRing could not open its local SQLite WAL database. Your biometric data remains strictly on this device and was not transmitted anywhere.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)

                Text(errorMessage)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(Theme.critical)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.critical.opacity(0.1))
                    .cornerRadius(10)
                    .textSelection(.enabled)

                Button {
                    copyError()
                    copiedError = true
                } label: {
                    Label(copiedError ? "Error Details Copied" : "Copy Error Details", systemImage: "doc.on.doc")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.nominal)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }

                Text("Try restarting OpenRing or checking available device storage. If the issue persists after an OS update, reinstalling the app recreates the local store.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("OpenRing Recovery")
        }
    }

    private func copyError() {
        #if canImport(UIKit)
        UIPasteboard.general.string = errorMessage
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(errorMessage, forType: .string)
        #endif
    }
}
