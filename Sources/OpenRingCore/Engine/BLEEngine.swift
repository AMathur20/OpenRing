import Foundation
@preconcurrency import CoreBluetooth

/// Connection and authentication states for the Oura Ring BLE connection.
public enum BLEConnectionState: Sendable, Equatable {
    case poweredOff
    case unauthorized
    case unsupported
    case disconnected
    case scanning
    case connecting
    case discoveringServices
    case authenticating
    case connected(authenticated: Bool)
    case error(String)
}

/// Discovered peripheral metadata.
public struct DiscoveredRing: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public let rssi: Int

    public init(id: UUID, name: String, rssi: Int) {
        self.id = id
        self.name = name
        self.rssi = rssi
    }
}

/// Live device telemetry reported by the Oura Ring (from Oura opcodes `0x0C`→`0x0D`/`0x08`→`0x09` or standard GATT services).
public struct RingTelemetry: Sendable, Equatable {
    public let batteryPercent: Int?
    public let firmwareVersion: String?

    public init(batteryPercent: Int? = nil, firmwareVersion: String? = nil) {
        self.batteryPercent = batteryPercent
        self.firmwareVersion = firmwareVersion
    }
}

/// Live progress and cursor state for paginated Oura Ring history synchronization (`0x10` → `0x11`).
public struct HistorySyncStatus: Sendable, Equatable {
    public let isSyncing: Bool
    public let pagesCompleted: Int
    public let eventsReceived: Int
    public let bytesRemaining: UInt32?
    public let lastSyncedRingTimestamp: UInt32
    public let progressFraction: Double?

    public var progressPercent: Int? {
        progressFraction.map { min(100, max(0, Int(($0 * 100.0).rounded()))) }
    }

    public init(
        isSyncing: Bool,
        pagesCompleted: Int,
        eventsReceived: Int,
        bytesRemaining: UInt32?,
        lastSyncedRingTimestamp: UInt32,
        progressFraction: Double? = nil
    ) {
        self.isSyncing = isSyncing
        self.pagesCompleted = pagesCompleted
        self.eventsReceived = eventsReceived
        self.bytesRemaining = bytesRemaining
        self.lastSyncedRingTimestamp = lastSyncedRingTimestamp
        self.progressFraction = progressFraction
    }
}

/// Result of a safe, read-only Gen 3 Exercise HR (`0x22` / `0x2F`) hardware diagnostic probe.
public struct WorkoutFeatureProbeResult: Sendable, Equatable {
    public let startedAt: Date
    public let completedAt: Date
    public let firmwareVersion: String?
    public let batteryPercentage: Int?
    public let txCount: Int
    public let rxCount: Int
    public let unsolicitedPacketCount: Int
    public let polledPacketCount: Int
    public let reportText: String

    public init(
        startedAt: Date,
        completedAt: Date,
        firmwareVersion: String?,
        batteryPercentage: Int?,
        txCount: Int,
        rxCount: Int,
        unsolicitedPacketCount: Int,
        polledPacketCount: Int,
        reportText: String
    ) {
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.firmwareVersion = firmwareVersion
        self.batteryPercentage = batteryPercentage
        self.txCount = txCount
        self.rxCount = rxCount
        self.unsolicitedPacketCount = unsolicitedPacketCount
        self.polledPacketCount = polledPacketCount
        self.reportText = reportText
    }
}

/// Connection lifecycle states for live Exercise HR (`0x22` / `0x73`) workout streaming (`v0.8`).
public enum WorkoutStreamState: Sendable, Equatable {
    case idle
    case starting
    case streaming
    case reconnecting
    case stopping
    case failed(String)
}

/// Signal origin for a live workout heart rate reading (`v0.8`).
public enum LiveHeartRateSource: String, Sendable, Codable, Equatable {
    case exerciseHRTrace0x73
    case greenIBI0x80
    case simulated
}

/// Real-time heart rate reading emitted during an active workout session (`v0.8`).
public struct LiveHeartRateSample: Sendable, Codable, Equatable {
    public let timestamp: Date
    public let bpm: Int
    public let ibiMs: UInt16?
    public let signalQuality: Double
    public let source: LiveHeartRateSource

    public init(
        timestamp: Date = Date(),
        bpm: Int,
        ibiMs: UInt16? = nil,
        signalQuality: Double = 1.0,
        source: LiveHeartRateSource
    ) {
        self.timestamp = timestamp
        self.bpm = bpm
        self.ibiMs = ibiMs
        self.signalQuality = min(1.0, max(0.0, signalQuality))
        self.source = source
    }
}

/// Diagnostics snapshot for the most recent CoreBluetooth `willRestoreState` / background sync wake (`v1.0`, FR-BLE-02).
public struct BackgroundSyncTelemetry: Sendable, Equatable {
    public let lastWakeDate: Date?
    public let wakeCount: Int
    public let lastDurationSeconds: Double?
    public let lastEventsDrained: Int
    public let lastOutcome: String

    public init(
        lastWakeDate: Date? = nil,
        wakeCount: Int = 0,
        lastDurationSeconds: Double? = nil,
        lastEventsDrained: Int = 0,
        lastOutcome: String = "Idle"
    ) {
        self.lastWakeDate = lastWakeDate
        self.wakeCount = wakeCount
        self.lastDurationSeconds = lastDurationSeconds
        self.lastEventsDrained = lastEventsDrained
        self.lastOutcome = lastOutcome
    }
}

/// CoreBluetooth peripheral connection state captured during `willRestoreState` (`v1.0`, FR-BLE-02).
public enum RestoredPeripheralState: Sendable, Equatable {
    case connected(hasServices: Bool)
    case connecting
    case disconnected
}

/// Sendable descriptor representing a `CBPeripheral` restored by iOS CoreBluetooth state restoration (`v1.0`, FR-BLE-02).
public struct RestoredPeripheralDescriptor: Sendable, Equatable {
    public let identifier: UUID
    public let state: RestoredPeripheralState

    public init(identifier: UUID, state: RestoredPeripheralState) {
        self.identifier = identifier
        self.state = state
    }
}

/// Errors thrown by `BLEEngine` control and key management APIs.
public enum BLEEngineError: Error, Sendable, Equatable, LocalizedError {
    case invalidAuthKeyLength(Int)
    case notConnected
    case notAuthenticated
    case provisioningFailed(status: UInt8)
    case provisioningTimedOut
    case provisioningAlreadyInProgress
    case workoutProbeAlreadyInProgress
    case workoutStreamAlreadyActive
    case workoutStreamActivationFailed(String)
    case featureQueryTimedOut(OuraFeatureId)
    case featureModeRejected(OuraFeatureId, status: UInt8)
    case featureOperationAlreadyInProgress

    public var errorDescription: String? {
        switch self {
        case .invalidAuthKeyLength(let actual):
            return "Invalid AES-128 auth key length: expected 16 bytes, got \(actual)."
        case .notConnected:
            return "Ring is not connected or write characteristic is unavailable."
        case .notAuthenticated:
            return "Ring is connected but has not completed authentication."
        case .provisioningFailed(let status):
            return String(format: "Ring rejected 0x24 key provisioning (0x25 status=0x%02X).", status)
        case .provisioningTimedOut:
            return "Timed out waiting for ring key provisioning acknowledgment (0x25)."
        case .provisioningAlreadyInProgress:
            return "A key provisioning request (0x24) is already in progress."
        case .workoutProbeAlreadyInProgress:
            return "A Workout HR (0x22) diagnostic probe is already in progress."
        case .workoutStreamAlreadyActive:
            return "A live Workout HR stream is already active."
        case .workoutStreamActivationFailed(let reason):
            return "Failed to activate Gen 3 Exercise HR mode: \(reason)"
        case .featureQueryTimedOut(let feature):
            return "Timed out waiting for ring feature response (\(feature.displayName))."
        case .featureModeRejected(let feature, let status):
            return String(format: "Ring rejected feature mode update for %@ (status=0x%02X).", feature.displayName, status)
        case .featureOperationAlreadyInProgress:
            return "Another ring feature status or mode request is already in progress."
        }
    }
}

/// Swift 6 isolated actor coordinating Bluetooth Low Energy discovery, GATT connections,
/// background state restoration, automated session authentication, and telemetry streaming.
public actor BLEEngine {

    // MARK: - Internal Pagination State

    private struct HistoryPaginationState {
        var isActive: Bool = false
        var maxEventsPerPage: Int = 64
        var maxPages: Int = 512
        var pagesRequested: Int = 0
        var pagesCompleted: Int = 0
        var eventsInCurrentPage: Int = 0
        var totalEventsReceived: Int = 0
        var lastEventTimestamp: UInt32 = 0
        var lastPageStartTimestamp: UInt32 = 0
        var initialBytesRemaining: UInt32? = nil
        var lastBytesRemaining: UInt32? = nil
    }

    private enum IncomingBLEAction: Sendable {
        case notification(Data)
        case reset
        case barrier(CheckedContinuation<Void, Never>)
    }

    private enum WorkoutProbePhase: String {
        case baseline = "BASELINE"
        case activate = "ACTIVATE"
        case unsolicitedListen = "LISTEN"
        case flashMicroPoll = "POLL"
        case teardown = "TEARDOWN"
        case postTeardownPoll = "POST_TEARDOWN_POLL"
    }

    private struct FeatureStatusSnapshot: Equatable {
        let mode: UInt8
        let state: UInt8
        let subscription: UInt8
    }

    private struct WorkoutProbeSession {
        let startedAt: Date
        let savedCursor: UInt32
        var probePollCursorTs: UInt32
        var phase: WorkoutProbePhase = .baseline
        var baselineExerciseStatus: FeatureStatusSnapshot? = nil
        var baselineDaytimeStatus: FeatureStatusSnapshot? = nil
        var latestExerciseStatus: FeatureStatusSnapshot? = nil
        var latestDaytimeStatus: FeatureStatusSnapshot? = nil
        var origExerciseMode: OuraFeatureMode = .off
        var origDaytimeMode: OuraFeatureMode = .automatic
        var didRecordBaselineExerciseMode: Bool = false
        var didRecordBaselineDaytimeMode: Bool = false
        var didTestExercise: Bool = false
        var didTestDaytime: Bool = false
        var didTestRealtime: Bool = false
        var realtimeAckStatus: UInt8? = nil
        var candidateReceivedUnsolicited: Bool = false
        var activatedCandidate: String? = nil
        var disconnectedMidProbe: Bool = false
        var lastTxDate: Date? = nil
        var txCount: Int = 0
        var rxCount: Int = 0
        var unsolicitedPacketCount: Int = 0
        var polledPacketCount: Int = 0
        var transcriptLines: [String] = []

        func offsetString(at now: Date = Date()) -> String {
            String(format: "+%.2fs", max(0.0, now.timeIntervalSince(startedAt)))
        }
    }

    // MARK: - State & Dependencies

    public private(set) var state: BLEConnectionState = .disconnected

    private var authKey: Data
    private let reassemblyEngine = PacketReassemblyEngine()
    private let logger: DiagnosticLogger
    private let syncCursorDefaultsKey: String?
    private let lastRingUUIDDefaultsKey: String?
    private let autoSyncOnConnect: Bool
    private var lastSyncedRingTimestamp: UInt32 = 0
    private var lastRingUUID: UUID?
    private var userInitiatedDisconnect: Bool = false
    private var pendingAutoReconnect: Bool = false
    private var isCentralPoweredOn: Bool = false

    // CoreBluetooth Bridge
    private var bridge: BLECentralBridge?
    private var activePeripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var batteryLevelCharacteristic: CBCharacteristic?
    private var firmwareRevisionCharacteristic: CBCharacteristic?

    // Characteristic readiness / auth-once tracking
    private var isWriteReady: Bool = false
    private var isNotifyReady: Bool = false
    private var isNotifyEnabled: Bool = false
    private var didStartAuthForConnection: Bool = false

    // Background Tasks, Ordered RX Pump, Provisioning ACK & Pagination
    private var scanTimeoutTask: Task<Void, Never>?
    private var paginationIdleTask: Task<Void, Never>?
    private var autoSyncTask: Task<Void, Never>?
    private var provisioningTimeoutTask: Task<Void, Never>?
    private var pendingProvisioningKey: Data?
    private var pendingProvisioningContinuation: CheckedContinuation<Void, any Error>?
    private var isStartingUnifiedSync: Bool = false
    private var paginationState = HistoryPaginationState()
    private var workoutProbeActive: Bool = false
    private var workoutProbeSession: WorkoutProbeSession? = nil

    // Live Workout HR Streaming State (v0.8 — 0x22/0x73 flash micro-poll)
    public private(set) var workoutStreamState: WorkoutStreamState = .idle
    private var wantsWorkoutStream: Bool = false
    private var workoutStreamStartedAt: Date? = nil
    private var workoutPollCursorTs: UInt32 = 0
    private var workoutPollTask: Task<Void, Never>? = nil
    private var workoutReconnectTask: Task<Void, Never>? = nil
    private var workoutResumeTask: Task<Void, Never>? = nil
    private var workoutActivationTimeoutTask: Task<Void, Never>? = nil
    private var pendingWorkoutActivationContinuation: CheckedContinuation<Bool, Never>? = nil
    private var ehrTracker = EhrSpectralTracker()
    private var pendingWorkoutEhrEvents: [(timestampDeciseconds: UInt32, trace: EhrTraceEvent)] = []

    // Ring Hardware Feature Query & Mode Control State (v0.9 — 0x2F/0x20..0x23)
    private var pendingFeatureStatusFeature: OuraFeatureId? = nil
    private var pendingFeatureStatusContinuation: CheckedContinuation<RingFeatureStatus, any Error>? = nil
    private var featureStatusTimeoutTask: Task<Void, Never>? = nil
    private var pendingFeatureSetFeature: OuraFeatureId? = nil
    private var pendingFeatureSetContinuation: CheckedContinuation<UInt8, any Error>? = nil
    private var featureSetTimeoutTask: Task<Void, Never>? = nil

    // CoreBluetooth Background State Restoration & Bounded Drain State (v1.0 — FR-BLE-02)
    public private(set) var isBackgroundMode: Bool = false
    public private(set) var backgroundSyncTelemetry: BackgroundSyncTelemetry = BackgroundSyncTelemetry()
    private var pendingRestoredPeripheral: RestoredPeripheralDescriptor? = nil
    private var isBackgroundSyncSessionActive: Bool = false
    private var backgroundSyncSessionStartedAt: Date? = nil
    private var backgroundSyncDeadlineTask: Task<Void, Never>? = nil
    private var backgroundSyncCompletionHandler: (@Sendable (BackgroundSyncTelemetry) async -> Void)? = nil
    internal var backgroundSyncDeadlineNanos: UInt64 = 25_000_000_000
    internal var backgroundMaxPages: Int = 64

    private let incomingActionContinuation: AsyncStream<IncomingBLEAction>.Continuation
    private var incomingActionPumpTask: Task<Void, Never>?

    // Test hooks (internal for @testable unit tests)
    internal var testWriteHandler: (@Sendable (Data) -> Void)?
    internal var testConnectHandler: (@Sendable (UUID) -> Bool)?
    internal var paginationIdleTimeoutNanos: UInt64 = 1_500_000_000
    internal var provisioningTimeoutNanos: UInt64 = 5_000_000_000
    internal var probeStepDelayScale: Double = 1.0
    internal var workoutPollIntervalNanos: UInt64 = 6_000_000_000
    internal var workoutActivationAckTimeoutNanos: UInt64 = 1_500_000_000
    internal var workoutMaxDurationSeconds: TimeInterval = 4 * 3600
    internal var workoutReconnectBackoffSeconds: [Double] = [2.0, 4.0, 8.0, 15.0]
    internal var featureQueryTimeoutNanos: UInt64 = 2_000_000_000
    internal var featureQuerySpacingNanos: UInt64 = 250_000_000

    // Telemetry & Sync Progress State
    private var latestTelemetry = RingTelemetry()
    private var latestSyncStatus: HistorySyncStatus
    public private(set) var isRingCharging: Bool = false

    // Async Streams
    private var stateContinuation: AsyncStream<BLEConnectionState>.Continuation?
    public nonisolated let states: AsyncStream<BLEConnectionState>

    private var eventContinuation: AsyncStream<RingEvent>.Continuation?
    public nonisolated let events: AsyncStream<RingEvent>

    private var discoveryContinuation: AsyncStream<DiscoveredRing>.Continuation?
    public nonisolated let discoveredRings: AsyncStream<DiscoveredRing>

    private var telemetryContinuation: AsyncStream<RingTelemetry>.Continuation?
    public nonisolated let telemetry: AsyncStream<RingTelemetry>

    private var chargingStateContinuation: AsyncStream<Bool>.Continuation?
    public nonisolated let chargingStates: AsyncStream<Bool>

    private var syncStatusContinuation: AsyncStream<HistorySyncStatus>.Continuation?
    public nonisolated let syncStatuses: AsyncStream<HistorySyncStatus>

    private var liveHeartRateContinuation: AsyncStream<LiveHeartRateSample>.Continuation?
    public nonisolated let liveHeartRateSamples: AsyncStream<LiveHeartRateSample>

    private var workoutStreamStateContinuation: AsyncStream<WorkoutStreamState>.Continuation?
    public nonisolated let workoutStreamStates: AsyncStream<WorkoutStreamState>

    // Handshake Tracker
    public private(set) var pendingChallengeNonce: Data?

    // MARK: - Initialization & Teardown

    public init(
        authKey: Data = Data(repeating: 0x01, count: 16),
        logger: DiagnosticLogger = .shared,
        syncCursorDefaultsKey: String? = nil,
        lastRingUUIDDefaultsKey: String? = nil,
        autoSyncOnConnect: Bool = false
    ) {
        precondition(authKey.count == 16, "Auth key must be exactly 16 bytes")
        self.authKey = authKey
        self.logger = logger
        self.syncCursorDefaultsKey = syncCursorDefaultsKey
        self.lastRingUUIDDefaultsKey = lastRingUUIDDefaultsKey
        self.autoSyncOnConnect = autoSyncOnConnect

        let initialCursor: UInt32
        if let defaultsKey = syncCursorDefaultsKey,
           let storedNumber = UserDefaults.standard.object(forKey: defaultsKey) as? NSNumber {
            initialCursor = storedNumber.uint32Value
        } else {
            initialCursor = 0
        }
        self.lastSyncedRingTimestamp = initialCursor

        if let ringKey = lastRingUUIDDefaultsKey,
           let uuidString = UserDefaults.standard.string(forKey: ringKey),
           let parsedUUID = UUID(uuidString: uuidString) {
            self.lastRingUUID = parsedUUID
        } else {
            self.lastRingUUID = nil
        }

        self.latestSyncStatus = HistorySyncStatus(
            isSyncing: false,
            pagesCompleted: 0,
            eventsReceived: 0,
            bytesRemaining: nil,
            lastSyncedRingTimestamp: initialCursor
        )

        var sCont: AsyncStream<BLEConnectionState>.Continuation?
        self.states = AsyncStream { sCont = $0 }
        self.stateContinuation = sCont

        var eCont: AsyncStream<RingEvent>.Continuation?
        self.events = AsyncStream { eCont = $0 }
        self.eventContinuation = eCont

        var dCont: AsyncStream<DiscoveredRing>.Continuation?
        self.discoveredRings = AsyncStream { dCont = $0 }
        self.discoveryContinuation = dCont

        var tCont: AsyncStream<RingTelemetry>.Continuation?
        self.telemetry = AsyncStream { tCont = $0 }
        self.telemetryContinuation = tCont

        var cCont: AsyncStream<Bool>.Continuation?
        self.chargingStates = AsyncStream { cCont = $0 }
        self.chargingStateContinuation = cCont

        var syncCont: AsyncStream<HistorySyncStatus>.Continuation?
        self.syncStatuses = AsyncStream { syncCont = $0 }
        self.syncStatusContinuation = syncCont

        var hrCont: AsyncStream<LiveHeartRateSample>.Continuation?
        self.liveHeartRateSamples = AsyncStream { hrCont = $0 }
        self.liveHeartRateContinuation = hrCont

        var wsCont: AsyncStream<WorkoutStreamState>.Continuation?
        self.workoutStreamStates = AsyncStream { wsCont = $0 }
        self.workoutStreamStateContinuation = wsCont

        let (incomingStream, incomingCont) = AsyncStream.makeStream(of: IncomingBLEAction.self)
        self.incomingActionContinuation = incomingCont
        self.incomingActionPumpTask = nil
        Task { [weak self] in
            await self?.startIncomingActionPump(stream: incomingStream)
        }
    }

    deinit {
        scanTimeoutTask?.cancel()
        paginationIdleTask?.cancel()
        autoSyncTask?.cancel()
        provisioningTimeoutTask?.cancel()
        workoutPollTask?.cancel()
        workoutReconnectTask?.cancel()
        workoutResumeTask?.cancel()
        workoutActivationTimeoutTask?.cancel()
        pendingWorkoutActivationContinuation?.resume(returning: false)
        pendingWorkoutActivationContinuation = nil
        featureStatusTimeoutTask?.cancel()
        backgroundSyncDeadlineTask?.cancel()
        pendingFeatureStatusContinuation?.resume(throwing: BLEEngineError.notConnected)
        pendingFeatureStatusContinuation = nil
        pendingFeatureStatusFeature = nil
        featureSetTimeoutTask?.cancel()
        pendingFeatureSetContinuation?.resume(throwing: BLEEngineError.notConnected)
        pendingFeatureSetContinuation = nil
        pendingFeatureSetFeature = nil
        pendingProvisioningContinuation?.resume(throwing: BLEEngineError.notConnected)
        pendingProvisioningContinuation = nil
        pendingProvisioningKey = nil
        incomingActionContinuation.finish()
        incomingActionPumpTask?.cancel()
        stateContinuation?.finish()
        eventContinuation?.finish()
        discoveryContinuation?.finish()
        telemetryContinuation?.finish()
        chargingStateContinuation?.finish()
        syncStatusContinuation?.finish()
        liveHeartRateContinuation?.finish()
        workoutStreamStateContinuation?.finish()
    }

    /// Starts the underlying CBCentralManager.
    public func start(restoreIdentifier: String? = "OpenRingCentralRestoreID") {
        guard bridge == nil else { return }
        log(.info, "Starting CBCentralManager (restoreID=\(restoreIdentifier ?? "none"))")
        self.bridge = BLECentralBridge(engine: self, restoreIdentifier: restoreIdentifier)
    }

    /// Updates whether the host app is currently running in the background (`v1.0`, FR-BLE-02).
    public func setBackgroundMode(_ inBackground: Bool) {
        guard isBackgroundMode != inBackground else { return }
        isBackgroundMode = inBackground
        log(.info, "BLEEngine execution mode updated: \(inBackground ? "background" : "foreground")")
    }

    /// Registers an optional async callback fired whenever a bounded background sync session completes or hits its deadline.
    public func setBackgroundSyncCompletionHandler(
        _ handler: (@Sendable (BackgroundSyncTelemetry) async -> Void)?
    ) {
        self.backgroundSyncCompletionHandler = handler
    }

    /// Returns the latest `willRestoreState` / background BLE sync telemetry snapshot.
    public func currentBackgroundSyncTelemetry() -> BackgroundSyncTelemetry {
        backgroundSyncTelemetry
    }

    /// Cancels any active background BLE sync session gracefully when iOS fires a background-task expiration warning.
    public func handleBackgroundTaskExpiring() {
        guard isBackgroundSyncSessionActive || paginationState.isActive else { return }
        log(.warning, "iOS background task expiring; cancelling bounded history sync and preserving incremental cursor")
        let drained = paginationState.totalEventsReceived
        cancelPagination(reason: "ios_background_expiring")
        finishBackgroundSyncSession(outcome: "OS Expiration", eventsDrained: drained)
    }

    // MARK: - Auth Key Management

    /// Returns the currently active 16-byte AES-128 authentication key.
    public func currentAuthKey() -> Data {
        authKey
    }

    /// Updates the in-memory 16-byte AES-128 authentication key used for subsequent handshakes.
    public func updateAuthKey(_ newKey: Data) throws {
        guard newKey.count == 16 else {
            log(.error, "Rejected auth key update: invalid length \(newKey.count)")
            throw BLEEngineError.invalidAuthKeyLength(newKey.count)
        }
        self.authKey = newKey
        log(.info, "Updated active 16-byte AES-128 auth key")
    }

    /// Provisions a new 16-byte AES-128 authentication key onto a factory-reset ring via Packet `0x24`
    /// and awaits the ring's `0x25` provisioning ACK before updating the active key or allowing Keychain persistence.
    public func provisionAuthKey(_ newKey: Data) async throws {
        guard newKey.count == 16 else {
            await logger.log(.ble, level: .error, "Rejected 0x24 key provisioning: invalid length \(newKey.count)")
            throw BLEEngineError.invalidAuthKeyLength(newKey.count)
        }
        guard canWriteToRing else {
            await logger.log(.ble, level: .error, "Cannot provision 0x24 auth key: ring not connected or write characteristic unavailable")
            throw BLEEngineError.notConnected
        }
        guard pendingProvisioningContinuation == nil else {
            await logger.log(.ble, level: .error, "Rejected duplicate 0x24 key provisioning while previous request awaits 0x25 ACK")
            throw BLEEngineError.provisioningAlreadyInProgress
        }

        let request = OuraProtocolRequests.setAuthKey(newKey)
        let timeoutNanos = provisioningTimeoutNanos

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                self.pendingProvisioningKey = newKey
                self.pendingProvisioningContinuation = continuation
                self.provisioningTimeoutTask?.cancel()
                self.provisioningTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: timeoutNanos)
                    guard !Task.isCancelled else { return }
                    await self?.handleProvisioningTimeout()
                }
                self.sendRawData(request)
                self.log(.info, "Sent Packet 0x24 key provisioning command; awaiting 0x25 ACK")
            }
        } onCancel: {
            Task { [weak self] in
                await self?.finishPendingProvisioning(result: .failure(CancellationError()))
            }
        }
    }

    // MARK: - Telemetry & Sync Status Accessors

    /// Returns the latest known ring battery percentage and firmware version.
    public func currentTelemetry() -> RingTelemetry {
        latestTelemetry
    }

    /// Returns the latest history synchronization progress and incremental cursor status.
    public func currentSyncStatus() -> HistorySyncStatus {
        latestSyncStatus
    }

    /// Returns the highest ring decisecond timestamp synced so far (0 if never synced or reset).
    public func lastSyncedTimestamp() -> UInt32 {
        lastSyncedRingTimestamp
    }

    /// Updates the incremental ring decisecond sync cursor and emits an updated `HistorySyncStatus`.
    public func setLastSyncedTimestamp(_ ts: UInt32) {
        updateLastSyncedTimestamp(ts, emitStatus: true)
    }

    /// Resets the incremental ring sync cursor to `0` so the next sync drains from the start of the ring buffer.
    public func resetSyncCursor() {
        log(.info, "Reset history sync cursor to 0")
        updateLastSyncedTimestamp(0, emitStatus: true)
    }

    /// Returns the CoreBluetooth UUID of the last authenticated ring, if known.
    public func lastConnectedRingUUID() -> UUID? {
        lastRingUUID
    }

    // MARK: - Public Control APIs

    /// Starts scanning for nearby Oura rings targeting the primary Nordic service 0x98ED.
    /// Automatically stops scanning after `timeoutSeconds` if still scanning.
    public func startScanning(timeoutSeconds: TimeInterval = 15) {
        guard let bridge = bridge, bridge.isPoweredOn else {
            updateState(.error("Bluetooth central manager is not powered on"))
            return
        }
        userInitiatedDisconnect = false
        pendingAutoReconnect = false
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil

        updateState(.scanning)
        log(.info, "Started scanning for Oura rings (timeout=\(Int(timeoutSeconds))s)")
        bridge.startScanning()
        scheduleScanTimeout(timeoutSeconds: timeoutSeconds)
    }

    /// Stops scanning for peripherals and cancels any pending scan timeout.
    public func stopScanning() {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        bridge?.stopScanning()
        if state == .scanning {
            log(.info, "Stopped scanning")
            updateState(.disconnected)
        }
    }

    /// Connects to a specific discovered or previously known ring by its CoreBluetooth identifier.
    public func connect(to identifier: UUID) {
        _ = initiateConnect(to: identifier)
    }

    /// Attempts to reconnect to the last authenticated ring without scanning, using `retrievePeripherals(withIdentifiers:)`.
    /// Respects explicit user disconnects. If Bluetooth is not powered on yet, queues reconnect until `.poweredOn`.
    @discardableResult
    public func reconnectLastRing() -> Bool {
        guard !userInitiatedDisconnect else {
            log(.debug, "Skipping auto-reconnect: user manually disconnected")
            return false
        }
        guard let uuid = lastRingUUID else {
            return false
        }
        guard state == .disconnected || state == .poweredOff else {
            return false
        }
        let poweredOn = (bridge?.isPoweredOn ?? false) || isCentralPoweredOn
        if !poweredOn {
            pendingAutoReconnect = true
            log(.debug, "Bluetooth central not yet powered on; queued auto-reconnect for \(uuid.uuidString)")
            return true
        }
        return initiateConnect(to: uuid)
    }

    /// Disconnects the active peripheral and resets reassembly, pagination, and handshake state.
    public func disconnect() {
        userInitiatedDisconnect = true
        pendingAutoReconnect = false
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        autoSyncTask?.cancel()
        autoSyncTask = nil
        wantsWorkoutStream = false
        workoutStreamStartedAt = nil
        workoutPollTask?.cancel()
        workoutPollTask = nil
        workoutReconnectTask?.cancel()
        workoutReconnectTask = nil
        workoutResumeTask?.cancel()
        workoutResumeTask = nil
        finishPendingWorkoutActivation(success: false)
        finishPendingFeatureOperations(error: BLEEngineError.notConnected)
        pendingWorkoutEhrEvents.removeAll()
        ehrTracker.reset()
        if workoutStreamState != .idle {
            updateWorkoutStreamState(.idle)
        }
        finishPendingProvisioning(result: .failure(BLEEngineError.notConnected))
        cancelPagination(reason: "disconnect")
        updateChargingState(false)
        bridge?.disconnect()
        clearPeripheralState()
        enqueueReassemblyReset()
        log(.info, "Disconnected from ring")
        updateState(.disconnected)
    }

    /// Unified sync that reads battery (and optionally firmware) spaced by 150ms before starting paginated history sync (`0x10`).
    /// Ignores duplicate requests while a sync is already in flight.
    public func syncDataAndTelemetry(
        startTimestamp: UInt32? = nil,
        includeFirmware: Bool = false
    ) async {
        guard !workoutProbeActive else {
            log(.info, "Ignoring syncDataAndTelemetry while Workout HR (0x22) probe is active")
            return
        }
        guard !wantsWorkoutStream else {
            log(.info, "Ignoring syncDataAndTelemetry while live Workout HR stream is active")
            return
        }
        guard !paginationState.isActive, !isStartingUnifiedSync else {
            log(.info, "Ignoring duplicate syncDataAndTelemetry request while sync is already in progress")
            return
        }
        guard canWriteToRing else {
            log(.warning, "Ignoring syncDataAndTelemetry: ring not connected or write characteristic unavailable")
            return
        }

        isStartingUnifiedSync = true
        defer { isStartingUnifiedSync = false }

        requestBatteryStatus()
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, canWriteToRing else { return }

        if includeFirmware {
            requestFirmwareVersion()
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, canWriteToRing else { return }
        }

        guard !Task.isCancelled, canWriteToRing, !paginationState.isActive else { return }
        requestHistorySync(startTimestamp: startTimestamp)
    }

    /// Triggers a paginated history telemetry flash dump (Command `0x10`).
    /// When `startTimestamp` is `nil`, resumes incrementally from `lastSyncedRingTimestamp + 1` (or `0` on first sync).
    /// Ignores duplicate requests while a sync is already in flight.
    /// Drives pagination off `0x11` `bytesLeft` (or falls back to full-page heuristics on idle timeout / short `0x11`).
    public func requestHistorySync(
        startTimestamp: UInt32? = nil,
        maxEventsPerPage: UInt8 = 64,
        maxPages: Int = 512
    ) {
        if workoutProbeActive {
            log(.info, "Ignoring history sync request while Workout HR (0x22) probe is active")
            return
        }
        if wantsWorkoutStream {
            log(.info, "Ignoring history sync request while live Workout HR stream is active")
            return
        }
        if paginationState.isActive {
            log(.info, "Ignoring duplicate history sync request while sync is already in progress")
            return
        }

        paginationIdleTask?.cancel()
        paginationIdleTask = nil

        let clampedEvents = max(1, Int(maxEventsPerPage))
        let clampedPages = max(1, maxPages)
        let resolvedStart: UInt32
        if let explicitStart = startTimestamp {
            resolvedStart = explicitStart
        } else {
            resolvedStart = lastSyncedRingTimestamp > 0 ? lastSyncedRingTimestamp &+ 1 : 0
        }

        paginationState = HistoryPaginationState(
            isActive: true,
            maxEventsPerPage: clampedEvents,
            maxPages: clampedPages,
            pagesRequested: 1,
            pagesCompleted: 0,
            eventsInCurrentPage: 0,
            totalEventsReceived: 0,
            lastEventTimestamp: resolvedStart,
            lastPageStartTimestamp: resolvedStart,
            initialBytesRemaining: nil,
            lastBytesRemaining: nil
        )

        emitSyncStatus(
            isSyncing: true,
            pagesCompleted: 0,
            eventsReceived: 0,
            bytesRemaining: nil,
            progressFraction: nil
        )

        let request = OuraProtocolRequests.getEvents(
            startTimestamp: resolvedStart,
            maxEvents: UInt8(clamping: clampedEvents)
        )
        log(.info, "History sync page 1/\(clampedPages) requested (startTs=\(resolvedStart), maxEvents=\(clampedEvents))")
        sendRawData(request)
        schedulePaginationIdleTimeout()
    }

    /// Requests battery percentage (Command `0x0C` plus standard GATT Battery Level `0x2A19` fallback if available).
    public func requestBatteryStatus() {
        log(.info, "Requesting battery status (0x0C)")
        let request = OuraProtocolRequests.battery()
        sendRawData(request)
        if let peripheral = activePeripheral, let batteryChar = batteryLevelCharacteristic {
            peripheral.readValue(for: batteryChar)
        }
    }

    /// Requests firmware version (Command `0x08` plus standard GATT Firmware Revision `0x2A26` fallback if available).
    public func requestFirmwareVersion() {
        log(.info, "Requesting firmware version (0x08)")
        let request = OuraProtocolRequests.firmware()
        sendRawData(request)
        if let peripheral = activePeripheral, let fwChar = firmwareRevisionCharacteristic {
            peripheral.readValue(for: fwChar)
        }
    }

    /// Synchronizes the ring clock with current UTC time and local timezone offset in half-hours (Command `0x12`).
    public func synchronizeClock(date: Date = Date(), timeZone: TimeZone = .current) {
        let tzHalfHours = Int8(clamping: timeZone.secondsFromGMT(for: date) / 1800)
        let request = OuraProtocolRequests.syncTime(date: date, timezoneHalfHours: tzHalfHours)
        log(.info, "Synchronizing clock (unix=\(UInt64(date.timeIntervalSince1970)), tzHalfHours=\(tzHalfHours))")
        sendRawData(request)
    }

    /// Runs a safe, read-only Gen 3 Exercise HR (`0x22` / `0x2F`) diagnostic probe to capture exact wire ACKs,
    /// unsolicited live notifications, and buffered flash micro-poll packets without mutating `lastSyncedRingTimestamp`.
    /// Always restores `exerciseHR` to its baseline mode (default `.automatic`) on exit, cancellation, or error.
    public func runWorkoutFeatureModeProbe(listenSeconds: Double = 45.0) async throws -> WorkoutFeatureProbeResult {
        guard canWriteToRing else {
            await logger.log(.ble, level: .error, "Rejected Workout HR (0x22) probe: ring not connected")
            throw BLEEngineError.notConnected
        }
        guard state == .connected(authenticated: true) else {
            await logger.log(.ble, level: .error, "Rejected Workout HR (0x22) probe: ring not authenticated")
            throw BLEEngineError.notAuthenticated
        }
        guard !workoutProbeActive else {
            await logger.log(.ble, level: .warning, "Rejected duplicate Workout HR (0x22) probe while already active")
            throw BLEEngineError.workoutProbeAlreadyInProgress
        }

        // Stop any active pagination or auto-sync without mutating the persisted sync cursor.
        autoSyncTask?.cancel()
        autoSyncTask = nil
        if paginationState.isActive {
            stopPaginationWithoutAdvancingCursor(reason: "workout_probe_start")
        }

        let startedAt = Date()
        let savedCursor = lastSyncedRingTimestamp
        workoutProbeActive = true
        workoutProbeSession = WorkoutProbeSession(
            startedAt: startedAt,
            savedCursor: savedCursor,
            probePollCursorTs: savedCursor
        )

        await logger.log(.ble, level: .info, "Starting Workout HR (0x22) diagnostic probe (listen=\(String(format: "%.1f", max(0.0, listenSeconds)))s, cursor=\(savedCursor))")

        defer {
            workoutProbeActive = false
            workoutProbeSession = nil
        }

        var wasCancelled = false

        // Step A: Baseline feature status query
        if isProbeLinkAlive() && !Task.isCancelled {
            setProbePhase(.baseline)
            await sendProbeTX(OuraProtocolRequests.getFeatureStatus(.exerciseHR), label: "GetFeatureStatus(exerciseHR=0x03)")
            wasCancelled = await sleepProbeWindow(seconds: 0.5)
        }
        if !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
            await sendProbeTX(OuraProtocolRequests.getFeatureStatus(.daytimeHR), label: "GetFeatureStatus(daytimeHR=0x02)")
            wasCancelled = await sleepProbeWindow(seconds: 0.5)
        }

        // Step B: Sequential activation candidates — stop as soon as a candidate actually activates a feature or 0x06 returns 0x00
        if !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
            setProbePhase(.activate)

            // Cand 1: SetFeatureModeExt(.exerciseHR, .requested)
            if workoutProbeSession?.activatedCandidate == nil && !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                workoutProbeSession?.didTestExercise = true
                workoutProbeSession?.candidateReceivedUnsolicited = false
                await sendProbeTX(
                    OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .requested),
                    label: "Cand1 SetFeatureModeExt(exerciseHR=0x03, mode=requested=0x02)"
                )
                wasCancelled = await sleepProbeWindow(seconds: 0.5)
                if !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                    await sendProbeTX(OuraProtocolRequests.getFeatureStatus(.exerciseHR), label: "Cand1 GetFeatureStatus(exerciseHR=0x03)")
                    wasCancelled = await sleepProbeWindow(seconds: 0.4)
                }
                if !wasCancelled, didFeatureActivate(.exerciseHR, requestedMode: .requested) {
                    workoutProbeSession?.activatedCandidate = "Cand 1: SetFeatureModeExt(exerciseHR=0x03, requested=0x02)"
                    appendProbeNote("Activated via Cand 1; jumping to LISTEN.")
                }
            }

            // Cand 2: SetFeatureModeExt(.exerciseHR, .automatic)
            if workoutProbeSession?.activatedCandidate == nil && !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                workoutProbeSession?.didTestExercise = true
                workoutProbeSession?.candidateReceivedUnsolicited = false
                await sendProbeTX(
                    OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .automatic),
                    label: "Cand2 SetFeatureModeExt(exerciseHR=0x03, mode=automatic=0x01)"
                )
                wasCancelled = await sleepProbeWindow(seconds: 0.5)
                if !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                    await sendProbeTX(OuraProtocolRequests.getFeatureStatus(.exerciseHR), label: "Cand2 GetFeatureStatus(exerciseHR=0x03)")
                    wasCancelled = await sleepProbeWindow(seconds: 0.4)
                }
                if !wasCancelled, didFeatureActivate(.exerciseHR, requestedMode: .automatic) {
                    workoutProbeSession?.activatedCandidate = "Cand 2: SetFeatureModeExt(exerciseHR=0x03, automatic=0x01)"
                    appendProbeNote("Activated via Cand 2; jumping to LISTEN.")
                }
            }

            // Cand 3: SetFeatureModeExt(.daytimeHR, .requested)
            if workoutProbeSession?.activatedCandidate == nil && !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                workoutProbeSession?.didTestDaytime = true
                workoutProbeSession?.candidateReceivedUnsolicited = false
                await sendProbeTX(
                    OuraProtocolRequests.setFeatureModeExtended(.daytimeHR, mode: .requested),
                    label: "Cand3 SetFeatureModeExt(daytimeHR=0x02, mode=requested=0x02)"
                )
                wasCancelled = await sleepProbeWindow(seconds: 0.5)
                if !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                    await sendProbeTX(OuraProtocolRequests.getFeatureStatus(.daytimeHR), label: "Cand3 GetFeatureStatus(daytimeHR=0x02)")
                    wasCancelled = await sleepProbeWindow(seconds: 0.4)
                }
                if !wasCancelled, didFeatureActivate(.daytimeHR, requestedMode: .requested) {
                    workoutProbeSession?.activatedCandidate = "Cand 3: SetFeatureModeExt(daytimeHR=0x02, requested=0x02)"
                    appendProbeNote("Activated via Cand 3; jumping to LISTEN.")
                }
            }

            // Cand 4: SetFeatureModeExt(.daytimeHR, .requestedSubscription)
            if workoutProbeSession?.activatedCandidate == nil && !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                workoutProbeSession?.didTestDaytime = true
                workoutProbeSession?.candidateReceivedUnsolicited = false
                await sendProbeTX(
                    OuraProtocolRequests.setFeatureModeExtended(.daytimeHR, mode: .requestedSubscription),
                    label: "Cand4 SetFeatureModeExt(daytimeHR=0x02, mode=requestedSubscription=0x03)"
                )
                wasCancelled = await sleepProbeWindow(seconds: 0.5)
                if !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                    await sendProbeTX(OuraProtocolRequests.getFeatureStatus(.daytimeHR), label: "Cand4 GetFeatureStatus(daytimeHR=0x02)")
                    wasCancelled = await sleepProbeWindow(seconds: 0.4)
                }
                if !wasCancelled, didFeatureActivate(.daytimeHR, requestedMode: .requestedSubscription) {
                    workoutProbeSession?.activatedCandidate = "Cand 4: SetFeatureModeExt(daytimeHR=0x02, requestedSubscription=0x03)"
                    appendProbeNote("Activated via Cand 4; jumping to LISTEN.")
                }
            }

            // Cand 5: SetRealtimeMeasurements(enabled: true) (0x06 -> 0x07)
            if workoutProbeSession?.activatedCandidate == nil && !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                workoutProbeSession?.didTestRealtime = true
                workoutProbeSession?.realtimeAckStatus = nil
                workoutProbeSession?.candidateReceivedUnsolicited = false
                await sendProbeTX(
                    OuraProtocolRequests.setRealtimeMeasurements(enabled: true),
                    label: "Cand5 SetRealtimeMeasurements(0x06 enabled=true)"
                )
                wasCancelled = await sleepProbeWindow(seconds: 0.8)
                if !wasCancelled,
                   (workoutProbeSession?.realtimeAckStatus == 0x00 || (workoutProbeSession?.candidateReceivedUnsolicited ?? false)) {
                    workoutProbeSession?.activatedCandidate = "Cand 5: SetRealtimeMeasurements(0x06 enabled=true)"
                    appendProbeNote("Activated via Cand 5 (0x06/0x07 OK or unsolicited RX).")
                }
            }
        }

        // Step C & D: Listen window with periodic read-only 15s micro-polls (for >= 10s captures) or single end-of-listen poll (< 10s).
        // Uses probe-local in-memory `probePollCursorTs` so `lastSyncedRingTimestamp` is NEVER mutated.
        let clampedListen = max(0.0, listenSeconds)
        if !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
            if clampedListen >= 10.0 {
                let pollInterval = 15.0
                var elapsedListen = 0.0
                var pollIndex = 0
                while elapsedListen < clampedListen && !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                    let segment = min(pollInterval, clampedListen - elapsedListen)
                    setProbePhase(.unsolicitedListen)
                    appendProbeNote("Listening for unsolicited notifications (\(String(format: "%.1f", segment))s segment, \(String(format: "%.0f", elapsedListen))s->\(String(format: "%.0f", elapsedListen + segment))s)...")
                    wasCancelled = await sleepProbeWindow(seconds: segment)
                    elapsedListen += segment
                    if !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                        pollIndex += 1
                        setProbePhase(.flashMicroPoll)
                        let pollCursor = workoutProbeSession?.probePollCursorTs ?? savedCursor
                        await sendProbeTX(
                            OuraProtocolRequests.getEvents(startTimestamp: pollCursor, maxEvents: 32),
                            label: "GetEventsReadOnly#\(pollIndex)(startTs=\(pollCursor), maxEvents=32)"
                        )
                        wasCancelled = await sleepProbeWindow(seconds: 1.5)
                    }
                }
            } else {
                setProbePhase(.unsolicitedListen)
                appendProbeNote("Listening for unsolicited notifications (\(String(format: "%.1f", clampedListen))s)...")
                wasCancelled = await sleepProbeWindow(seconds: clampedListen)
                if !wasCancelled && isProbeLinkAlive() && !Task.isCancelled {
                    setProbePhase(.flashMicroPoll)
                    let pollCursor = workoutProbeSession?.probePollCursorTs ?? savedCursor
                    await sendProbeTX(
                        OuraProtocolRequests.getEvents(startTimestamp: pollCursor, maxEvents: 32),
                        label: "GetEventsReadOnly(startTs=\(pollCursor), maxEvents=32)"
                    )
                    wasCancelled = await sleepProbeWindow(seconds: 1.5)
                }
            }
        }

        if !isProbeLinkAlive() && !wasCancelled && !Task.isCancelled {
            workoutProbeSession?.disconnectedMidProbe = true
            appendProbeNote("Ring disconnected or lost authentication mid-probe.")
        }

        // Step E: Guaranteed teardown (uses uncancelled sleeps so LED/sensor restore always transmits if still connected)
        setProbePhase(.teardown)
        let origExercise = workoutProbeSession?.origExerciseMode ?? .off
        let origDaytime = workoutProbeSession?.origDaytimeMode ?? .automatic
        let testedExercise = workoutProbeSession?.didTestExercise ?? false
        let testedDaytime = workoutProbeSession?.didTestDaytime ?? false
        let testedRealtime = workoutProbeSession?.didTestRealtime ?? false

        if canWriteToRing {
            if testedExercise {
                await sendProbeTX(
                    OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: origExercise),
                    label: String(format: "RestoreFeatureModeExt(exerciseHR=0x03, mode=0x%02X)", origExercise.rawValue),
                    ignoreCancellation: true
                )
            }
            if testedDaytime && canWriteToRing {
                await sendProbeTX(
                    OuraProtocolRequests.setFeatureModeExtended(.daytimeHR, mode: origDaytime),
                    label: String(format: "RestoreFeatureModeExt(daytimeHR=0x02, mode=0x%02X)", origDaytime.rawValue),
                    ignoreCancellation: true
                )
            }
            if testedRealtime && canWriteToRing {
                await sendProbeTX(
                    OuraProtocolRequests.setRealtimeMeasurements(enabled: false),
                    label: "RestoreRealtimeMeasurements(0x06 enabled=false)",
                    ignoreCancellation: true
                )
            }
            await sleepUncancelled(seconds: 0.5)
            if canWriteToRing {
                await sendProbeTX(
                    OuraProtocolRequests.getFeatureStatus(.exerciseHR),
                    label: "GetFeatureStatus(exerciseHR=0x03 post-teardown)",
                    ignoreCancellation: true
                )
            }
            if canWriteToRing {
                await sendProbeTX(
                    OuraProtocolRequests.getFeatureStatus(.daytimeHR),
                    label: "GetFeatureStatus(daytimeHR=0x02 post-teardown)",
                    ignoreCancellation: true
                )
                await sleepUncancelled(seconds: 0.5)
            }
        } else {
            appendProbeNote("Skipped teardown TX because ring is disconnected.")
        }

        // Step F: Final read-only post-teardown flash poll (catches workout-end summary/HR flush packets without mutating persisted cursor)
        if !wasCancelled && !Task.isCancelled && isProbeLinkAlive() {
            wasCancelled = await sleepProbeWindow(seconds: 1.5)
            if !wasCancelled && !Task.isCancelled && isProbeLinkAlive() {
                setProbePhase(.postTeardownPoll)
                let finalPollCursor = workoutProbeSession?.probePollCursorTs ?? savedCursor
                await sendProbeTX(
                    OuraProtocolRequests.getEvents(startTimestamp: finalPollCursor, maxEvents: 32),
                    label: "GetEventsPostTeardown(startTs=\(finalPollCursor), maxEvents=32)"
                )
                wasCancelled = await sleepProbeWindow(seconds: 1.5)
            }
        }

        if wasCancelled || Task.isCancelled {
            await logger.log(.ble, level: .warning, "Workout HR (0x22) probe cancelled; teardown completed cleanly")
            throw CancellationError()
        }

        let completedAt = Date()
        let session = workoutProbeSession ?? WorkoutProbeSession(
            startedAt: startedAt,
            savedCursor: savedCursor,
            probePollCursorTs: savedCursor
        )
        let reportText = formatWorkoutProbeReport(session: session, completedAt: completedAt)

        await logger.log(
            .ble,
            level: .info,
            "Workout HR (0x22) probe completed: tx=\(session.txCount), rx=\(session.rxCount), unsolicited=\(session.unsolicitedPacketCount), polled=\(session.polledPacketCount), cursor=\(lastSyncedRingTimestamp)"
        )

        return WorkoutFeatureProbeResult(
            startedAt: startedAt,
            completedAt: completedAt,
            firmwareVersion: latestTelemetry.firmwareVersion,
            batteryPercentage: latestTelemetry.batteryPercent,
            txCount: session.txCount,
            rxCount: session.rxCount,
            unsolicitedPacketCount: session.unsolicitedPacketCount,
            polledPacketCount: session.polledPacketCount,
            reportText: reportText
        )
    }

    // MARK: - Live Workout HR Streaming (v0.8 — 0x22 Exercise HR + 6s 0x73/0x80 Micro-Poll)

    /// Activates Gen 3 Exercise HR mode (`2F 03 22 03 02`) and streams live heart rate readings
    /// via 6-second read-only flash micro-polls (`0x73` PPG+ACM spectral tracker with `0x80` IBI fallback)
    /// without mutating the persisted `lastSyncedRingTimestamp` cursor.
    public func startWorkoutHRStream() async throws {
        guard canWriteToRing else {
            await logger.log(.ble, level: .error, "Rejected startWorkoutHRStream: ring not connected")
            throw BLEEngineError.notConnected
        }
        guard state == .connected(authenticated: true) else {
            await logger.log(.ble, level: .error, "Rejected startWorkoutHRStream: ring not authenticated")
            throw BLEEngineError.notAuthenticated
        }
        guard !workoutProbeActive else {
            await logger.log(.ble, level: .warning, "Rejected startWorkoutHRStream while diagnostic probe is active")
            throw BLEEngineError.workoutProbeAlreadyInProgress
        }
        guard !wantsWorkoutStream else {
            await logger.log(.ble, level: .warning, "Rejected duplicate startWorkoutHRStream while already active")
            throw BLEEngineError.workoutStreamAlreadyActive
        }

        // Pause/cancel any active bulk history sync cleanly without advancing the persisted sync cursor.
        autoSyncTask?.cancel()
        autoSyncTask = nil
        if paginationState.isActive {
            stopPaginationWithoutAdvancingCursor(reason: "workout_stream_start")
        }

        wantsWorkoutStream = true
        workoutStreamStartedAt = Date()
        workoutPollCursorTs = lastSyncedRingTimestamp
        ehrTracker.reset()
        pendingWorkoutEhrEvents.removeAll()
        workoutReconnectTask?.cancel()
        workoutReconnectTask = nil
        workoutResumeTask?.cancel()
        workoutResumeTask = nil
        updateWorkoutStreamState(.starting)

        await logger.log(.ble, level: .info, "Starting live Workout HR stream (0x22 exerciseHR=.requested, pollCursor=\(workoutPollCursorTs))")

        let activated = await activateExerciseHRMode()
        guard activated, wantsWorkoutStream, canWriteToRing, state == .connected(authenticated: true) else {
            wantsWorkoutStream = false
            workoutStreamStartedAt = nil
            let reason = "Ring did not acknowledge Exercise HR activation (2f 03 22 03 02)."
            updateWorkoutStreamState(.failed(reason))
            await logger.log(.ble, level: .error, "startWorkoutHRStream failed: \(reason)")
            throw BLEEngineError.workoutStreamActivationFailed(reason)
        }

        updateWorkoutStreamState(.streaming)
        startWorkoutPollLoop()
    }

    /// Stops live Exercise HR streaming cleanly and turns off the ring's green LED (`2F 03 22 03 00`).
    /// Safe to call repeatedly (idempotent).
    public func stopWorkoutHRStream() async {
        let wasActive = wantsWorkoutStream || workoutStreamState != .idle
        wantsWorkoutStream = false
        workoutStreamStartedAt = nil
        workoutPollTask?.cancel()
        workoutPollTask = nil
        workoutReconnectTask?.cancel()
        workoutReconnectTask = nil
        workoutResumeTask?.cancel()
        workoutResumeTask = nil
        finishPendingWorkoutActivation(success: false)
        flushPendingWorkoutEhrEvents()
        ehrTracker.reset()

        if wasActive && workoutStreamState != .idle {
            updateWorkoutStreamState(.stopping)
        }

        if canWriteToRing {
            sendRawData(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .off))
            await logger.log(.ble, level: .info, "Stopped live Workout HR stream; sent Exercise HR LED-off (2f 03 22 03 00)")
        } else if wasActive {
            await logger.log(.ble, level: .info, "Stopped live Workout HR stream while disconnected")
        }

        if workoutStreamState != .idle {
            updateWorkoutStreamState(.idle)
        }
    }

    /// Defensive LED-off command (`2F 03 22 03 00`) for relaunch recovery if an orphaned active workout
    /// was found in SQLite while no live workout stream is running.
    public func ensureExerciseHRStopped() async {
        guard canWriteToRing,
              state == .connected(authenticated: true),
              !wantsWorkoutStream,
              !workoutProbeActive else {
            return
        }
        sendRawData(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .off))
        await logger.log(.ble, level: .info, "Sent defensive Exercise HR LED-off (2f 03 22 03 00)")
    }

    // MARK: - Ring Hardware Feature Query & Mode Control (v0.9 — 0x2F/0x20..0x23)

    /// Queries the current capability and active mode of a single ring hardware feature via `0x2F / 0x20`
    /// and awaits the matching `0x2F / 0x21` response.
    public func queryFeatureStatus(_ feature: OuraFeatureId) async throws -> RingFeatureStatus {
        guard canWriteToRing else {
            await logger.log(.ble, level: .error, "Rejected queryFeatureStatus(\(feature.displayName)): ring not connected")
            throw BLEEngineError.notConnected
        }
        guard state == .connected(authenticated: true) else {
            await logger.log(.ble, level: .error, "Rejected queryFeatureStatus(\(feature.displayName)): ring not authenticated")
            throw BLEEngineError.notAuthenticated
        }
        guard !workoutProbeActive else {
            throw BLEEngineError.workoutProbeAlreadyInProgress
        }
        guard !wantsWorkoutStream else {
            throw BLEEngineError.workoutStreamAlreadyActive
        }
        guard pendingFeatureStatusContinuation == nil else {
            throw BLEEngineError.featureOperationAlreadyInProgress
        }

        let request = OuraProtocolRequests.getFeatureStatus(feature)
        let timeoutNanos = featureQueryTimeoutNanos

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RingFeatureStatus, any Error>) in
                self.pendingFeatureStatusFeature = feature
                self.pendingFeatureStatusContinuation = continuation
                self.featureStatusTimeoutTask?.cancel()
                self.featureStatusTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: timeoutNanos)
                    guard !Task.isCancelled else { return }
                    await self?.handleFeatureStatusTimeout(for: feature)
                }
                self.sendRawData(request)
                self.log(.debug, String(format: "Sent GetFeatureStatus (0x2F/0x20) for %@ (0x%02X)", feature.displayName, feature.rawValue))
            }
        } onCancel: {
            Task { [weak self] in
                await self?.finishPendingFeatureStatus(result: .failure(CancellationError()))
            }
        }
    }

    /// Sequentially queries the provided ring hardware features with safe BLE TX pacing (`250 ms`),
    /// gracefully skipping individual features that time out (unsupported on older firmware).
    public func queryAllFeatureStatuses(
        _ features: [OuraFeatureId] = OuraFeatureId.allCases
    ) async throws -> [RingFeatureStatus] {
        guard canWriteToRing else {
            throw BLEEngineError.notConnected
        }
        guard state == .connected(authenticated: true) else {
            throw BLEEngineError.notAuthenticated
        }
        guard !workoutProbeActive else {
            throw BLEEngineError.workoutProbeAlreadyInProgress
        }
        guard !wantsWorkoutStream else {
            throw BLEEngineError.workoutStreamAlreadyActive
        }

        var results: [RingFeatureStatus] = []
        results.reserveCapacity(features.count)

        for (idx, feature) in features.enumerated() {
            try Task.checkCancellation()
            if idx > 0 && featureQuerySpacingNanos > 0 {
                try await Task.sleep(nanoseconds: featureQuerySpacingNanos)
            }
            do {
                let status = try await queryFeatureStatus(feature)
                results.append(status)
            } catch BLEEngineError.featureQueryTimedOut {
                await logger.log(.ble, level: .warning, "Feature status query timed out for \(feature.displayName); skipping")
            }
        }
        return results
    }

    /// Updates a ring hardware feature mode via `0x2F / 0x22`, awaits the `0x2F / 0x23` ACK,
    /// and verifies the resulting status with a follow-up `0x2F / 0x20` read-back.
    public func setFeatureMode(
        _ feature: OuraFeatureId,
        mode: OuraFeatureMode
    ) async throws -> RingFeatureStatus {
        guard canWriteToRing else {
            await logger.log(.ble, level: .error, "Rejected setFeatureMode(\(feature.displayName)): ring not connected")
            throw BLEEngineError.notConnected
        }
        guard state == .connected(authenticated: true) else {
            await logger.log(.ble, level: .error, "Rejected setFeatureMode(\(feature.displayName)): ring not authenticated")
            throw BLEEngineError.notAuthenticated
        }
        guard !workoutProbeActive else {
            throw BLEEngineError.workoutProbeAlreadyInProgress
        }
        guard !wantsWorkoutStream else {
            throw BLEEngineError.workoutStreamAlreadyActive
        }
        guard pendingFeatureSetContinuation == nil, pendingFeatureStatusContinuation == nil else {
            throw BLEEngineError.featureOperationAlreadyInProgress
        }

        let request = OuraProtocolRequests.setFeatureModeExtended(feature, mode: mode)
        let timeoutNanos = featureQueryTimeoutNanos

        let ackStatus = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt8, any Error>) in
                self.pendingFeatureSetFeature = feature
                self.pendingFeatureSetContinuation = continuation
                self.featureSetTimeoutTask?.cancel()
                self.featureSetTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: timeoutNanos)
                    guard !Task.isCancelled else { return }
                    await self?.handleFeatureSetTimeout(for: feature)
                }
                self.sendRawData(request)
                self.log(.info, String(format: "Sent SetFeatureModeExt (0x2F/0x22) for %@ (0x%02X -> mode 0x%02X)", feature.displayName, feature.rawValue, mode.rawValue))
            }
        } onCancel: {
            Task { [weak self] in
                await self?.finishPendingFeatureSet(result: .failure(CancellationError()))
            }
        }

        guard ackStatus == 0x00 else {
            await logger.log(.ble, level: .error, String(format: "Ring rejected SetFeatureModeExt for %@ (status=0x%02X)", feature.displayName, ackStatus))
            throw BLEEngineError.featureModeRejected(feature, status: ackStatus)
        }

        try Task.checkCancellation()
        if featureQuerySpacingNanos > 0 {
            try await Task.sleep(nanoseconds: featureQuerySpacingNanos)
        }
        return try await queryFeatureStatus(feature)
    }

    /// Sends raw byte payload to the ring write characteristic (or test write hook when configured).
    public func sendRawData(_ data: Data) {
        if let handler = testWriteHandler {
            handler(data)
            return
        }
        guard let peripheral = activePeripheral, let writeChar = writeCharacteristic else {
            return
        }
        let writeType: CBCharacteristicWriteType = writeChar.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(data, for: writeChar, type: writeType)
    }

    // MARK: - Internal / Delegate Handlers (invoked via BLECentralBridge or Tests)

    internal func handleCentralStateChange(cbState: CBManagerState, authStatus: CBManagerAuthorization) {
        switch cbState {
        case .poweredOn:
            isCentralPoweredOn = true
            log(.info, "Bluetooth central powered on")
            if state == .poweredOff || state == .unauthorized || state == .unsupported {
                updateState(.disconnected)
            }
            if pendingRestoredPeripheral != nil {
                processPendingRestoredPeripheral()
            } else if pendingAutoReconnect, !userInitiatedDisconnect, state == .disconnected, let uuid = lastRingUUID {
                pendingAutoReconnect = false
                log(.info, "Bluetooth powered on; executing queued auto-reconnect for \(uuid.uuidString)")
                _ = initiateConnect(to: uuid)
            }
        case .unsupported:
            isCentralPoweredOn = false
            log(.warning, "Bluetooth LE unsupported on this device")
            updateState(.unsupported)
        case .unauthorized:
            isCentralPoweredOn = false
            log(.warning, "Bluetooth permission unauthorized")
            updateState(.unauthorized)
        case .poweredOff:
            isCentralPoweredOn = false
            if authStatus == .denied || authStatus == .restricted {
                log(.warning, "Bluetooth authorization denied/restricted")
                updateState(.unauthorized)
            } else {
                log(.warning, "Bluetooth powered off")
                updateState(.poweredOff)
            }
        case .resetting, .unknown:
            isCentralPoweredOn = false
            if authStatus == .denied || authStatus == .restricted {
                updateState(.unauthorized)
            } else {
                updateState(.poweredOff)
            }
        @unknown default:
            isCentralPoweredOn = false
            updateState(.poweredOff)
        }
    }

    fileprivate func handleDiscoveredPeripheral(identifier: UUID, name: String, rssi: Int) {
        log(.debug, "Discovered ring '\(name)' (\(identifier.uuidString)) RSSI=\(rssi)")
        discoveryContinuation?.yield(DiscoveredRing(id: identifier, name: name, rssi: rssi))
    }

    fileprivate func handleConnected(peripheral: CBPeripheral) {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        autoSyncTask?.cancel()
        autoSyncTask = nil
        finishPendingProvisioning(result: .failure(BLEEngineError.notConnected))
        finishPendingFeatureOperations(error: BLEEngineError.notConnected)
        resetConnectionHandshakeState()
        latestTelemetry = RingTelemetry()
        updateChargingState(false)
        self.activePeripheral = peripheral
        updateState(.discoveringServices)
        log(.info, "Connected to peripheral \(peripheral.identifier.uuidString); discovering GATT services")
        peripheral.discoverServices([
            GATTConstants.serviceUUID,
            GATTConstants.batteryServiceUUID,
            GATTConstants.deviceInformationServiceUUID
        ])
    }

    internal func handleDidFailToConnect(error: (any Error)?) {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        autoSyncTask?.cancel()
        autoSyncTask = nil
        finishPendingProvisioning(result: .failure(BLEEngineError.notConnected))
        finishPendingFeatureOperations(error: BLEEngineError.notConnected)
        cancelPagination(reason: "connect_failed")
        updateChargingState(false)
        clearPeripheralState()
        if let error = error {
            log(.error, "Failed to connect to peripheral: \(error.localizedDescription)")
            updateState(.error("Failed to connect: \(error.localizedDescription)"))
        } else {
            log(.warning, "Failed to connect to peripheral")
            updateState(.disconnected)
        }
        if isBackgroundSyncSessionActive {
            finishBackgroundSyncSession(outcome: "Connect Failed", eventsDrained: 0)
        }
    }

    internal func handleDisconnected(error: (any Error)?) {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        autoSyncTask?.cancel()
        autoSyncTask = nil
        finishPendingProvisioning(result: .failure(BLEEngineError.notConnected))
        finishPendingWorkoutActivation(success: false)
        finishPendingFeatureOperations(error: BLEEngineError.notConnected)
        cancelPagination(reason: "peripheral_disconnected")
        updateChargingState(false)
        clearPeripheralState()
        enqueueReassemblyReset()
        if let error = error {
            let cbCode: CBError.Code?
            if let cbError = error as? CBError {
                cbCode = cbError.code
            } else {
                let nsError = error as NSError
                cbCode = (nsError.domain == CBErrorDomain) ? CBError.Code(rawValue: nsError.code) : nil
            }
            if cbCode == .connectionTimeout || cbCode == .peripheralDisconnected {
                log(.info, "Ring disconnected (idle/timeout): \(error.localizedDescription)")
                updateState(.disconnected)
            } else {
                log(.error, "Peripheral disconnected with error: \(error.localizedDescription)")
                updateState(.error("Disconnected: \(error.localizedDescription)"))
            }
        } else {
            log(.info, "Peripheral disconnected cleanly")
            updateState(.disconnected)
        }

        if wantsWorkoutStream && !userInitiatedDisconnect {
            workoutPollTask?.cancel()
            workoutPollTask = nil
            workoutResumeTask?.cancel()
            workoutResumeTask = nil
            flushPendingWorkoutEhrEvents()
            updateWorkoutStreamState(.reconnecting)
            scheduleWorkoutReconnect()
        } else if isBackgroundSyncSessionActive {
            finishBackgroundSyncSession(
                outcome: "Disconnected",
                eventsDrained: paginationState.totalEventsReceived
            )
        }
    }

    fileprivate func handleDiscoveredCharacteristics(service: CBService) {
        guard let characteristics = service.characteristics else { return }

        for char in characteristics {
            if char.uuid == GATTConstants.writeUUID {
                self.writeCharacteristic = char
                self.isWriteReady = true
                log(.info, "Discovered Oura write characteristic (98ed0002) properties=\(describeProperties(char.properties))")
            } else if char.uuid == GATTConstants.notifyUUID {
                self.notifyCharacteristic = char
                self.isNotifyReady = true
                self.isNotifyEnabled = char.isNotifying
                log(.debug, "Discovered Oura notify characteristic (98ed0003); enabling notifications")
                self.activePeripheral?.setNotifyValue(true, for: char)
            } else if char.uuid == GATTConstants.batteryLevelUUID {
                self.batteryLevelCharacteristic = char
                log(.debug, "Discovered GATT Battery Level characteristic (2A19); reading value")
                self.activePeripheral?.readValue(for: char)
            } else if char.uuid == GATTConstants.firmwareRevisionUUID {
                self.firmwareRevisionCharacteristic = char
                log(.debug, "Discovered GATT Firmware Revision characteristic (2A26); reading value")
                self.activePeripheral?.readValue(for: char)
            }
        }

        beginAuthIfReady()
    }

    fileprivate func handleNotificationStateUpdated(characteristic: CBCharacteristic) {
        guard characteristic.uuid == GATTConstants.notifyUUID else { return }
        self.isNotifyEnabled = characteristic.isNotifying
        log(.debug, "Notify characteristic state updated: isNotifying=\(characteristic.isNotifying)")
        beginAuthIfReady()
    }

    internal func handleGATTBatteryLevel(data: Data) {
        guard let rawByte = data.first else { return }
        let percent = min(100, max(0, Int(rawByte)))
        updateTelemetry(batteryPercent: percent)
        log(.info, "GATT Battery Level (0x2A19): \(percent)%")
    }

    internal func handleGATTFirmwareRevision(data: Data) {
        guard let rawString = String(data: data, encoding: .utf8) else { return }
        let version = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty else { return }
        updateTelemetry(firmwareVersion: version)
        log(.info, "GATT Firmware Revision (0x2A26): \(version)")
    }

    internal func handleDidWriteValue(characteristicUUID: String, error: (any Error)?) {
        if let error {
            log(.error, "GATT write error on \(characteristicUUID): \(error.localizedDescription)")
        }
    }

    internal func handleGATTError(context: String, error: any Error) {
        log(.error, "GATT error (\(context)): \(error.localizedDescription)")
        if state == .discoveringServices || state == .authenticating {
            updateState(.error("GATT error (\(context)): \(error.localizedDescription)"))
        }
    }

    /// Enqueues an incoming BLE notification chunk synchronously onto the strict-FIFO ordered RX stream.
    internal nonisolated func enqueueIncomingNotification(_ data: Data) {
        incomingActionContinuation.yield(.notification(data))
    }

    /// Enqueues a reassembly buffer reset onto the strict-FIFO ordered RX stream.
    internal nonisolated func enqueueReassemblyReset() {
        incomingActionContinuation.yield(.reset)
    }

    /// Awaits completion of all previously enqueued FIFO RX actions (for deterministic unit testing).
    internal func flushIncomingQueueForTesting() async {
        await withCheckedContinuation { continuation in
            incomingActionContinuation.yield(.barrier(continuation))
        }
    }

    private func startIncomingActionPump(stream: AsyncStream<IncomingBLEAction>) {
        guard incomingActionPumpTask == nil else { return }
        incomingActionPumpTask = Task { [weak self] in
            for await action in stream {
                guard let self else { break }
                await self.drainIncomingAction(action)
            }
        }
    }

    private func drainIncomingAction(_ action: IncomingBLEAction) async {
        switch action {
        case .notification(let data):
            await handleIncomingNotification(data: data)
        case .reset:
            await reassemblyEngine.reset()
        case .barrier(let continuation):
            continuation.resume()
        }
    }

    public func handleIncomingNotification(data: Data) async {
        let packets = await reassemblyEngine.ingestChunk(data)
        for packet in packets {
            await processPacket(packet)
        }
    }

    // MARK: - Internal Test Helpers

    internal func simulateCharacteristicReadiness(writeReady: Bool? = nil, notifyReady: Bool? = nil, isNotifying: Bool? = nil) {
        if let writeReady { self.isWriteReady = writeReady }
        if let notifyReady { self.isNotifyReady = notifyReady }
        if let isNotifying { self.isNotifyEnabled = isNotifying }
        beginAuthIfReady()
    }

    internal func enterScanningForTesting(timeoutSeconds: TimeInterval) {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        updateState(.scanning)
        scheduleScanTimeout(timeoutSeconds: timeoutSeconds)
    }

    internal func enterDiscoveringServicesForTesting() {
        updateState(.discoveringServices)
    }

    // MARK: - Packet Processing & Pagination

    private func processPacket(_ packet: Packet) async {
        // 0. Capture every assembled packet when Workout HR (0x22) diagnostic probe is active
        if workoutProbeActive {
            recordWorkoutProbeRX(packet)
            // Keep probe strictly read-only: never mutate sync cursor, trigger pagination, or emit probe events to SyncCoordinator.
            if packet.tag == 0x11 || packet.isHistoryEvent {
                return
            }
        }

        // 0b. Intercept live Workout HR feature ACKs and micro-poll packets while streaming (strictly cursor-isolated)
        if wantsWorkoutStream && !workoutProbeActive {
            if handleWorkoutStreamPacket(packet) {
                return
            }
        }

        // 1. Authentication Challenge Nonce (0x2F ext 0x2C)
        if packet.tag == 0x2f, let extTag = packet.extendedTag, extTag == 0x2c {
            let nonce = Data(packet.payload.dropFirst())
            self.pendingChallengeNonce = nonce
            await logger.log(.ble, level: .info, "Received auth challenge nonce (\(nonce.count) bytes)")

            do {
                let ciphertext = try OuraAuthCrypto.encryptNonce(nonce, key: authKey)
                let authResponse = OuraProtocolRequests.authenticate(ciphertext: ciphertext)
                sendRawData(authResponse)
                await logger.log(.ble, level: .debug, "Sent AES-128 auth response (0x2F/0x2D)")
            } catch {
                await logger.log(.ble, level: .error, "Crypto error during auth challenge: \(error.localizedDescription)")
                updateState(.error("Crypto error during auth challenge: \(error.localizedDescription)"))
            }
            return
        }

        // 2. Authentication Status Result (0x2F ext 0x2E)
        if packet.tag == 0x2f, let extTag = packet.extendedTag, extTag == 0x2e {
            let statusByte = packet.payload.dropFirst().first ?? 0xFF
            let result = AuthResult(byte: statusByte)

            if result.isSuccess {
                if let peripheralId = activePeripheral?.identifier {
                    saveLastRingUUID(peripheralId)
                }
                await logger.log(.ble, level: .info, "Authentication succeeded (status=0x00)")
                updateState(.connected(authenticated: true))
                synchronizeClock()
                if wantsWorkoutStream {
                    workoutReconnectTask?.cancel()
                    workoutReconnectTask = nil
                    workoutResumeTask?.cancel()
                    workoutResumeTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        await self?.resumeWorkoutAfterReconnect()
                    }
                } else if autoSyncOnConnect {
                    autoSyncTask?.cancel()
                    autoSyncTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        await self?.runAutoSyncAfterConnect()
                    }
                }
            } else {
                await logger.log(.ble, level: .error, "Authentication failed: \(result) (0x\(String(format: "%02X", statusByte)))")
                updateState(.error("Authentication failed with code: \(result)"))
            }
            return
        }

        // 2b. Extended Feature Status (0x2F ext 0x21) & SetFeatureModeExtended ACK (0x2F ext 0x23)
        if packet.tag == 0x2F, let extTag = packet.extendedTag, extTag == 0x21 {
            let b = Array(packet.payload)
            if b.count >= 3 {
                let fid = b[1]
                let rawMode = b[2]
                let statusByte: UInt8 = b.count >= 4 ? b[3] : 0
                let stateByte: UInt8 = b.count >= 5 ? b[4] : 0
                let subByte: UInt8 = b.count >= 6 ? b[5] : 0
                await logger.log(
                    .ble,
                    level: .info,
                    String(format: "Feature status (0x2F/0x21): fid=0x%02X mode=0x%02X status=0x%02X state=0x%02X sub=0x%02X", fid, rawMode, statusByte, stateByte, subByte)
                )
                if let pendingFeature = pendingFeatureStatusFeature, pendingFeature.rawValue == fid {
                    let featureStatus = RingFeatureStatus(
                        feature: pendingFeature,
                        rawMode: rawMode,
                        status: statusByte,
                        state: stateByte,
                        subscription: subByte
                    )
                    finishPendingFeatureStatus(result: .success(featureStatus))
                }
            } else {
                await logger.log(.ble, level: .warning, "Received truncated feature status (0x2F/0x21) (\(b.count)B)")
            }
            return
        }

        if packet.tag == 0x2F, let extTag = packet.extendedTag, extTag == 0x23 {
            let b = Array(packet.payload)
            if b.count >= 3 {
                let fid = b[1]
                let ackStatus = b[2]
                await logger.log(
                    .ble,
                    level: .info,
                    String(format: "SetFeatureModeExt ACK (0x2F/0x23): fid=0x%02X status=0x%02X", fid, ackStatus)
                )
                if let pendingFeature = pendingFeatureSetFeature, pendingFeature.rawValue == fid {
                    finishPendingFeatureSet(result: .success(ackStatus))
                }
            } else {
                await logger.log(.ble, level: .warning, "Received truncated SetFeatureModeExt ACK (0x2F/0x23) (\(b.count)B)")
            }
            return
        }

        // 3. Battery Status Response (Tag 0x0D, response to 0x0C)
        if packet.tag == 0x0D {
            if let rawByte = packet.payload.first {
                let percent = min(100, max(0, Int(rawByte)))
                updateTelemetry(batteryPercent: percent)
                if packet.payload.count >= 2 {
                    let chargingByte = packet.payload[packet.payload.startIndex + 1]
                    let isCharging = (chargingByte != 0x00)
                    updateChargingState(isCharging)
                    let chargingHex = String(format: "0x%02X", chargingByte)
                    await logger.log(.ble, level: .info, "Battery response (0x0D): \(percent)% (charging=\(chargingHex))")
                } else {
                    await logger.log(.ble, level: .info, "Battery response (0x0D): \(percent)%")
                }
            } else {
                await logger.log(.ble, level: .warning, "Received empty battery response (0x0D)")
            }
            return
        }

        // 4. Firmware Version Response (Tag 0x09, response to 0x08)
        if packet.tag == 0x09 {
            if let parsed = parseFirmwareResponse(from: packet.payload) {
                updateTelemetry(firmwareVersion: parsed.firmwareVersion)
                await logger.log(.ble, level: .info, "Firmware response (0x09): \(parsed.logSummary)")
            } else {
                await logger.log(.ble, level: .warning, "Received empty firmware response (0x09)")
            }
            return
        }

        // 5. Auth Key Provisioning Acknowledgment (Tag 0x25, response to 0x24)
        if packet.tag == 0x25 {
            let statusByte = packet.payload.first
            let statusText = statusByte.map { String(format: "0x%02X", $0) } ?? "empty"
            await logger.log(.ble, level: .info, "Key provisioning response (0x25): status=\(statusText)")

            if statusByte == 0x00 {
                if let provisionedKey = pendingProvisioningKey {
                    self.authKey = provisionedKey
                    updateLastSyncedTimestamp(0, emitStatus: true)
                    await logger.log(.ble, level: .info, "Key provisioning (0x25) accepted; updated active auth key and reset sync cursor")
                }
                finishPendingProvisioning(result: .success(()))

                if canWriteToRing {
                    didStartAuthForConnection = true
                    pendingChallengeNonce = nil
                    updateState(.authenticating)
                    await logger.log(.ble, level: .info, "Key provisioning (0x25) succeeded; re-triggering auth handshake (0x2F/0x2B)")
                    sendRawData(OuraProtocolRequests.authNonce())
                }
            } else {
                let errorCode = statusByte ?? 0xFF
                await logger.log(.ble, level: .error, "Key provisioning (0x25) rejected (status=\(statusText)); active auth key unchanged")
                finishPendingProvisioning(result: .failure(BLEEngineError.provisioningFailed(status: errorCode)))
            }
            return
        }

        // 6. Time Sync Acknowledgment (Tag 0x13, response to 0x12)
        // Real Gen 3 returns 4-byte LE ring uptime deciseconds at payload[0..<4].
        if packet.tag == 0x13 {
            let payloadHex = packet.payload.isEmpty ? "empty" : OuraAuthCrypto.dataToHexString(packet.payload)
            if packet.payload.count >= 4 {
                let ringUptime = packet.payload.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian
                }
                await logger.log(
                    .ble,
                    level: .info,
                    "TimeSync ACK (0x13) (\(packet.payload.count)B): ringUptime=\(ringUptime) raw=\(payloadHex)"
                )
                if lastSyncedRingTimestamp > ringUptime {
                    await logger.log(
                        .ble,
                        level: .warning,
                        "Detected ring reboot (lastSyncedTs=\(lastSyncedRingTimestamp) > ringUptime=\(ringUptime)); resetting sync cursor to 0"
                    )
                    updateLastSyncedTimestamp(0, emitStatus: true)
                }
            } else {
                await logger.log(.ble, level: .info, "TimeSync ACK (0x13) (\(packet.payload.count)B): \(payloadHex)")
            }
            return
        }

        // 7. History Sync Page Completion / Summary (Tag 0x11, response to 0x10)
        if packet.tag == 0x11 {
            let reportedEvents = packet.payload.first
            let bytesLeft: UInt32?
            if packet.payload.count >= 6 {
                bytesLeft = packet.payload.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: 2, as: UInt32.self).littleEndian
                }
            } else {
                bytesLeft = nil
            }
            let eventsText = reportedEvents.map(String.init) ?? "none"
            let bytesText = bytesLeft.map(String.init) ?? "n/a"
            await logger.log(
                .ble,
                level: .info,
                "History sync summary (0x11): eventsReceived=\(eventsText), bytesLeft=\(bytesText)"
            )
            await handleHistoryPageBoundary(
                reason: "0x11_completion",
                reportedEvents: reportedEvents,
                bytesLeft: bytesLeft
            )
            return
        }

        // 8. History Telemetry Events (Tag >= 0x41)
        if packet.isHistoryEvent {
            let event = RingEvent.from(packet: packet)
            eventContinuation?.yield(event)

            if paginationState.isActive {
                paginationState.eventsInCurrentPage += 1
                paginationState.totalEventsReceived += 1
                if event.timestampDeciseconds > paginationState.lastEventTimestamp {
                    paginationState.lastEventTimestamp = event.timestampDeciseconds
                }
                schedulePaginationIdleTimeout()
            }
            return
        }

        // 9. Catch-all for any unhandled control/error packet (< 0x41) so responses are never silently dropped
        let tagHex = String(format: "0x%02X", packet.tag)
        let payloadHex = packet.payload.isEmpty ? "empty" : OuraAuthCrypto.dataToHexString(packet.payload)
        await logger.log(
            .ble,
            level: .info,
            "Unhandled control packet \(tagHex) (\(packet.payload.count)B): \(payloadHex)"
        )
    }

    // MARK: - Private Helpers

    private var canWriteToRing: Bool {
        if testWriteHandler != nil { return true }
        return activePeripheral != nil && writeCharacteristic != nil
    }

    @discardableResult
    private func initiateConnect(to identifier: UUID) -> Bool {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        userInitiatedDisconnect = false
        pendingAutoReconnect = false
        resetConnectionHandshakeState()
        updateState(.connecting)
        log(.info, "Connecting to peripheral \(identifier.uuidString)")

        let started: Bool
        if let testConnect = testConnectHandler {
            started = testConnect(identifier)
        } else {
            started = bridge?.connect(to: identifier) ?? false
        }

        if !started {
            log(.warning, "Peripheral \(identifier.uuidString) could not be retrieved by CoreBluetooth; returning to disconnected")
            updateState(.disconnected)
        }
        return started
    }

    internal func saveLastRingUUID(_ uuid: UUID) {
        lastRingUUID = uuid
        if let ringKey = lastRingUUIDDefaultsKey {
            UserDefaults.standard.set(uuid.uuidString, forKey: ringKey)
        }
    }

    private func updateState(_ newState: BLEConnectionState) {
        let previous = state
        state = newState
        stateContinuation?.yield(newState)
        if previous != newState {
            log(.info, "State: \(previous) -> \(newState)")
        }
    }

    private func updateTelemetry(batteryPercent: Int? = nil, firmwareVersion: String? = nil) {
        let updated = RingTelemetry(
            batteryPercent: batteryPercent ?? latestTelemetry.batteryPercent,
            firmwareVersion: firmwareVersion ?? latestTelemetry.firmwareVersion
        )
        latestTelemetry = updated
        telemetryContinuation?.yield(updated)
    }

    private func updateChargingState(_ charging: Bool) {
        isRingCharging = charging
        chargingStateContinuation?.yield(charging)
    }

    private func updateLastSyncedTimestamp(_ ts: UInt32, emitStatus: Bool) {
        lastSyncedRingTimestamp = ts
        if let defaultsKey = syncCursorDefaultsKey {
            UserDefaults.standard.set(NSNumber(value: ts), forKey: defaultsKey)
        }
        if emitStatus {
            emitSyncStatus(
                isSyncing: latestSyncStatus.isSyncing,
                pagesCompleted: latestSyncStatus.pagesCompleted,
                eventsReceived: latestSyncStatus.eventsReceived,
                bytesRemaining: latestSyncStatus.bytesRemaining,
                progressFraction: latestSyncStatus.progressFraction
            )
        }
    }

    private func computeProgressFraction(bytesLeft: UInt32?) -> Double? {
        guard let rem = bytesLeft else { return nil }
        if rem == 0 {
            return 1.0
        }
        if let initial = paginationState.initialBytesRemaining, initial > 0 {
            let drained = Double(initial - min(initial, rem))
            return min(0.99, max(0.0, drained / Double(initial)))
        }
        return nil
    }

    private func runAutoSyncAfterConnect() async {
        guard !Task.isCancelled,
              state == .connected(authenticated: true),
              !paginationState.isActive,
              !wantsWorkoutStream,
              !workoutProbeActive else {
            return
        }
        if isBackgroundSyncSessionActive || isBackgroundMode {
            log(.info, "Auto-sync on connect (background): running bounded incremental history drain (maxPages=\(backgroundMaxPages))")
            requestBatteryStatus()
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, canWriteToRing, !paginationState.isActive else { return }
            requestHistorySync(startTimestamp: nil, maxEventsPerPage: 64, maxPages: backgroundMaxPages)
        } else {
            log(.info, "Auto-sync on connect: syncing battery, firmware, and incremental history")
            await syncDataAndTelemetry(includeFirmware: true)
        }
    }

    // MARK: - CoreBluetooth Background State Restoration (v1.0 — FR-BLE-02)

    /// Handles peripherals restored by iOS CoreBluetooth `centralManager(_:willRestoreState:)`.
    internal func handleWillRestoreState(descriptors: [RestoredPeripheralDescriptor]) {
        guard !descriptors.isEmpty else {
            log(.info, "CoreBluetooth willRestoreState invoked with 0 peripherals")
            return
        }
        // Prefer an already-connected peripheral, then connecting, then disconnected (preferring lastRingUUID on ties).
        let chosen = descriptors.min { lhs, rhs in
            let lRank = restorationPriority(lhs)
            let rRank = restorationPriority(rhs)
            if lRank != rRank { return lRank < rRank }
            let lMatches = (lhs.identifier == lastRingUUID)
            let rMatches = (rhs.identifier == lastRingUUID)
            return lMatches && !rMatches
        }!

        pendingRestoredPeripheral = chosen
        saveLastRingUUID(chosen.identifier)
        log(.info, "CoreBluetooth willRestoreState restored \(descriptors.count) peripheral(s); selected=\(chosen.identifier.uuidString) state=\(chosen.state)")

        if isCentralPoweredOn {
            processPendingRestoredPeripheral()
        }
    }

    private func restorationPriority(_ descriptor: RestoredPeripheralDescriptor) -> Int {
        switch descriptor.state {
        case .connected: return 0
        case .connecting: return 1
        case .disconnected: return 2
        }
    }

    private func processPendingRestoredPeripheral() {
        guard let descriptor = pendingRestoredPeripheral else { return }
        pendingRestoredPeripheral = nil

        guard !wantsWorkoutStream && !workoutProbeActive else {
            recordBackgroundTelemetry(durationSeconds: 0, eventsDrained: 0, outcome: "Skipped (Active Stream)")
            return
        }

        beginBackgroundSyncSession(reason: "willRestoreState(\(descriptor.state))")

        let livePeripheral = bridge?.storedPeripheral(for: descriptor.identifier)
        switch descriptor.state {
        case .connected(let hasServices):
            if let peripheral = livePeripheral {
                reattachRestoredConnectedPeripheral(peripheral, hasRestoredServices: hasServices)
            } else {
                // Unit-test path without a live CoreBluetooth peripheral instance
                resetConnectionHandshakeState()
                updateState(.discoveringServices)
                log(.info, "Restored connected peripheral \(descriptor.identifier.uuidString) awaiting characteristic readiness")
            }

        case .connecting:
            resetConnectionHandshakeState()
            self.activePeripheral = livePeripheral
            updateState(.connecting)
            log(.info, "Restored connecting peripheral \(descriptor.identifier.uuidString); waiting for didConnect")

        case .disconnected:
            if userInitiatedDisconnect {
                finishBackgroundSyncSession(outcome: "Skipped (User Disconnected)", eventsDrained: 0)
            } else {
                log(.info, "Restored disconnected peripheral \(descriptor.identifier.uuidString); arming pending background reconnect")
                _ = initiateConnect(to: descriptor.identifier)
                finishBackgroundSyncSession(outcome: "Pending Reconnect", eventsDrained: 0)
            }
        }
    }

    private func reattachRestoredConnectedPeripheral(_ peripheral: CBPeripheral, hasRestoredServices: Bool) {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        autoSyncTask?.cancel()
        autoSyncTask = nil
        resetConnectionHandshakeState()
        self.activePeripheral = peripheral

        // Inspect already-restored GATT services/characteristics before forcing rediscovery
        if hasRestoredServices, let services = peripheral.services, !services.isEmpty {
            var foundWrite = false
            var foundNotify = false
            for service in services {
                if let chars = service.characteristics, !chars.isEmpty {
                    for char in chars {
                        if char.uuid == GATTConstants.writeUUID {
                            self.writeCharacteristic = char
                            self.isWriteReady = true
                            foundWrite = true
                        } else if char.uuid == GATTConstants.notifyUUID {
                            self.notifyCharacteristic = char
                            self.isNotifyReady = true
                            self.isNotifyEnabled = char.isNotifying
                            foundNotify = true
                            if !char.isNotifying {
                                peripheral.setNotifyValue(true, for: char)
                            }
                        } else if char.uuid == GATTConstants.batteryLevelUUID {
                            self.batteryLevelCharacteristic = char
                            peripheral.readValue(for: char)
                        } else if char.uuid == GATTConstants.firmwareRevisionUUID {
                            self.firmwareRevisionCharacteristic = char
                        }
                    }
                }
            }
            if foundWrite && foundNotify {
                updateState(.discoveringServices)
                log(.info, "Re-attached restored connected peripheral \(peripheral.identifier.uuidString) with cached GATT characteristics (isNotifying=\(isNotifyEnabled))")
                beginAuthIfReady()
                return
            }
        }

        updateState(.discoveringServices)
        log(.info, "Re-attached restored connected peripheral \(peripheral.identifier.uuidString); rediscovering GATT services")
        peripheral.discoverServices([
            GATTConstants.serviceUUID,
            GATTConstants.batteryServiceUUID,
            GATTConstants.deviceInformationServiceUUID
        ])
    }

    private func beginBackgroundSyncSession(reason: String) {
        backgroundSyncDeadlineTask?.cancel()
        backgroundSyncDeadlineTask = nil
        isBackgroundSyncSessionActive = true
        backgroundSyncSessionStartedAt = Date()
        let deadlineNanos = backgroundSyncDeadlineNanos
        log(.info, "Started bounded background BLE sync session (reason=\(reason), deadline=\(String(format: "%.1fs", Double(deadlineNanos) / 1_000_000_000.0)))")
        backgroundSyncDeadlineTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: deadlineNanos)
            guard !Task.isCancelled else { return }
            await self?.handleBackgroundSyncDeadlineReached()
        }
    }

    private func handleBackgroundSyncDeadlineReached() {
        guard isBackgroundSyncSessionActive else { return }
        let drained = paginationState.totalEventsReceived
        log(.warning, "Bounded background BLE sync reached deadline (eventsDrained=\(drained)); checkpointing cursor and stopping")
        if paginationState.isActive {
            cancelPagination(reason: "background_deadline")
        }
        finishBackgroundSyncSession(outcome: "Deadline Reached", eventsDrained: drained)
    }

    private func finishBackgroundSyncSession(outcome: String, eventsDrained: Int) {
        guard isBackgroundSyncSessionActive else { return }
        isBackgroundSyncSessionActive = false
        backgroundSyncDeadlineTask?.cancel()
        backgroundSyncDeadlineTask = nil
        let duration = backgroundSyncSessionStartedAt.map { max(0.0, Date().timeIntervalSince($0)) } ?? 0.0
        backgroundSyncSessionStartedAt = nil
        let snapshot = recordBackgroundTelemetry(
            durationSeconds: duration,
            eventsDrained: eventsDrained,
            outcome: outcome
        )
        log(.info, "Finished background BLE sync session: outcome=\(outcome), events=\(eventsDrained), duration=\(String(format: "%.2fs", duration))")
        if let handler = backgroundSyncCompletionHandler {
            Task {
                await handler(snapshot)
            }
        }
    }

    @discardableResult
    private func recordBackgroundTelemetry(
        durationSeconds: Double,
        eventsDrained: Int,
        outcome: String
    ) -> BackgroundSyncTelemetry {
        let updated = BackgroundSyncTelemetry(
            lastWakeDate: Date(),
            wakeCount: backgroundSyncTelemetry.wakeCount + 1,
            lastDurationSeconds: durationSeconds,
            lastEventsDrained: eventsDrained,
            lastOutcome: outcome
        )
        backgroundSyncTelemetry = updated
        return updated
    }

    // MARK: - Live Workout HR Stream Helpers

    private func updateWorkoutStreamState(_ newState: WorkoutStreamState) {
        let previous = workoutStreamState
        workoutStreamState = newState
        workoutStreamStateContinuation?.yield(newState)
        if previous != newState {
            log(.info, "WorkoutStreamState: \(previous) -> \(newState)")
        }
    }

    private func finishPendingWorkoutActivation(success: Bool) {
        workoutActivationTimeoutTask?.cancel()
        workoutActivationTimeoutTask = nil
        let continuation = pendingWorkoutActivationContinuation
        pendingWorkoutActivationContinuation = nil
        continuation?.resume(returning: success)
    }

    private func activateExerciseHRMode() async -> Bool {
        guard canWriteToRing else { return false }
        let timeoutNanos = workoutActivationAckTimeoutNanos
        let acked = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            self.pendingWorkoutActivationContinuation = continuation
            self.workoutActivationTimeoutTask?.cancel()
            self.workoutActivationTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanos)
                guard !Task.isCancelled else { return }
                await self?.finishPendingWorkoutActivation(success: false)
            }
            self.sendRawData(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .requested))
        }
        if acked { return true }

        // Fallback verification: query GetFeatureStatus(.exerciseHR) in case 0x2F/0x23 ACK was dropped
        guard canWriteToRing, wantsWorkoutStream else { return false }
        let verifyNanos = max(100_000_000, timeoutNanos / 2)
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            self.pendingWorkoutActivationContinuation = continuation
            self.workoutActivationTimeoutTask?.cancel()
            self.workoutActivationTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: verifyNanos)
                guard !Task.isCancelled else { return }
                await self?.finishPendingWorkoutActivation(success: false)
            }
            self.sendRawData(OuraProtocolRequests.getFeatureStatus(.exerciseHR))
        }
    }

    private func startWorkoutPollLoop() {
        workoutPollTask?.cancel()
        let intervalNanos = workoutPollIntervalNanos
        workoutPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let shouldContinue = await self.performWorkoutMicroPollTick()
                if !shouldContinue { break }
                do {
                    try await Task.sleep(nanoseconds: intervalNanos)
                } catch {
                    break
                }
            }
        }
    }

    private func performWorkoutMicroPollTick() async -> Bool {
        guard wantsWorkoutStream, canWriteToRing, state == .connected(authenticated: true) else {
            return false
        }
        // Enforce 4-hour maximum safety cap so the ring's green LED can never remain stuck on indefinitely.
        if let started = workoutStreamStartedAt, Date().timeIntervalSince(started) >= workoutMaxDurationSeconds {
            await logger.log(.ble, level: .warning, "Live Workout HR safety duration cap reached (\(Int(workoutMaxDurationSeconds))s); auto-stopping Exercise HR LED")
            await stopWorkoutHRStream()
            return false
        }
        let pollRequest = OuraProtocolRequests.getEvents(startTimestamp: workoutPollCursorTs, maxEvents: 32)
        sendRawData(pollRequest)
        return true
    }

    private func scheduleWorkoutReconnect() {
        workoutReconnectTask?.cancel()
        let backoff = workoutReconnectBackoffSeconds.isEmpty ? [2.0, 4.0, 8.0, 15.0] : workoutReconnectBackoffSeconds
        workoutReconnectTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self else { break }
                let delaySec = backoff[min(attempt, backoff.count - 1)]
                attempt += 1
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(0.01, delaySec) * 1_000_000_000))
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }
                let stillNeedsReconnect = await self.attemptWorkoutReconnectStep(attempt: attempt)
                if !stillNeedsReconnect { break }
            }
        }
    }

    private func attemptWorkoutReconnectStep(attempt: Int) -> Bool {
        guard wantsWorkoutStream, !userInitiatedDisconnect else { return false }
        if state == .connected(authenticated: true) { return false }
        if state == .disconnected || state == .poweredOff {
            log(.info, "Mid-workout auto-reconnect attempt #\(attempt)")
            _ = reconnectLastRing()
        }
        return true
    }

    private func resumeWorkoutAfterReconnect() async {
        guard wantsWorkoutStream, canWriteToRing, state == .connected(authenticated: true) else { return }
        await logger.log(.ble, level: .info, "Re-authenticated mid-workout; re-arming Exercise HR (2f 03 22 03 02)")
        let activated = await activateExerciseHRMode()
        guard wantsWorkoutStream, canWriteToRing, state == .connected(authenticated: true) else { return }
        if activated {
            updateWorkoutStreamState(.streaming)
            startWorkoutPollLoop()
        } else {
            await logger.log(.ble, level: .warning, "Re-arming Exercise HR failed after reconnect; retrying on next cycle")
            updateWorkoutStreamState(.reconnecting)
        }
    }

    /// Handles live workout packets during active streaming. Returns `true` if consumed (cursor-isolated).
    private func handleWorkoutStreamPacket(_ packet: Packet) -> Bool {
        // 1. SetFeatureModeExt ACK (0x2F / 0x23) for Exercise HR
        if packet.tag == 0x2F, let extTag = packet.extendedTag, extTag == 0x23 {
            let b = Array(packet.payload)
            if b.count >= 3, b[1] == OuraFeatureId.exerciseHR.rawValue {
                let status = b[2]
                if pendingWorkoutActivationContinuation != nil {
                    if status == 0x00 {
                        finishPendingWorkoutActivation(success: true)
                    } else {
                        // Query GetFeatureStatus to verify if already active before failing
                        sendRawData(OuraProtocolRequests.getFeatureStatus(.exerciseHR))
                    }
                }
                return true
            }
        }

        // 2. GetFeatureStatus response (0x2F / 0x21) for Exercise HR
        if packet.tag == 0x2F, let extTag = packet.extendedTag, extTag == 0x21 {
            let b = Array(packet.payload)
            if b.count >= 5, b[1] == OuraFeatureId.exerciseHR.rawValue {
                let activeState = b[4]
                if pendingWorkoutActivationContinuation != nil {
                    finishPendingWorkoutActivation(success: activeState != 0x00)
                }
                return true
            }
        }

        // 3. Micro-poll 0x11 summary: flush buffered 0x73 ACM+PPG batch without mutating pagination or persisted cursor
        if packet.tag == 0x11 {
            flushPendingWorkoutEhrEvents()
            return true
        }

        // 4. History events (>= 0x41) returned by workout micro-polls: advance workout-local cursor ONLY
        if packet.isHistoryEvent {
            let event = RingEvent.from(packet: packet)
            if event.timestampDeciseconds > 0 {
                workoutPollCursorTs = max(workoutPollCursorTs, event.timestampDeciseconds &+ 1)
            }

            switch event.payload {
            case .ehrTrace(let trace):
                pendingWorkoutEhrEvents.append((timestampDeciseconds: event.timestampDeciseconds, trace: trace))
                if pendingWorkoutEhrEvents.count >= 8 {
                    flushPendingWorkoutEhrEvents()
                }
            case .interBeatIntervals(let ibis, let qualities) where packet.tag == 0x80:
                if let sample = makeLiveSampleFromGreenIBI(ibis: ibis, qualities: qualities) {
                    liveHeartRateContinuation?.yield(sample)
                }
            default:
                break
            }
            return true
        }

        return false
    }

    /// Merges paired Gen 3 `0x73` packets (the 18B 4-peak head packet + 9B 1-peak tail packet emitted ~100ms apart)
    /// into a single 5-peak `EhrTraceEvent` per 6-second FFT window, preventing solitary #5 noise/harmonic tail peaks
    /// from ever being treated as standalone heart rate readings.
    private static func mergePairedEhrTraceWindows(
        _ sortedItems: [(timestampDeciseconds: UInt32, trace: EhrTraceEvent)]
    ) -> [(timestampDeciseconds: UInt32, trace: EhrTraceEvent)] {
        guard !sortedItems.isEmpty else { return [] }
        var merged: [(timestampDeciseconds: UInt32, trace: EhrTraceEvent)] = []
        merged.reserveCapacity(sortedItems.count)

        var i = 0
        while i < sortedItems.count {
            let first = sortedItems[i]
            if i + 1 < sortedItems.count {
                let next = sortedItems[i + 1]
                let dtDs: UInt32 = next.timestampDeciseconds >= first.timestampDeciseconds
                    ? (next.timestampDeciseconds - first.timestampDeciseconds)
                    : 0
                let isSeqPair = (first.trace.sequence &+ 1 == next.trace.sequence)
                // Gen 3 emits 4-peak head + 1-peak tail within ~0.1–1.5s for each 6-second FFT window
                if dtDs <= 15 && (isSeqPair || (first.trace.peaks.count >= 2 && next.trace.peaks.count == 1)) {
                    let combined = EhrTraceEvent(
                        sequence: first.trace.sequence,
                        channel: first.trace.channel,
                        peaks: first.trace.peaks + next.trace.peaks
                    )
                    merged.append((timestampDeciseconds: first.timestampDeciseconds, trace: combined))
                    i += 2
                    continue
                }
            }

            // Drop solitary 1-peak tail fragments (the weakest #5 noise/harmonic bin) if split across a poll boundary
            if first.trace.peaks.count == 1 && (first.trace.sequence % 2 == 1) {
                i += 1
                continue
            }

            merged.append(first)
            i += 1
        }
        return merged
    }

    private func flushPendingWorkoutEhrEvents() {
        guard !pendingWorkoutEhrEvents.isEmpty else { return }
        let batch = pendingWorkoutEhrEvents
        pendingWorkoutEhrEvents.removeAll(keepingCapacity: true)

        let arrivalDate = Date()
        let latestBatchTs = batch.map(\.timestampDeciseconds).max() ?? 0

        // Merge paired 4+1 peak 0x73 windows and feed companion ACM windows first for motion-artifact cancellation.
        let acmWindows = Self.mergePairedEhrTraceWindows(
            batch.filter { $0.trace.channel == .accelerometer }.sorted { $0.timestampDeciseconds < $1.timestampDeciseconds }
        )
        let ppgWindows = Self.mergePairedEhrTraceWindows(
            batch.filter { $0.trace.channel == .ppg }.sorted { $0.timestampDeciseconds < $1.timestampDeciseconds }
        )

        for item in acmWindows {
            _ = ehrTracker.ingest(item.trace, timestampSeconds: Double(item.timestampDeciseconds) / 10.0)
        }
        for (idx, item) in ppgWindows.enumerated() {
            if let tracked = ehrTracker.ingest(item.trace, timestampSeconds: Double(item.timestampDeciseconds) / 10.0) {
                // Preserve exact ring-clock spacing across windows in a batch so SQLite timestampMs PKs never collide
                let offsetSec: Double
                if latestBatchTs >= item.timestampDeciseconds {
                    offsetSec = min(60.0, Double(latestBatchTs - item.timestampDeciseconds) / 10.0)
                } else {
                    offsetSec = 0.0
                }
                let sampleDate = arrivalDate.addingTimeInterval(-offsetSec + Double(idx) * 0.001)
                let sample = LiveHeartRateSample(
                    timestamp: sampleDate,
                    bpm: tracked.bpm,
                    ibiMs: nil,
                    signalQuality: tracked.confidence,
                    source: .exerciseHRTrace0x73
                )
                let peakSummary = item.trace.peaks.prefix(3).map { "\($0.bpmStart)->\($0.bpmEnd)(a\($0.amplitude))" }.joined(separator: ",")
                logger.logAsync(.ble, level: .info, "[0x73 LiveHR] bpm=\(tracked.bpm) conf=\(String(format: "%.2f", tracked.confidence)) peaks=[\(peakSummary)]")
                liveHeartRateContinuation?.yield(sample)
            }
        }
    }

    private func makeLiveSampleFromGreenIBI(ibis: [UInt16], qualities: [UInt8]) -> LiveHeartRateSample? {
        guard !ibis.isEmpty else { return nil }
        let pairs = zip(ibis, qualities).filter { (300...1600).contains($0.0) && $0.1 >= 1 }
        guard !pairs.isEmpty else { return nil }
        let sortedIbis = pairs.map(\.0).sorted()
        let mid = sortedIbis.count / 2
        let medianIbi: Double = (sortedIbis.count % 2 == 1)
            ? Double(sortedIbis[mid])
            : Double(sortedIbis[mid - 1] + sortedIbis[mid]) / 2.0
        let bpm = Int(round(60_000.0 / medianIbi))
        guard (35...220).contains(bpm) else { return nil }
        let avgQuality = min(1.0, pairs.map { Double($0.1) / 3.0 }.reduce(0.0, +) / Double(pairs.count))
        return LiveHeartRateSample(
            timestamp: Date(),
            bpm: bpm,
            ibiMs: UInt16(clamping: Int(round(medianIbi))),
            signalQuality: round(avgQuality * 100.0) / 100.0,
            source: .greenIBI0x80
        )
    }

    private func handleProvisioningTimeout() {
        guard pendingProvisioningContinuation != nil else { return }
        log(.error, "Key provisioning (0x24) timed out waiting for 0x25 ACK; active auth key unchanged")
        finishPendingProvisioning(result: .failure(BLEEngineError.provisioningTimedOut))
    }

    private func finishPendingProvisioning(result: Result<Void, any Error>) {
        provisioningTimeoutTask?.cancel()
        provisioningTimeoutTask = nil
        let continuation = pendingProvisioningContinuation
        pendingProvisioningContinuation = nil
        pendingProvisioningKey = nil
        guard let continuation else { return }
        switch result {
        case .success:
            continuation.resume()
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    private func handleFeatureStatusTimeout(for feature: OuraFeatureId) {
        guard pendingFeatureStatusContinuation != nil, pendingFeatureStatusFeature == feature else { return }
        log(.warning, String(format: "Feature status query (0x2F/0x20) timed out for %@ (0x%02X)", feature.displayName, feature.rawValue))
        finishPendingFeatureStatus(result: .failure(BLEEngineError.featureQueryTimedOut(feature)))
    }

    private func finishPendingFeatureStatus(result: Result<RingFeatureStatus, any Error>) {
        featureStatusTimeoutTask?.cancel()
        featureStatusTimeoutTask = nil
        let continuation = pendingFeatureStatusContinuation
        pendingFeatureStatusContinuation = nil
        pendingFeatureStatusFeature = nil
        guard let continuation else { return }
        switch result {
        case .success(let value):
            continuation.resume(returning: value)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    private func handleFeatureSetTimeout(for feature: OuraFeatureId) {
        guard pendingFeatureSetContinuation != nil, pendingFeatureSetFeature == feature else { return }
        log(.warning, String(format: "SetFeatureModeExt (0x2F/0x22) timed out for %@ (0x%02X)", feature.displayName, feature.rawValue))
        finishPendingFeatureSet(result: .failure(BLEEngineError.featureQueryTimedOut(feature)))
    }

    private func finishPendingFeatureSet(result: Result<UInt8, any Error>) {
        featureSetTimeoutTask?.cancel()
        featureSetTimeoutTask = nil
        let continuation = pendingFeatureSetContinuation
        pendingFeatureSetContinuation = nil
        pendingFeatureSetFeature = nil
        guard let continuation else { return }
        switch result {
        case .success(let value):
            continuation.resume(returning: value)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    private func finishPendingFeatureOperations(error: any Error) {
        finishPendingFeatureStatus(result: .failure(error))
        finishPendingFeatureSet(result: .failure(error))
    }

    private func emitSyncStatus(
        isSyncing: Bool,
        pagesCompleted: Int,
        eventsReceived: Int,
        bytesRemaining: UInt32?,
        progressFraction: Double? = nil
    ) {
        let updated = HistorySyncStatus(
            isSyncing: isSyncing,
            pagesCompleted: pagesCompleted,
            eventsReceived: eventsReceived,
            bytesRemaining: bytesRemaining,
            lastSyncedRingTimestamp: lastSyncedRingTimestamp,
            progressFraction: progressFraction
        )
        latestSyncStatus = updated
        syncStatusContinuation?.yield(updated)
    }

    private func beginAuthIfReady() {
        guard !didStartAuthForConnection,
              isWriteReady,
              isNotifyReady,
              isNotifyEnabled else {
            return
        }
        didStartAuthForConnection = true
        updateState(.authenticating)
        log(.info, "Characteristics ready and notifications enabled; requesting auth nonce (0x2F/0x2B)")
        sendRawData(OuraProtocolRequests.authNonce())
    }

    private func resetConnectionHandshakeState() {
        isWriteReady = false
        isNotifyReady = false
        isNotifyEnabled = false
        didStartAuthForConnection = false
        pendingChallengeNonce = nil
    }

    private func clearPeripheralState() {
        activePeripheral = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        batteryLevelCharacteristic = nil
        firmwareRevisionCharacteristic = nil
        resetConnectionHandshakeState()
    }

    private func scheduleScanTimeout(timeoutSeconds: TimeInterval) {
        guard timeoutSeconds > 0 else { return }
        let nanos = UInt64(timeoutSeconds * 1_000_000_000)
        scanTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            await self?.handleScanTimeout()
        }
    }

    private func handleScanTimeout() {
        guard state == .scanning else { return }
        log(.info, "Scan timeout elapsed; stopping scan")
        stopScanning()
    }

    private func schedulePaginationIdleTimeout() {
        paginationIdleTask?.cancel()
        let nanos = paginationIdleTimeoutNanos
        paginationIdleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            await self?.handleHistoryPageBoundary(reason: "idle_timeout")
        }
    }

    private func handleHistoryPageBoundary(
        reason: String,
        reportedEvents: UInt8? = nil,
        bytesLeft: UInt32? = nil
    ) async {
        guard paginationState.isActive else { return }
        paginationIdleTask?.cancel()
        paginationIdleTask = nil

        paginationState.pagesCompleted += 1
        if paginationState.initialBytesRemaining == nil, let remaining = bytesLeft, remaining > 0 {
            paginationState.initialBytesRemaining = remaining
        }
        paginationState.lastBytesRemaining = bytesLeft
        let progress = computeProgressFraction(bytesLeft: bytesLeft)

        // Checkpoint & persist incremental cursor after every completed page so mid-sync disconnects resume cleanly
        if paginationState.eventsInCurrentPage > 0 && paginationState.lastEventTimestamp > 0 {
            let checkpointCursor = max(lastSyncedRingTimestamp, paginationState.lastEventTimestamp)
            if checkpointCursor > lastSyncedRingTimestamp {
                updateLastSyncedTimestamp(checkpointCursor, emitStatus: false)
            }
        }

        let hasRemainingPageBudget = paginationState.pagesRequested < paginationState.maxPages
        let cursorAdvanced = paginationState.lastEventTimestamp > paginationState.lastPageStartTimestamp

        let shouldContinue: Bool
        if let remaining = bytesLeft {
            if remaining == 0 {
                shouldContinue = false
            } else {
                let pageProducedEvents = paginationState.eventsInCurrentPage > 0 || (reportedEvents ?? 0) > 0
                shouldContinue = hasRemainingPageBudget && pageProducedEvents
            }
        } else {
            let receivedFullPage = paginationState.eventsInCurrentPage >= paginationState.maxEventsPerPage
            shouldContinue = receivedFullPage && hasRemainingPageBudget && cursorAdvanced
        }

        if shouldContinue {
            let nextPage = paginationState.pagesRequested + 1
            let nextStart: UInt32 = cursorAdvanced
                ? paginationState.lastEventTimestamp
                : paginationState.lastPageStartTimestamp &+ 1

            paginationState.pagesRequested = nextPage
            paginationState.eventsInCurrentPage = 0
            paginationState.lastPageStartTimestamp = nextStart

            emitSyncStatus(
                isSyncing: true,
                pagesCompleted: paginationState.pagesCompleted,
                eventsReceived: paginationState.totalEventsReceived,
                bytesRemaining: bytesLeft,
                progressFraction: progress
            )

            let request = OuraProtocolRequests.getEvents(
                startTimestamp: nextStart,
                maxEvents: UInt8(clamping: paginationState.maxEventsPerPage)
            )
            await logger.log(
                .ble,
                level: .info,
                "History sync page \(nextPage)/\(paginationState.maxPages) requested (startTs=\(nextStart), bytesLeft=\(bytesLeft.map(String.init) ?? "n/a"), reason=\(reason))"
            )
            sendRawData(request)
            schedulePaginationIdleTimeout()
        } else {
            let pages = paginationState.pagesCompleted
            let total = paginationState.totalEventsReceived
            paginationState.isActive = false
            if total > 0 && paginationState.lastEventTimestamp > 0 {
                let advancedCursor = max(lastSyncedRingTimestamp, paginationState.lastEventTimestamp)
                if advancedCursor > lastSyncedRingTimestamp {
                    updateLastSyncedTimestamp(advancedCursor, emitStatus: false)
                }
            }
            emitSyncStatus(
                isSyncing: false,
                pagesCompleted: pages,
                eventsReceived: total,
                bytesRemaining: bytesLeft,
                progressFraction: progress
            )
            await logger.log(
                .ble,
                level: .info,
                "History sync completed (pages=\(pages), totalEvents=\(total), lastSyncedTs=\(lastSyncedRingTimestamp), reason=\(reason))"
            )
            if isBackgroundSyncSessionActive {
                finishBackgroundSyncSession(outcome: "Completed", eventsDrained: total)
            }
        }
    }

    private func cancelPagination(reason: String) {
        paginationIdleTask?.cancel()
        paginationIdleTask = nil
        let pages = paginationState.pagesCompleted
        let total = paginationState.totalEventsReceived
        if paginationState.isActive {
            paginationState.isActive = false
            if total > 0 && paginationState.lastEventTimestamp > 0 {
                let checkpointCursor = max(lastSyncedRingTimestamp, paginationState.lastEventTimestamp)
                if checkpointCursor > lastSyncedRingTimestamp {
                    updateLastSyncedTimestamp(checkpointCursor, emitStatus: false)
                }
            }
            log(.info, "History sync cancelled (pages=\(pages), totalEvents=\(total), lastSyncedTs=\(lastSyncedRingTimestamp), reason=\(reason))")
        }
        emitSyncStatus(
            isSyncing: false,
            pagesCompleted: pages,
            eventsReceived: total,
            bytesRemaining: nil,
            progressFraction: nil
        )
    }

    private func stopPaginationWithoutAdvancingCursor(reason: String) {
        paginationIdleTask?.cancel()
        paginationIdleTask = nil
        let pages = paginationState.pagesCompleted
        let total = paginationState.totalEventsReceived
        if paginationState.isActive {
            paginationState.isActive = false
            log(.info, "Stopped active pagination without mutating sync cursor (cursor=\(lastSyncedRingTimestamp), reason=\(reason))")
        }
        emitSyncStatus(
            isSyncing: false,
            pagesCompleted: pages,
            eventsReceived: total,
            bytesRemaining: nil,
            progressFraction: nil
        )
    }

    // MARK: - Workout HR (0x22) Probe Helpers

    private func isProbeLinkAlive() -> Bool {
        canWriteToRing && state == .connected(authenticated: true)
    }

    private func setProbePhase(_ phase: WorkoutProbePhase) {
        workoutProbeSession?.phase = phase
        appendProbeNote("--- Phase: \(phase.rawValue) ---")
    }

    private func appendProbeNote(_ text: String) {
        guard var session = workoutProbeSession else { return }
        session.transcriptLines.append("[\(session.offsetString())] [\(session.phase.rawValue)] NOTE \(text)")
        workoutProbeSession = session
    }

    private func sendProbeTX(_ data: Data, label: String, ignoreCancellation: Bool = false) async {
        guard canWriteToRing else { return }
        let minSpacing = max(0.0, 0.30 * probeStepDelayScale)
        if let lastTx = workoutProbeSession?.lastTxDate {
            let elapsed = Date().timeIntervalSince(lastTx)
            if elapsed < minSpacing {
                let remaining = minSpacing - elapsed
                if ignoreCancellation {
                    await sleepUncancelled(seconds: remaining)
                } else {
                    _ = await sleepProbeWindow(seconds: remaining)
                    guard !Task.isCancelled, canWriteToRing else { return }
                }
            }
        }
        let now = Date()
        let hex = OuraAuthCrypto.dataToHexString(data)
        if var session = workoutProbeSession {
            session.lastTxDate = now
            session.txCount += 1
            session.transcriptLines.append("[\(session.offsetString(at: now))] [\(session.phase.rawValue)] TX \(label) (\(data.count)B): \(hex)")
            workoutProbeSession = session
        }
        sendRawData(data)
        await logger.log(.ble, level: .debug, "Probe TX \(label): \(hex)")
    }

    /// Sleeps for `seconds` (scaled by `probeStepDelayScale`) in 250ms slices, exiting early on disconnect or cancellation.
    /// Returns `true` if cancelled.
    private func sleepProbeWindow(seconds: Double) async -> Bool {
        let scaled = max(0.0, seconds * probeStepDelayScale)
        guard scaled > 0 else { return Task.isCancelled }
        let deadline = Date().addingTimeInterval(scaled)
        let sliceSeconds = max(0.005, min(0.25, 0.25 * probeStepDelayScale))
        while Date() < deadline {
            if Task.isCancelled { return true }
            if !isProbeLinkAlive() { return false }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            let step = min(sliceSeconds, remaining)
            do {
                try await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
            } catch {
                return true
            }
        }
        return Task.isCancelled
    }

    private func sleepUncancelled(seconds: Double) async {
        let scaled = max(0.0, seconds * probeStepDelayScale)
        guard scaled > 0 else { return }
        let nanos = UInt64(scaled * 1_000_000_000)
        await Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: nanos)
        }.value
    }

    private func didFeatureActivate(_ feature: OuraFeatureId, requestedMode: OuraFeatureMode) -> Bool {
        guard let session = workoutProbeSession else { return false }
        if session.candidateReceivedUnsolicited {
            return true
        }
        switch feature {
        case .exerciseHR:
            guard let latest = session.latestExerciseStatus else { return false }
            if let base = session.baselineExerciseStatus {
                return latest != base
            }
            return latest.mode == requestedMode.rawValue
        case .daytimeHR:
            guard let latest = session.latestDaytimeStatus else { return false }
            if let base = session.baselineDaytimeStatus {
                return latest != base
            }
            return latest.mode == requestedMode.rawValue
        case .spo2, .realSteps, .cvaPPGSampler:
            return false
        }
    }

    private func extractPrintableASCII(from data: Data, minLength: Int = 4) -> String? {
        var chunks: [String] = []
        var current: [UInt8] = []
        for byte in data {
            if byte >= 0x20 && byte <= 0x7E {
                current.append(byte)
            } else {
                if current.count >= minLength, let str = String(bytes: current, encoding: .ascii) {
                    chunks.append(str)
                }
                current.removeAll(keepingCapacity: true)
            }
        }
        if current.count >= minLength, let str = String(bytes: current, encoding: .ascii) {
            chunks.append(str)
        }
        return chunks.isEmpty ? nil : chunks.joined(separator: " | ")
    }

    private func formatProbePacketHint(for packet: Packet, event: RingEvent) -> String {
        var detail = " (event=\(event.name) ts=\(event.timestampDeciseconds))"
        if packet.tag == 0x80, case .interBeatIntervals(let ibis, let qualities) = event.payload, !ibis.isEmpty {
            let qualityFiltered: [UInt16] = zip(ibis, qualities).compactMap { ibi, q in
                (300...1600).contains(ibi) && q >= 1 ? ibi : nil
            }
            let validIBIs = !qualityFiltered.isEmpty ? qualityFiltered : ibis.filter { (300...1600).contains($0) }
            if !validIBIs.isEmpty {
                let sorted = validIBIs.sorted()
                let mid = sorted.count / 2
                let medianIbi: Double = (sorted.count % 2 == 1)
                    ? Double(sorted[mid])
                    : Double(sorted[mid - 1] + sorted[mid]) / 2.0
                let medianBpm = Int(round(60_000.0 / medianIbi))
                detail += " ibis=\(ibis.count) valid=\(validIBIs.count) medianBpm=\(medianBpm) q=\(qualities)"
            } else {
                detail += " ibis=\(ibis) q=\(qualities)"
            }
        } else if case .interBeatIntervals(let ibis, let qualities) = event.payload, !ibis.isEmpty {
            detail += " ibis=\(ibis) q=\(qualities)"
        }
        if packet.tag == 0x73 {
            let bodyBytes = Array(event.rawBody)
            let seq = bodyBytes.first.map(Int.init) ?? 0
            let records = max(0, (bodyBytes.count - 1) / 2)
            detail = " (event=ehr_trace_event ts=\(event.timestampDeciseconds) seq=\(seq), records=\(records))"
        }
        if (packet.tag == 0x43 || packet.tag == 0x45 || packet.tag == 0x61),
           let ascii = extractPrintableASCII(from: event.rawBody, minLength: 4) {
            detail += " ascii=\"\(ascii)\""
        }
        return detail
    }

    private func recordWorkoutProbeRX(_ packet: Packet) {
        guard var session = workoutProbeSession else { return }
        let now = Date()
        session.rxCount += 1
        switch session.phase {
        case .unsolicitedListen:
            session.unsolicitedPacketCount += 1
        case .flashMicroPoll, .postTeardownPoll:
            session.polledPacketCount += 1
        case .baseline, .activate, .teardown:
            break
        }

        let tagHex = String(format: "0x%02X", packet.tag)
        let payloadHex = packet.payload.isEmpty ? "empty" : OuraAuthCrypto.dataToHexString(packet.payload)
        var detail = ""

        // Parse 0x2F extended feature status/ACK frames
        if packet.tag == 0x2F, let extTag = packet.extendedTag {
            let b = Array(packet.payload)
            detail = String(format: " (ext=0x%02X)", extTag)
            if extTag == 0x21, b.count >= 3 {
                let fid = b[1]
                let modeByte = b[2]
                let stateByte: UInt8 = b.count >= 5 ? b[4] : 0
                let subByte: UInt8 = b.count >= 6 ? b[5] : 0
                let statusStr = b.count >= 4 ? String(format: " status=0x%02X", b[3]) : ""
                let stateStr = b.count >= 5 ? String(format: " state=0x%02X", stateByte) : ""
                let subStr = b.count >= 6 ? String(format: " sub=0x%02X", subByte) : ""
                detail = String(format: " (FeatureStatus fid=0x%02X mode=0x%02X%@%@%@)", fid, modeByte, statusStr, stateStr, subStr)

                let snapshot = FeatureStatusSnapshot(mode: modeByte, state: stateByte, subscription: subByte)
                if fid == OuraFeatureId.exerciseHR.rawValue {
                    session.latestExerciseStatus = snapshot
                    if session.phase == .baseline, !session.didRecordBaselineExerciseMode {
                        session.didRecordBaselineExerciseMode = true
                        session.baselineExerciseStatus = snapshot
                        session.origExerciseMode = (modeByte == OuraFeatureMode.automatic.rawValue) ? .automatic : .off
                    }
                } else if fid == OuraFeatureId.daytimeHR.rawValue {
                    session.latestDaytimeStatus = snapshot
                    if session.phase == .baseline, !session.didRecordBaselineDaytimeMode {
                        session.didRecordBaselineDaytimeMode = true
                        session.baselineDaytimeStatus = snapshot
                        session.origDaytimeMode = (modeByte == OuraFeatureMode.off.rawValue) ? .off : .automatic
                    }
                }
            } else if extTag == 0x23, b.count >= 3 {
                detail = String(format: " (SetFeatureModeExt ACK fid=0x%02X status=0x%02X)", b[1], b[2])
            }
        } else if packet.tag == 0x23 {
            detail = " (SetFeatureMode TopLevel ACK)"
        } else if packet.tag == 0x07 {
            let statusByte = packet.payload.first
            if let st = statusByte {
                detail = String(format: " (SetRealtimeMeasurements ACK status=0x%02X)", st)
                if session.phase == .activate {
                    session.realtimeAckStatus = st
                }
            } else {
                detail = " (SetRealtimeMeasurements ACK empty)"
            }
        } else if packet.tag == 0x11 {
            let events = packet.payload.first.map(String.init) ?? "n/a"
            let bytesLeft: String
            if packet.payload.count >= 6 {
                let val = packet.payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 2, as: UInt32.self).littleEndian }
                bytesLeft = String(val)
            } else {
                bytesLeft = "n/a"
            }
            detail = " (0x11 summary events=\(events) bytesLeft=\(bytesLeft))"
        } else if packet.isHistoryEvent {
            let evt = RingEvent.from(packet: packet)
            detail = formatProbePacketHint(for: packet, event: evt)
            if (session.phase == .flashMicroPoll || session.phase == .postTeardownPoll),
               evt.timestampDeciseconds > 0 {
                session.probePollCursorTs = max(session.probePollCursorTs, evt.timestampDeciseconds &+ 1)
            }
            // Ignore 0x61 diagnostic/error logs (e.g. EHR_NOK_MC) when deciding whether an activation candidate streamed live data
            if session.phase == .activate && packet.tag != 0x61 {
                session.candidateReceivedUnsolicited = true
            }
        } else if session.phase == .activate && packet.tag != 0x0D && packet.tag != 0x09 && packet.tag != 0x13 {
            // Unsolicited non-ACK control/realtime frame during activation
            session.candidateReceivedUnsolicited = true
        }

        session.transcriptLines.append("[\(session.offsetString(at: now))] [\(session.phase.rawValue)] RX \(tagHex) (\(packet.payload.count)B): \(payloadHex)\(detail)")
        workoutProbeSession = session
    }

    private func formatWorkoutProbeReport(session: WorkoutProbeSession, completedAt: Date) -> String {
        let iso = ISO8601DateFormatter()
        let durationSec = max(0.0, completedAt.timeIntervalSince(session.startedAt))
        let fw = latestTelemetry.firmwareVersion ?? "unknown"
        let battery = latestTelemetry.batteryPercent.map { "\($0)%" } ?? "unknown"
        let exRestoreHex = String(format: "0x%02X", session.origExerciseMode.rawValue)
        let dtRestoreHex = String(format: "0x%02X", session.origDaytimeMode.rawValue)

        var lines: [String] = []
        lines.append("=== OpenRing Workout HR (0x22) Diagnostic Probe v2 ===")
        lines.append("Started:  \(iso.string(from: session.startedAt))")
        lines.append("Finished: \(iso.string(from: completedAt)) (duration=\(String(format: "%.2fs", durationSec)))")
        lines.append("Firmware: \(fw) | Battery: \(battery)")
        lines.append("Activated Candidate: \(session.activatedCandidate ?? "none (tested all 5 candidates)")")
        lines.append("Sync Cursor Preserved: \(session.savedCursor) -> \(lastSyncedRingTimestamp) (unchanged=\(session.savedCursor == lastSyncedRingTimestamp))")
        lines.append("Restore Modes: exerciseHR=\(session.origExerciseMode) (\(exRestoreHex)), daytimeHR=\(session.origDaytimeMode) (\(dtRestoreHex))")
        lines.append("Candidates Tested: exercise=\(session.didTestExercise), daytime=\(session.didTestDaytime), realtime0x06=\(session.didTestRealtime)")
        lines.append("Disconnected Mid-Probe: \(session.disconnectedMidProbe ? "Yes" : "No")")
        lines.append("Summary Counts: TX=\(session.txCount) | RX=\(session.rxCount) | UnsolicitedListenRX=\(session.unsolicitedPacketCount) | FlashPollRX=\(session.polledPacketCount)")
        lines.append("")
        lines.append("Hardware LED Check Reminder:")
        lines.append("  Please note whether the ring's green LED turned ON during [LISTEN] and turned OFF after [TEARDOWN].")
        lines.append("")
        lines.append("--- TX / RX Packet Transcript ---")
        if session.transcriptLines.isEmpty {
            lines.append("(no packets recorded)")
        } else {
            lines.append(contentsOf: session.transcriptLines)
        }
        return lines.joined(separator: "\n")
    }

    private func parseFirmwareResponse(from payload: Data) -> (firmwareVersion: String, logSummary: String)? {
        guard !payload.isEmpty else { return nil }

        // If payload is a printable ASCII version string containing '.', preserve it directly.
        let isPrintableASCII = payload.allSatisfy { $0 >= 0x20 && $0 <= 0x7E }
        if isPrintableASCII, payload.contains(UInt8(ascii: ".")),
           let ascii = String(data: payload, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ascii.isEmpty {
            return (ascii, ascii)
        }

        let bytes = Array(payload)

        // Real Oura Gen 3 0x09 layout: [api(3), fw(3), bootloader(3), btStack(3), mac(6)]
        if bytes.count >= 6 {
            let apiVersion = "\(bytes[0]).\(bytes[1]).\(bytes[2])"
            let fwVersion = "\(bytes[3]).\(bytes[4]).\(bytes[5])"
            var parts = ["fw=\(fwVersion)", "api=\(apiVersion)"]
            if bytes.count >= 9 {
                parts.append("boot=\(bytes[6]).\(bytes[7]).\(bytes[8])")
            }
            if bytes.count >= 12 {
                parts.append("bt=\(bytes[9]).\(bytes[10]).\(bytes[11])")
            }
            return (fwVersion, parts.joined(separator: " "))
        }

        // Fallback for short 1-3 byte numeric version components (e.g. [3, 0, 1] -> "3.0.1").
        let version = bytes.prefix(3).map(String.init).joined(separator: ".")
        return (version, version)
    }

    private func describeProperties(_ properties: CBCharacteristicProperties) -> String {
        var names: [String] = []
        if properties.contains(.read) { names.append("read") }
        if properties.contains(.writeWithoutResponse) { names.append("writeWithoutResponse") }
        if properties.contains(.write) { names.append("write") }
        if properties.contains(.notify) { names.append("notify") }
        if properties.contains(.indicate) { names.append("indicate") }
        let list = names.isEmpty ? "none" : names.joined(separator: "|")
        return "[\(list)] (raw=0x\(String(format: "%02X", properties.rawValue)))"
    }

    private func log(_ level: DiagnosticLogger.Level, _ message: String) {
        logger.logAsync(.ble, level: level, message)
    }
}

// MARK: - Private CoreBluetooth Bridge Class

/// Non-isolated delegate bridge forwarding CoreBluetooth delegate events to the `BLEEngine` actor.
/// All mutable dictionary accesses are synchronized via `peripheralsLock`.
private final class BLECentralBridge: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private weak var engine: BLEEngine?
    private let centralQueue = DispatchQueue(label: "org.openring.ble.central", qos: .userInitiated)
    private var centralManager: CBCentralManager!

    private let peripheralsLock = NSLock()
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]

    var isPoweredOn: Bool {
        centralManager.state == .poweredOn
    }

    init(engine: BLEEngine, restoreIdentifier: String?) {
        self.engine = engine
        super.init()

        var options: [String: Any] = [
            CBCentralManagerOptionShowPowerAlertKey: true
        ]
        if let restoreId = restoreIdentifier {
            options[CBCentralManagerOptionRestoreIdentifierKey] = restoreId
        }

        self.centralManager = CBCentralManager(
            delegate: self,
            queue: centralQueue,
            options: options
        )
    }

    private func storePeripheral(_ peripheral: CBPeripheral) {
        peripheralsLock.lock()
        discoveredPeripherals[peripheral.identifier] = peripheral
        peripheralsLock.unlock()
    }

    private func peripheral(for identifier: UUID) -> CBPeripheral? {
        peripheralsLock.lock()
        defer { peripheralsLock.unlock() }
        return discoveredPeripherals[identifier]
    }

    private func allDiscoveredPeripherals() -> [CBPeripheral] {
        peripheralsLock.lock()
        defer { peripheralsLock.unlock() }
        return Array(discoveredPeripherals.values)
    }

    func storedPeripheral(for identifier: UUID) -> CBPeripheral? {
        peripheral(for: identifier)
    }

    func startScanning() {
        centralManager.scanForPeripherals(
            withServices: [GATTConstants.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    func stopScanning() {
        centralManager.stopScan()
    }

    @discardableResult
    func connect(to identifier: UUID) -> Bool {
        let target: CBPeripheral
        if let cached = peripheral(for: identifier) {
            target = cached
        } else if let retrieved = centralManager.retrievePeripherals(withIdentifiers: [identifier]).first {
            storePeripheral(retrieved)
            retrieved.delegate = self
            target = retrieved
        } else {
            return false
        }
        stopScanning()
        centralManager.connect(target, options: [
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true
        ])
        return true
    }

    func disconnect() {
        for peripheral in allDiscoveredPeripherals() {
            if peripheral.state == .connected || peripheral.state == .connecting {
                centralManager.cancelPeripheralConnection(peripheral)
            }
        }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let cbState = central.state
        let auth = CBCentralManager.authorization
        Task { [weak engine] in
            await engine?.handleCentralStateChange(cbState: cbState, authStatus: auth)
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] else {
            Task { [weak engine] in
                await engine?.handleWillRestoreState(descriptors: [])
            }
            return
        }
        var descriptors: [RestoredPeripheralDescriptor] = []
        descriptors.reserveCapacity(peripherals.count)
        for peripheral in peripherals {
            storePeripheral(peripheral)
            peripheral.delegate = self
            let restoredState: RestoredPeripheralState
            switch peripheral.state {
            case .connected:
                let hasServices = !(peripheral.services?.isEmpty ?? true)
                restoredState = .connected(hasServices: hasServices)
            case .connecting:
                restoredState = .connecting
            case .disconnected, .disconnecting:
                restoredState = .disconnected
            @unknown default:
                restoredState = .disconnected
            }
            descriptors.append(RestoredPeripheralDescriptor(
                identifier: peripheral.identifier,
                state: restoredState
            ))
        }
        let snapshot = descriptors
        Task { [weak engine] in
            await engine?.handleWillRestoreState(descriptors: snapshot)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let id = peripheral.identifier
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "Oura Ring"
        storePeripheral(peripheral)
        peripheral.delegate = self

        Task { [weak engine] in
            await engine?.handleDiscoveredPeripheral(identifier: id, name: name, rssi: RSSI.intValue)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.delegate = self
        Task { [weak engine] in
            await engine?.handleConnected(peripheral: peripheral)
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        Task { [weak engine] in
            await engine?.handleDidFailToConnect(error: error)
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        Task { [weak engine] in
            await engine?.handleDisconnected(error: error)
        }
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        if let error {
            Task { [weak engine] in
                await engine?.handleGATTError(context: "didDiscoverServices", error: error)
            }
            return
        }
        guard let services = peripheral.services else { return }
        for service in services {
            if service.uuid == GATTConstants.serviceUUID {
                peripheral.discoverCharacteristics([GATTConstants.writeUUID, GATTConstants.notifyUUID], for: service)
            } else if service.uuid == GATTConstants.batteryServiceUUID {
                peripheral.discoverCharacteristics([GATTConstants.batteryLevelUUID], for: service)
            } else if service.uuid == GATTConstants.deviceInformationServiceUUID {
                peripheral.discoverCharacteristics([GATTConstants.firmwareRevisionUUID], for: service)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        if let error {
            let uuid = service.uuid.uuidString
            Task { [weak engine] in
                await engine?.handleGATTError(context: "didDiscoverCharacteristics(\(uuid))", error: error)
            }
            return
        }
        Task { [weak engine] in
            await engine?.handleDiscoveredCharacteristics(service: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        if let error {
            let uuid = characteristic.uuid.uuidString
            Task { [weak engine] in
                await engine?.handleGATTError(context: "didUpdateNotificationState(\(uuid))", error: error)
            }
            return
        }
        Task { [weak engine] in
            await engine?.handleNotificationStateUpdated(characteristic: characteristic)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        let uuid = characteristic.uuid.uuidString
        Task { [weak engine] in
            await engine?.handleDidWriteValue(characteristicUUID: uuid, error: error)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        if let error {
            let uuid = characteristic.uuid.uuidString
            Task { [weak engine] in
                await engine?.handleDidWriteValue(characteristicUUID: "read/notify:\(uuid)", error: error)
            }
            return
        }
        guard let data = characteristic.value, !data.isEmpty else { return }
        let uuid = characteristic.uuid
        if uuid == GATTConstants.batteryLevelUUID {
            Task { [weak engine] in
                await engine?.handleGATTBatteryLevel(data: data)
            }
        } else if uuid == GATTConstants.firmwareRevisionUUID {
            Task { [weak engine] in
                await engine?.handleGATTFirmwareRevision(data: data)
            }
        } else {
            // Enqueue synchronously on CoreBluetooth's serial centralQueue for strict FIFO MTU chunk ordering
            engine?.enqueueIncomingNotification(data)
        }
    }
}
