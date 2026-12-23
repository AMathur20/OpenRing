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

/// Errors thrown by `BLEEngine` control and key management APIs.
public enum BLEEngineError: Error, Sendable, Equatable, LocalizedError {
    case invalidAuthKeyLength(Int)
    case notConnected
    case provisioningFailed(status: UInt8)
    case provisioningTimedOut
    case provisioningAlreadyInProgress

    public var errorDescription: String? {
        switch self {
        case .invalidAuthKeyLength(let actual):
            return "Invalid AES-128 auth key length: expected 16 bytes, got \(actual)."
        case .notConnected:
            return "Ring is not connected or write characteristic is unavailable."
        case .provisioningFailed(let status):
            return String(format: "Ring rejected 0x24 key provisioning (0x25 status=0x%02X).", status)
        case .provisioningTimedOut:
            return "Timed out waiting for ring key provisioning acknowledgment (0x25)."
        case .provisioningAlreadyInProgress:
            return "A key provisioning request (0x24) is already in progress."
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
    private let incomingActionContinuation: AsyncStream<IncomingBLEAction>.Continuation
    private var incomingActionPumpTask: Task<Void, Never>?

    // Test hooks (internal for @testable unit tests)
    internal var testWriteHandler: (@Sendable (Data) -> Void)?
    internal var testConnectHandler: (@Sendable (UUID) -> Bool)?
    internal var paginationIdleTimeoutNanos: UInt64 = 1_500_000_000
    internal var provisioningTimeoutNanos: UInt64 = 5_000_000_000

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
    }

    /// Starts the underlying CBCentralManager.
    public func start(restoreIdentifier: String? = "OpenRingCentralRestoreID") {
        guard bridge == nil else { return }
        log(.info, "Starting CBCentralManager (restoreID=\(restoreIdentifier ?? "none"))")
        self.bridge = BLECentralBridge(engine: self, restoreIdentifier: restoreIdentifier)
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
            if pendingAutoReconnect, !userInitiatedDisconnect, state == .disconnected, let uuid = lastRingUUID {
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
    }

    internal func handleDisconnected(error: (any Error)?) {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        autoSyncTask?.cancel()
        autoSyncTask = nil
        finishPendingProvisioning(result: .failure(BLEEngineError.notConnected))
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
                if autoSyncOnConnect {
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
              !paginationState.isActive else {
            return
        }
        log(.info, "Auto-sync on connect: syncing battery, firmware, and incremental history")
        await syncDataAndTelemetry(includeFirmware: true)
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
        if let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] {
            for peripheral in peripherals {
                storePeripheral(peripheral)
                peripheral.delegate = self
            }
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
