import SwiftUI
import OpenRingCore
import OpenRingStorage
import OpenRingAI

@MainActor
public final class TabNavigationModel: ObservableObject {
    @Published public var selectedTab: Int = 0
    public init(selectedTab: Int = 0) {
        self.selectedTab = selectedTab
    }
}

/// Root 4-tab navigation shell for OpenRing (DEC-018).
public struct MainTabView: View {
    @StateObject private var dashboardVM: DashboardViewModel
    @StateObject private var sleepVM: SleepViewModel
    @StateObject private var coachVM: CoachViewModel
    @StateObject private var settingsVM: SettingsViewModel
    @StateObject private var nav = TabNavigationModel()

    private let bleEngine: BLEEngine?
    private let syncCoordinator: SyncCoordinator?

    public init(
        database: DatabaseService,
        bleEngine: BLEEngine? = nil,
        inferenceService: LLMInferenceService,
        syncCoordinator: SyncCoordinator? = nil,
        keyStore: KeychainAuthKeyStore = KeychainAuthKeyStore(),
        diagnosticLogger: DiagnosticLogger = .shared
    ) {
        self.bleEngine = bleEngine
        self.syncCoordinator = syncCoordinator
        _dashboardVM = StateObject(wrappedValue: DashboardViewModel(database: database, bleEngine: bleEngine))
        _sleepVM = StateObject(wrappedValue: SleepViewModel(database: database))
        _coachVM = StateObject(wrappedValue: CoachViewModel(database: database, inferenceService: inferenceService))
        _settingsVM = StateObject(
            wrappedValue: SettingsViewModel(
                database: database,
                bleEngine: bleEngine,
                keyStore: keyStore,
                syncCoordinator: syncCoordinator,
                inferenceService: inferenceService,
                diagnosticLogger: diagnosticLogger
            )
        )
    }

    public var body: some View {
        TabView(selection: $nav.selectedTab) {
            ReadinessDashboardView(viewModel: dashboardVM, observeBLE: false)
                .tabItem {
                    Label("Readiness", systemImage: "heart.fill")
                }
                .tag(0)

            SleepArchitectureView(viewModel: sleepVM)
                .tabItem {
                    Label("Sleep", systemImage: "bed.double.fill")
                }
                .tag(1)

            RecoveryCoachView(viewModel: coachVM)
                .tabItem {
                    Label("Recovery", systemImage: "sparkles")
                }
                .tag(2)

            SettingsView(viewModel: settingsVM, observeBLE: false)
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(3)
        }
        .tint(Theme.nominal)
        .task {
            await observeSharedBLEStreams()
        }
        .task {
            await observeSyncCompletions()
        }
    }

    // MARK: - Reactive Fan-Out

    /// Consumes single-consumer `BLEEngine` AsyncStreams once and fans updates out to
    /// both `DashboardViewModel` and `SettingsViewModel` without stream contention.
    private func observeSharedBLEStreams() async {
        guard let engine = bleEngine else { return }

        let initialState = await engine.state
        let initialTelemetry = await engine.currentTelemetry()
        let initialSyncStatus = await engine.currentSyncStatus()
        dashboardVM.updateBLEState(initialState, battery: initialTelemetry.batteryPercent)
        settingsVM.updateBLEState(initialState)
        settingsVM.updateTelemetry(initialTelemetry)
        settingsVM.updateSyncStatus(initialSyncStatus)

        await withTaskGroup(of: Void.self) { group in
            group.addTask { [dashboardVM, settingsVM] in
                for await state in engine.states {
                    guard !Task.isCancelled else { break }
                    await MainActor.run {
                        dashboardVM.updateBLEState(state)
                        settingsVM.updateBLEState(state)
                    }
                }
            }
            group.addTask { [dashboardVM, settingsVM] in
                for await telemetry in engine.telemetry {
                    guard !Task.isCancelled else { break }
                    await MainActor.run {
                        dashboardVM.updateTelemetry(telemetry)
                        settingsVM.updateTelemetry(telemetry)
                    }
                }
            }
            group.addTask { [settingsVM] in
                for await ring in engine.discoveredRings {
                    guard !Task.isCancelled else { break }
                    await MainActor.run {
                        settingsVM.recordDiscoveredRing(ring)
                    }
                }
            }
            group.addTask { [settingsVM] in
                for await syncStatus in engine.syncStatuses {
                    guard !Task.isCancelled else { break }
                    await MainActor.run {
                        settingsVM.updateSyncStatus(syncStatus)
                    }
                }
            }
        }
    }

    /// Subscribes to `SyncCoordinator.syncCompletions` and reloads all 4 tabs from SQLite.
    private func observeSyncCompletions() async {
        guard let coordinator = syncCoordinator else { return }

        for await event in coordinator.syncCompletions {
            guard !Task.isCancelled else { break }
            settingsVM.recordSyncCompletion(event)
            await dashboardVM.refresh(for: event.evaluationDate)
            await sleepVM.refresh()
            await coachVM.refresh(for: event.evaluationDate)
            await settingsVM.refresh()
        }
    }
}
