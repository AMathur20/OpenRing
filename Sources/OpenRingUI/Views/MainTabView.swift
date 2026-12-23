import SwiftUI
import OpenRingCore
import OpenRingStorage
import OpenRingAI
#if os(iOS)
import UIKit
#endif

/// Top-level tab destinations in OpenRing's 4-tab shell (DEC-018).
public enum OpenRingTab: Int, CaseIterable, Hashable, Sendable {
    case readiness = 0
    case sleep = 1
    case recovery = 2
    case settings = 3
}

@MainActor
public final class TabNavigationModel: ObservableObject {
    @Published public var selectedTab: OpenRingTab = .readiness
    public init(selectedTab: OpenRingTab = .readiness) {
        self.selectedTab = selectedTab
    }
}

/// Root 4-tab navigation shell for OpenRing (DEC-018).
public struct MainTabView: View {
    private static let onboardingCompletedKey = "org.openring.hasCompletedOnboarding"

    @StateObject private var dashboardVM: DashboardViewModel
    @StateObject private var sleepVM: SleepViewModel
    @StateObject private var coachVM: CoachViewModel
    @StateObject private var settingsVM: SettingsViewModel
    @StateObject private var navigationModel = TabNavigationModel()
    @State private var showingOnboarding: Bool = false
    @State private var isScrubbingHypnogram: Bool = false
    @State private var lastHypnogramScrubEndedAt: Date = .distantPast

    private let bleEngine: BLEEngine?
    private let syncCoordinator: SyncCoordinator?

    public init(
        database: DatabaseService,
        bleEngine: BLEEngine? = nil,
        inferenceService: LLMInferenceService,
        syncCoordinator: SyncCoordinator? = nil,
        keyStore: any AuthKeyStoring = KeychainAuthKeyStore(),
        modelDownloadManager: ModelDownloadManager? = nil,
        diagnosticLogger: DiagnosticLogger = .shared
    ) {
        self.bleEngine = bleEngine
        self.syncCoordinator = syncCoordinator
        let resolvedDownloadManager = modelDownloadManager ?? ModelDownloadManager()
        _dashboardVM = StateObject(
            wrappedValue: DashboardViewModel(
                database: database,
                bleEngine: bleEngine,
                diagnosticLogger: diagnosticLogger
            )
        )
        _sleepVM = StateObject(
            wrappedValue: SleepViewModel(
                database: database,
                diagnosticLogger: diagnosticLogger
            )
        )
        _coachVM = StateObject(wrappedValue: CoachViewModel(database: database, inferenceService: inferenceService))
        _settingsVM = StateObject(
            wrappedValue: SettingsViewModel(
                database: database,
                bleEngine: bleEngine,
                keyStore: keyStore,
                syncCoordinator: syncCoordinator,
                inferenceService: inferenceService,
                modelDownloadManager: resolvedDownloadManager,
                diagnosticLogger: diagnosticLogger
            )
        )
    }

    public var body: some View {
        let navigateToSettings: () -> Void = {
            navigationModel.selectedTab = .settings
        }

        TabView(selection: $navigationModel.selectedTab) {
            ReadinessDashboardView(
                viewModel: dashboardVM,
                observeBLE: false,
                onNavigateToSettings: navigateToSettings
            )
            .tabItem {
                Label("Readiness", systemImage: "heart.fill")
            }
            .tag(OpenRingTab.readiness)

            SleepArchitectureView(
                viewModel: sleepVM,
                isScrubbingHypnogram: $isScrubbingHypnogram,
                onNavigateToSettings: navigateToSettings
            )
            .tabItem {
                Label("Sleep", systemImage: "bed.double.fill")
            }
            .tag(OpenRingTab.sleep)

            RecoveryCoachView(
                viewModel: coachVM,
                onNavigateToSettings: navigateToSettings
            )
            .tabItem {
                Label("Recovery", systemImage: "sparkles")
            }
            .tag(OpenRingTab.recovery)

            SettingsView(viewModel: settingsVM, observeBLE: false)
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(OpenRingTab.settings)
        }
        .tint(Theme.nominal)
        .simultaneousGesture(tabSwipeGesture)
        .onChange(of: isScrubbingHypnogram) { wasScrubbing, nowScrubbing in
            if wasScrubbing && !nowScrubbing {
                lastHypnogramScrubEndedAt = Date()
            }
        }
        .sheet(isPresented: $showingOnboarding) {
            PairingOnboardingSheet(viewModel: settingsVM) {
                UserDefaults.standard.set(true, forKey: Self.onboardingCompletedKey)
                showingOnboarding = false
            }
        }
        .task {
            await checkFirstRunOnboarding()
        }
        .task {
            await observeSharedBLEStreams()
        }
        .task {
            await observeSyncCompletions()
        }
    }

    // MARK: - Horizontal Tab Swipe Navigation

    private var tabSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 35, coordinateSpace: .local)
            .onEnded { value in
                guard !isScrubbingHypnogram,
                      Date().timeIntervalSince(lastHypnogramScrubEndedAt) > 0.25 else { return }
                // Ignore left-edge swipes so NavigationStack interactive pop-back never triggers a tab switch.
                guard value.startLocation.x > 30 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > 65, abs(dx) > abs(dy) * 1.8 else { return }

                let allTabs = OpenRingTab.allCases
                guard let currentIndex = allTabs.firstIndex(of: navigationModel.selectedTab) else { return }
                let targetIndex = dx < 0 ? currentIndex + 1 : currentIndex - 1
                guard allTabs.indices.contains(targetIndex) else { return }

                withAnimation(.easeInOut(duration: 0.22)) {
                    navigationModel.selectedTab = allTabs[targetIndex]
                }
                #if os(iOS)
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.impactOccurred()
                #endif
            }
    }

    // MARK: - First-Run Onboarding Check

    private func checkFirstRunOnboarding() async {
        guard !UserDefaults.standard.bool(forKey: Self.onboardingCompletedKey) else { return }
        await settingsVM.refreshDatabaseStats()
        if settingsVM.totalBiometricSamples == 0 && !settingsVM.isConnected {
            showingOnboarding = true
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
        let initialCharging = await engine.isRingCharging
        dashboardVM.updateBLEState(initialState, battery: initialTelemetry.batteryPercent)
        dashboardVM.updateSyncStatus(initialSyncStatus)
        dashboardVM.updateChargingState(initialCharging)
        settingsVM.updateBLEState(initialState)
        settingsVM.updateTelemetry(initialTelemetry)
        settingsVM.updateSyncStatus(initialSyncStatus)
        settingsVM.updateChargingState(initialCharging)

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
            group.addTask { [dashboardVM, settingsVM] in
                for await syncStatus in engine.syncStatuses {
                    guard !Task.isCancelled else { break }
                    await MainActor.run {
                        dashboardVM.updateSyncStatus(syncStatus)
                        settingsVM.updateSyncStatus(syncStatus)
                    }
                }
            }
            group.addTask { [dashboardVM, settingsVM] in
                for await isCharging in engine.chargingStates {
                    guard !Task.isCancelled else { break }
                    await MainActor.run {
                        dashboardVM.updateChargingState(isCharging)
                        settingsVM.updateChargingState(isCharging)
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
