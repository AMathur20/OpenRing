import SwiftUI
import OpenRingCore
import OpenRingStorage
import OpenRingAI
import OpenRingUI
#if canImport(UIKit)
import UIKit
#endif

/// OpenRing iOS & macOS Application Entry Point (DEC-001, DEC-018).
@main
struct OpenRingApp: App {

    @Environment(\.scenePhase) private var scenePhase

    // Core Actors & Services
    private let diagnosticLogger: DiagnosticLogger
    private let keyStore: KeychainAuthKeyStore
    private let database: DatabaseService
    private let bleEngine: BLEEngine
    private let syncCoordinator: SyncCoordinator
    private let evaluationEngine: DailyEvaluationEngine
    private let inferenceService: LLMInferenceService

    init() {
        let logger = DiagnosticLogger.shared
        self.diagnosticLogger = logger

        let store = KeychainAuthKeyStore()
        self.keyStore = store

        do {
            // 1. Initialize SQLite Database in WAL mode with shared diagnostic logging
            let db = try DatabaseService(inMemory: false, logger: logger)
            self.database = db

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
                lastRingUUIDDefaultsKey: "org.openring.ble.lastRingUUID"
            )
            self.bleEngine = ble

            // 3. Initialize Daily Evaluation Engine & Sync Coordinator
            let evalEngine = DailyEvaluationEngine(database: db)
            self.evaluationEngine = evalEngine

            let coordinator = SyncCoordinator(
                database: db,
                evaluationEngine: evalEngine,
                logger: logger
            )
            self.syncCoordinator = coordinator

            // 4. Initialize Honest Simulated Edge AI Backend for v0.1-testable (Phase 6B defers llama.cpp)
            let backend = MockInferenceBackend(isLoadedInitially: true)
            let infService = LLMInferenceService(
                backend: backend,
                database: db,
                isForeground: true,
                logger: logger
            )
            self.inferenceService = infService

            logger.logAsync(.app, level: .info, "Initialized OpenRing v0.1-testable with MockInferenceBackend")

            // 5. Connect BLE event stream to SyncCoordinator immediately before BLE events arrive
            Task {
                await coordinator.startSync(from: ble.events)
            }
        } catch {
            fatalError("Failed to initialize OpenRing core subsystem: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            MainTabView(
                database: database,
                bleEngine: bleEngine,
                inferenceService: inferenceService,
                syncCoordinator: syncCoordinator,
                keyStore: keyStore,
                diagnosticLogger: diagnosticLogger
            )
            .task {
                // Initialize CBCentralManager on startup so iOS prompts for Bluetooth permission
                await bleEngine.start()
                _ = await bleEngine.reconnectLastRing()
                await inferenceService.setForeground(scenePhase == .active)
            }
            .onChange(of: scenePhase) { _, newPhase in
                let isForeground = (newPhase == .active)
                Task {
                    await diagnosticLogger.log(
                        .app,
                        level: .info,
                        "ScenePhase changed to \(String(describing: newPhase)) (isForeground=\(isForeground))"
                    )
                    await inferenceService.setForeground(isForeground)
                    if isForeground {
                        _ = await bleEngine.reconnectLastRing()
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
                    await inferenceService.unloadModel()
                }
            }
            #endif
            #if os(macOS)
            .frame(minWidth: 700, minHeight: 600)
            #endif
        }
    }
}
