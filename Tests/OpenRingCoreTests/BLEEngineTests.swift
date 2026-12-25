import Testing
import Foundation
import CoreBluetooth
@testable import OpenRingCore

/// Thread-safe recorder for outgoing BLE write payloads during unit tests.
private final class WriteRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var packets: [Data] = []

    func record(_ data: Data) {
        lock.lock()
        packets.append(data)
        lock.unlock()
    }

    func all() -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        return packets
    }

    func reset() {
        lock.lock()
        packets.removeAll()
        lock.unlock()
    }
}

@Suite("BLEEngine, Diagnostics & Anchoring Tests")
struct BLEEngineTests {

    private let defaultKey = Data((1...16).map { UInt8($0) })

    @Test("BLEEngine initializes with valid 16-byte key and active streams")
    func testInitializationAndStreams() async {
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)

        let initialState = await engine.state
        let activeKey = await engine.currentAuthKey()
        let initialTelemetry = await engine.currentTelemetry()

        #expect(initialState == .disconnected)
        #expect(activeKey == defaultKey)
        #expect(initialTelemetry == RingTelemetry(batteryPercent: nil, firmwareVersion: nil))

        // Verify all nonisolated streams are accessible
        _ = engine.states
        _ = engine.events
        _ = engine.discoveredRings
        _ = engine.telemetry
        _ = engine.syncStatuses
        #expect(await engine.currentSyncStatus() == HistorySyncStatus(
            isSyncing: false,
            pagesCompleted: 0,
            eventsReceived: 0,
            bytesRemaining: nil,
            lastSyncedRingTimestamp: 0
        ))
    }

    @Test("Central state transitions map unsupported, unauthorized, poweredOff, and poweredOn")
    func testCentralStateTransitions() async {
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))

        await engine.handleCentralStateChange(cbState: .unsupported, authStatus: .notDetermined)
        #expect(await engine.state == .unsupported)

        await engine.handleCentralStateChange(cbState: .unauthorized, authStatus: .denied)
        #expect(await engine.state == .unauthorized)

        await engine.handleCentralStateChange(cbState: .poweredOff, authStatus: .allowedAlways)
        #expect(await engine.state == .poweredOff)

        await engine.handleCentralStateChange(cbState: .poweredOn, authStatus: .allowedAlways)
        #expect(await engine.state == .disconnected)
    }

    @Test("Characteristic discovery order race waits for write + notify + isNotifying and sends authNonce once")
    func testCharacteristicDiscoveryOrderAndSingleAuth() async {
        // Order A: notify ready + notifying before write is discovered
        let recorderA = WriteRecorder()
        let engineA = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engineA.setTestWriteHandler { recorderA.record($0) }

        await engineA.simulateCharacteristicReadiness(notifyReady: true, isNotifying: true)
        #expect(recorderA.all().isEmpty)
        #expect(await engineA.state == .disconnected)

        await engineA.simulateCharacteristicReadiness(writeReady: true)
        #expect(recorderA.all() == [OuraProtocolRequests.authNonce()])
        #expect(await engineA.state == .authenticating)

        // Duplicate notification state callback must not re-send authNonce
        await engineA.simulateCharacteristicReadiness(isNotifying: true)
        #expect(recorderA.all().count == 1)

        // Order B: write ready first, then notify discovered (notifying=false), then notifying=true
        let recorderB = WriteRecorder()
        let engineB = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engineB.setTestWriteHandler { recorderB.record($0) }

        await engineB.simulateCharacteristicReadiness(writeReady: true)
        #expect(recorderB.all().isEmpty)

        await engineB.simulateCharacteristicReadiness(notifyReady: true, isNotifying: false)
        #expect(recorderB.all().isEmpty)

        await engineB.simulateCharacteristicReadiness(isNotifying: true)
        #expect(recorderB.all() == [OuraProtocolRequests.authNonce()])
        #expect(await engineB.state == .authenticating)
    }

    @Test("Auth challenge encrypts nonce with active key and success packet authenticates & syncs clock")
    func testAuthChallengeAndSuccessResponse() async throws {
        let recorder = WriteRecorder()
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)
        await engine.setTestWriteHandler { recorder.record($0) }

        let nonce = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F])
        let noncePacket = Packet(tag: 0x2F, payload: Data([0x2C]) + nonce)
        await engine.handleIncomingNotification(data: noncePacket.encode())

        #expect(await engine.pendingChallengeNonce == nonce)

        let writtenAfterChallenge = recorder.all()
        #expect(writtenAfterChallenge.count == 1)
        let authResp = writtenAfterChallenge[0]
        #expect(authResp.count == 19)
        #expect(authResp[0] == 0x2F)
        #expect(authResp[1] == 17)
        #expect(authResp[2] == 0x2D)

        let ciphertext = authResp.subdata(in: 3..<19)
        let decrypted = try OuraAuthCrypto.decryptCiphertext(ciphertext, key: defaultKey)
        #expect(decrypted == nonce)

        // Now deliver auth success (0x2F / 0x2E / 0x00)
        let authSuccess = Packet(tag: 0x2F, payload: Data([0x2E, 0x00]))
        await engine.handleIncomingNotification(data: authSuccess.encode())

        #expect(await engine.state == .connected(authenticated: true))

        // Verify automatic clock sync (0x12) was emitted with local timezone offset
        let writtenAfterSuccess = recorder.all()
        #expect(writtenAfterSuccess.count == 2)
        let syncPacket = writtenAfterSuccess[1]
        #expect(syncPacket.count == 11)
        #expect(syncPacket[0] == 0x12)
        #expect(syncPacket[1] == 9)
        let expectedTz = UInt8(bitPattern: Int8(clamping: TimeZone.current.secondsFromGMT() / 1800))
        #expect(syncPacket[10] == expectedTz)
    }

    @Test("Auth failure packet transitions state to error")
    func testAuthFailureResponse() async {
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        let authFail = Packet(tag: 0x2F, payload: Data([0x2E, 0x01]))
        await engine.handleIncomingNotification(data: authFail.encode())

        let state = await engine.state
        if case .error(let msg) = state {
            #expect(msg.contains("authenticationError") || msg.contains("failed"))
        } else {
            Issue.record("Expected .error state, got \(state)")
        }
    }

    @Test("updateAuthKey validates 16-byte length and updates active key for subsequent auth")
    func testUpdateAuthKey() async throws {
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))

        await #expect(throws: BLEEngineError.invalidAuthKeyLength(4)) {
            try await engine.updateAuthKey(Data([0x01, 0x02, 0x03, 0x04]))
        }
        #expect(await engine.currentAuthKey() == defaultKey)

        let updatedKey = Data(repeating: 0xAA, count: 16)
        try await engine.updateAuthKey(updatedKey)
        #expect(await engine.currentAuthKey() == updatedKey)

        let recorder = WriteRecorder()
        await engine.setTestWriteHandler { recorder.record($0) }
        let nonce = Data(repeating: 0x55, count: 15)
        await engine.handleIncomingNotification(data: Packet(tag: 0x2F, payload: Data([0x2C]) + nonce).encode())

        let resp = try #require(recorder.all().first)
        let decrypted = try OuraAuthCrypto.decryptCiphertext(resp.subdata(in: 3..<19), key: updatedKey)
        #expect(decrypted == nonce)
    }

    @Test("provisionAuthKey validates connection and key length, awaits 0x25 ACK before updating key, and triggers re-auth")
    func testProvisionAuthKey() async throws {
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)
        let newKey = Data(repeating: 0x42, count: 16)

        // Invalid length fails
        await #expect(throws: BLEEngineError.invalidAuthKeyLength(3)) {
            try await engine.provisionAuthKey(Data([0x01, 0x02, 0x03]))
        }

        // Disconnected / unwritable fails without changing active key
        await #expect(throws: BLEEngineError.notConnected) {
            try await engine.provisionAuthKey(newKey)
        }
        #expect(await engine.currentAuthKey() == defaultKey)

        // Connected write path sends 0x24 packet and waits for 0x25 ACK before mutating authKey
        let recorder = WriteRecorder()
        await engine.setTestWriteHandler { recorder.record($0) }
        await engine.setLastSyncedTimestamp(5_000)

        let provisionTask = Task {
            try await engine.provisionAuthKey(newKey)
        }
        // Wait briefly for 0x24 write to fire
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(recorder.all() == [OuraProtocolRequests.setAuthKey(newKey)])
        // Key must NOT be updated before 0x25 ACK arrives
        #expect(await engine.currentAuthKey() == defaultKey)

        // Deliver 0x25 ACK status=0x00 -> accepts key, resets cursor, and auto-retriggers auth (0x2F/0x2B)
        await engine.handleIncomingNotification(data: Packet(tag: 0x25, payload: Data([0x00])).encode())
        try await provisionTask.value

        #expect(await engine.currentAuthKey() == newKey)
        #expect(await engine.lastSyncedTimestamp() == 0)
        #expect(recorder.all() == [OuraProtocolRequests.setAuthKey(newKey), OuraProtocolRequests.authNonce()])
        #expect(await engine.state == .authenticating)

        let entries = await logger.entries(subsystem: .ble)
        #expect(entries.contains { $0.message.contains("0x24") })
        #expect(entries.contains { $0.message.contains("0x25") && $0.message.contains("accepted") })
    }

    @Test("provisionAuthKey rejects non-zero 0x25 ACK, times out cleanly, and cancels on disconnect without mutating key")
    func testProvisionAuthKeyRejectionTimeoutAndDisconnect() async {
        let newKey = Data(repeating: 0x99, count: 16)

        // 1. Ring rejects with 0x25 status=0x01 -> throws provisioningFailed(status: 0x01), key unchanged
        let engineReject = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engineReject.setTestWriteHandler { _ in }
        let rejectTask = Task {
            try await engineReject.provisionAuthKey(newKey)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        await engineReject.handleIncomingNotification(data: Packet(tag: 0x25, payload: Data([0x01])).encode())

        await #expect(throws: BLEEngineError.provisioningFailed(status: 0x01)) {
            try await rejectTask.value
        }
        #expect(await engineReject.currentAuthKey() == defaultKey)

        // 2. No 0x25 ACK before timeout -> throws provisioningTimedOut, key unchanged
        let engineTimeout = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engineTimeout.setTestWriteHandler { _ in }
        await engineTimeout.setProvisioningTimeoutForTesting(nanoseconds: 60_000_000)

        await #expect(throws: BLEEngineError.provisioningTimedOut) {
            try await engineTimeout.provisionAuthKey(newKey)
        }
        #expect(await engineTimeout.currentAuthKey() == defaultKey)

        // 3. Disconnect while awaiting 0x25 -> throws notConnected, key unchanged
        let engineDisconnect = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engineDisconnect.setTestWriteHandler { _ in }
        let disconnectTask = Task {
            try await engineDisconnect.provisionAuthKey(newKey)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        await engineDisconnect.disconnect()

        await #expect(throws: BLEEngineError.notConnected) {
            try await disconnectTask.value
        }
        #expect(await engineDisconnect.currentAuthKey() == defaultKey)
    }

    @Test("Battery (0x0D), 18-byte firmware (0x09), fallbacks, and GATT telemetry parsing")
    func testBatteryAndFirmwareTelemetryParsing() async {
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)

        let firstTelemetryTask = Task<RingTelemetry?, Never> {
            for await item in engine.telemetry {
                return item
            }
            return nil
        }

        // Oura 0x0D battery response (87% + charging byte 0x01)
        await engine.handleIncomingNotification(data: Packet(tag: 0x0D, payload: Data([87, 0x01])).encode())
        let streamed = await firstTelemetryTask.value
        #expect(streamed == RingTelemetry(batteryPercent: 87, firmwareVersion: nil))

        // Real Gen 3 18-byte 0x09 firmware response: [api(3), fw(3), boot(3), bt(3), mac(6)]
        // Must extract fw (bytes[3..<6] = "3.0.1"), NOT api (bytes[0..<3] = "1.18.1").
        let gen3FirmwarePayload = Data([
            1, 18, 1,                   // API version 1.18.1
            3, 0, 1,                    // Firmware version 3.0.1
            1, 0, 3,                    // Bootloader version 1.0.3
            5, 0, 4,                    // BT stack version 5.0.4
            0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF // MAC address
        ])
        await engine.handleIncomingNotification(data: Packet(tag: 0x09, payload: gen3FirmwarePayload).encode())
        #expect(await engine.currentTelemetry() == RingTelemetry(batteryPercent: 87, firmwareVersion: "3.0.1"))

        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.message.contains("0x0D") && $0.message.contains("87%") && $0.message.contains("charging=0x01") })
        #expect(bleLogs.contains { $0.message.contains("0x09") && $0.message.contains("fw=3.0.1") && $0.message.contains("api=1.18.1") && $0.message.contains("boot=1.0.3") && $0.message.contains("bt=5.0.4") })

        // Short 3-byte 0x09 fallback ([3, 0, 2] -> "3.0.2")
        await engine.handleIncomingNotification(data: Packet(tag: 0x09, payload: Data([3, 0, 2])).encode())
        #expect(await engine.currentTelemetry() == RingTelemetry(batteryPercent: 87, firmwareVersion: "3.0.2"))

        // Printable ASCII 0x09 fallback ("2.9.25")
        await engine.handleIncomingNotification(data: Packet(tag: 0x09, payload: Data("2.9.25".utf8)).encode())
        #expect(await engine.currentTelemetry() == RingTelemetry(batteryPercent: 87, firmwareVersion: "2.9.25"))

        // Standard GATT fallback handlers (0x2A19 / 0x2A26)
        await engine.handleGATTBatteryLevel(data: Data([64]))
        await engine.handleGATTFirmwareRevision(data: Data("3.1.2\n".utf8))
        #expect(await engine.currentTelemetry() == RingTelemetry(batteryPercent: 64, firmwareVersion: "3.1.2"))
    }

    @Test("History event stream routing and paginated 0x10/0x11 draining")
    func testHistoryEventRoutingAndPagination() async throws {
        let recorder = WriteRecorder()
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)
        await engine.setTestWriteHandler { recorder.record($0) }
        await engine.setPaginationIdleTimeoutForTesting(nanoseconds: 500_000_000)

        let eventTask = Task<RingEvent?, Never> {
            for await event in engine.events {
                return event
            }
            return nil
        }

        // Start paginated sync: 2 events per page, up to 4 pages
        await engine.requestHistorySync(startTimestamp: 0, maxEventsPerPage: 2, maxPages: 4)
        #expect(recorder.all().count == 1)
        #expect(recorder.all()[0] == OuraProtocolRequests.getEvents(startTimestamp: 0, maxEvents: 2))

        // Page 1: send 2 HRV events (ts=1000 and ts=2000) followed by 0x11 page summary (eventsReceived=2, bytesLeft=1000)
        let ev1 = Packet(tag: 0x5D, payload: Data([0xE8, 0x03, 0x00, 0x00, 54, 62])) // ts = 1000
        let ev2 = Packet(tag: 0x5D, payload: Data([0xD0, 0x07, 0x00, 0x00, 52, 66])) // ts = 2000
        let page1End = Packet(tag: 0x11, payload: Data([2, 0x00, 0xE8, 0x03, 0x00, 0x00]))

        await engine.handleIncomingNotification(data: ev1.encode() + ev2.encode() + page1End.encode())

        // Verify first event arrived on events stream
        let firstEvent = try #require(await eventTask.value)
        #expect(firstEvent.tag == 0x5D)
        #expect(firstEvent.timestampDeciseconds == 1000)
        if case .hrv(let samples) = firstEvent.payload {
            #expect(samples.count == 1)
            #expect(samples[0].averageHeartRateBpm == 54)
            #expect(samples[0].averageRmssdMs == 62)
        } else {
            Issue.record("Expected .hrv payload")
        }

        // Full page should have automatically requested Page 2 starting at timestamp 2000
        #expect(recorder.all().count == 2)
        #expect(recorder.all()[1] == OuraProtocolRequests.getEvents(startTimestamp: 2000, maxEvents: 2))

        // Page 2: short page (only 1 event, ts=3000) + 0x11 summary -> must stop cleanly
        let ev3 = Packet(tag: 0x5D, payload: Data([0xB8, 0x0B, 0x00, 0x00, 50, 70])) // ts = 3000
        let page2End = Packet(tag: 0x11, payload: Data([1, 0x00, 0x00, 0x00, 0x00, 0x00]))
        await engine.handleIncomingNotification(data: ev3.encode() + page2End.encode())
        #expect(recorder.all().count == 2)
        #expect(await engine.lastSyncedTimestamp() == 3000)
        #expect(await engine.currentSyncStatus() == HistorySyncStatus(
            isSyncing: false,
            pagesCompleted: 2,
            eventsReceived: 3,
            bytesRemaining: 0,
            lastSyncedRingTimestamp: 3000,
            progressFraction: 1.0
        ))

        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.message.contains("0x11") && $0.message.contains("eventsReceived=2") && $0.message.contains("bytesLeft=1000") })
        #expect(bleLogs.contains { $0.message.contains("0x11_completion") })
    }

    @Test("Duplicate requestHistorySync is ignored while sync is already in flight")
    func testDuplicateHistorySyncIgnoredWhileActive() async {
        let recorder = WriteRecorder()
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)
        await engine.setTestWriteHandler { recorder.record($0) }
        await engine.setPaginationIdleTimeoutForTesting(nanoseconds: 5_000_000_000)

        await engine.requestHistorySync(startTimestamp: 0, maxEventsPerPage: 16, maxPages: 8)
        #expect(recorder.all().count == 1)
        #expect(await engine.currentSyncStatus().isSyncing == true)

        // Second request while active must be ignored with zero extra writes
        await engine.requestHistorySync(startTimestamp: 0, maxEventsPerPage: 16, maxPages: 8)
        #expect(recorder.all().count == 1)

        // Allow fire-and-forget logAsync task from synchronous requestHistorySync to complete
        try? await Task.sleep(nanoseconds: 50_000_000)
        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.message.contains("Ignoring duplicate history sync request") })

        // Clean up active timer
        await engine.disconnect()
    }

    @Test("0x11 bytesLeft > 0 drains partial pages and bytesLeft == 0 stops immediately even on full page")
    func testBytesLeftDrivenPagination() async {
        let recorder = WriteRecorder()
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engine.setTestWriteHandler { recorder.record($0) }
        await engine.setPaginationIdleTimeoutForTesting(nanoseconds: 5_000_000_000)

        // Request maxEventsPerPage = 4
        await engine.requestHistorySync(startTimestamp: 0, maxEventsPerPage: 4, maxPages: 10)
        #expect(recorder.all().count == 1)

        // Page 1: ONLY 1 event (< maxEventsPerPage=4), but bytesLeft = 512 (> 0) -> MUST keep draining!
        let ev1 = Packet(tag: 0x5D, payload: Data([0xE8, 0x03, 0x00, 0x00, 55, 60])) // ts = 1000
        let page1Summary = Packet(tag: 0x11, payload: Data([1, 0x00, 0x00, 0x02, 0x00, 0x00])) // bytesLeft = 512
        await engine.handleIncomingNotification(data: ev1.encode() + page1Summary.encode())

        #expect(recorder.all().count == 2)
        #expect(recorder.all()[1] == OuraProtocolRequests.getEvents(startTimestamp: 1000, maxEvents: 4))
        // Per-page checkpointing updates lastSyncedRingTimestamp immediately after Page 1
        #expect(await engine.currentSyncStatus() == HistorySyncStatus(
            isSyncing: true,
            pagesCompleted: 1,
            eventsReceived: 1,
            bytesRemaining: 512,
            lastSyncedRingTimestamp: 1000,
            progressFraction: 0.0
        ))

        // Page 2: FULL page of 4 events, but bytesLeft == 0 -> MUST stop immediately (no wasted 3rd request!)
        let ev2 = Packet(tag: 0x5D, payload: Data([0xD0, 0x07, 0x00, 0x00, 54, 62])) // ts = 2000
        let ev3 = Packet(tag: 0x5D, payload: Data([0xB8, 0x0B, 0x00, 0x00, 53, 64])) // ts = 3000
        let ev4 = Packet(tag: 0x5D, payload: Data([0xA0, 0x0F, 0x00, 0x00, 52, 66])) // ts = 4000
        let ev5 = Packet(tag: 0x5D, payload: Data([0x88, 0x13, 0x00, 0x00, 51, 68])) // ts = 5000
        let page2Summary = Packet(tag: 0x11, payload: Data([4, 0x00, 0x00, 0x00, 0x00, 0x00])) // bytesLeft = 0
        await engine.handleIncomingNotification(
            data: ev2.encode() + ev3.encode() + ev4.encode() + ev5.encode() + page2Summary.encode()
        )

        #expect(recorder.all().count == 2)
        #expect(await engine.currentSyncStatus() == HistorySyncStatus(
            isSyncing: false,
            pagesCompleted: 2,
            eventsReceived: 5,
            bytesRemaining: 0,
            lastSyncedRingTimestamp: 5000,
            progressFraction: 1.0
        ))
        #expect(await engine.lastSyncedTimestamp() == 5000)
    }

    @Test("Incremental sync cursor resumes at lastSyncedTimestamp + 1 and resetSyncCursor resets to 0")
    func testIncrementalSyncCursorAndReset() async {
        let recorder = WriteRecorder()
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engine.setTestWriteHandler { recorder.record($0) }
        await engine.setPaginationIdleTimeoutForTesting(nanoseconds: 5_000_000_000)

        // Initial nil startTimestamp starts at 0
        await engine.requestHistorySync(startTimestamp: nil, maxEventsPerPage: 16)
        #expect(recorder.all()[0] == OuraProtocolRequests.getEvents(startTimestamp: 0, maxEvents: 16))

        let ev = Packet(tag: 0x5D, payload: Data([0xE8, 0x03, 0x00, 0x00, 55, 60])) // ts = 1000
        let done = Packet(tag: 0x11, payload: Data([1, 0x00, 0x00, 0x00, 0x00, 0x00]))
        await engine.handleIncomingNotification(data: ev.encode() + done.encode())
        #expect(await engine.lastSyncedTimestamp() == 1000)

        // Next incremental sync starts at 1001
        await engine.requestHistorySync(startTimestamp: nil, maxEventsPerPage: 16)
        #expect(recorder.all()[1] == OuraProtocolRequests.getEvents(startTimestamp: 1001, maxEvents: 16))

        // Empty sync (0 events) must NOT advance cursor past 1000
        await engine.handleIncomingNotification(data: Packet(tag: 0x11, payload: Data([0, 0, 0, 0, 0, 0])).encode())
        #expect(await engine.lastSyncedTimestamp() == 1000)

        // resetSyncCursor resets cursor to 0 and emits updated status
        await engine.resetSyncCursor()
        #expect(await engine.lastSyncedTimestamp() == 0)
        #expect(await engine.currentSyncStatus().lastSyncedRingTimestamp == 0)

        await engine.requestHistorySync(startTimestamp: nil, maxEventsPerPage: 16)
        #expect(recorder.all()[2] == OuraProtocolRequests.getEvents(startTimestamp: 0, maxEvents: 16))
        await engine.disconnect()
    }

    @Test("TimeSync ACK (0x13) detects ring reboot and resets cursor when lastSynced > ringUptime")
    func testTimeSyncAckRebootCursorReset() async {
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)

        // Set cursor to 600,000 deciseconds
        await engine.setLastSyncedTimestamp(600_000)
        #expect(await engine.lastSyncedTimestamp() == 600_000)

        // Ring uptime = 700,000 (>= cursor) -> cursor preserved
        var highUptime: UInt32 = 700_000
        let highPayload = withUnsafeBytes(of: &highUptime) { Data($0) }
        await engine.handleIncomingNotification(data: Packet(tag: 0x13, payload: highPayload).encode())
        #expect(await engine.lastSyncedTimestamp() == 600_000)

        // Real Gen 3 reboot payload: be d2 07 00 = 512,702 (< 600,000) -> cursor resets to 0
        let rebootPayload = Data([0xBE, 0xD2, 0x07, 0x00])
        await engine.handleIncomingNotification(data: Packet(tag: 0x13, payload: rebootPayload).encode())
        #expect(await engine.lastSyncedTimestamp() == 0)
        #expect(await engine.currentSyncStatus().lastSyncedRingTimestamp == 0)

        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.message.contains("ringUptime=512702") })
        #expect(bleLogs.contains { $0.message.contains("Detected ring reboot") })
    }

    @Test("disconnect cancels active pagination and emits isSyncing = false on syncStatuses")
    func testDisconnectEmitsSyncStopped() async {
        let recorder = WriteRecorder()
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engine.setTestWriteHandler { recorder.record($0) }
        await engine.setPaginationIdleTimeoutForTesting(nanoseconds: 5_000_000_000)

        let statusesTask = Task<[HistorySyncStatus], Never> {
            var collected: [HistorySyncStatus] = []
            for await status in engine.syncStatuses {
                collected.append(status)
                if collected.count == 2 {
                    break
                }
            }
            return collected
        }

        await engine.requestHistorySync(startTimestamp: 0, maxEventsPerPage: 16)
        #expect(await engine.currentSyncStatus().isSyncing == true)

        await engine.disconnect()
        #expect(await engine.currentSyncStatus().isSyncing == false)

        let statuses = await statusesTask.value
        #expect(statuses.count == 2)
        #expect(statuses[0].isSyncing == true)
        #expect(statuses[1].isSyncing == false)
    }

    @Test("TimeSync ACK (0x13) logs receipt and hex payload")
    func testTimeSyncAckLogging() async {
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)

        await engine.handleIncomingNotification(data: Packet(tag: 0x13, payload: Data([0x00, 0xAB])).encode())

        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.message.contains("0x13") && $0.message.contains("00ab") })
    }

    @Test("SetAuthKey ACK (0x25) auto-retriggers auth on status=0x00 and skips reauth on failure")
    func testSetAuthKeyAckAutoReauth() async {
        let recorder = WriteRecorder()
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)
        await engine.setTestWriteHandler { recorder.record($0) }

        // Failure status (0x01) logs without re-triggering authNonce
        await engine.handleIncomingNotification(data: Packet(tag: 0x25, payload: Data([0x01])).encode())
        #expect(recorder.all().isEmpty)
        #expect(await engine.state == .disconnected)

        // Success status (0x00) while writable automatically re-triggers 0x2F/0x2B authNonce
        await engine.handleIncomingNotification(data: Packet(tag: 0x25, payload: Data([0x00])).encode())
        #expect(recorder.all() == [OuraProtocolRequests.authNonce()])
        #expect(await engine.state == .authenticating)

        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.message.contains("0x25") && $0.message.contains("status=0x01") })
        #expect(bleLogs.contains { $0.message.contains("0x25") && $0.message.contains("status=0x00") })
        #expect(bleLogs.contains { $0.message.contains("re-triggering auth handshake") })
    }

    @Test("Unhandled control packets (< 0x41) are logged with tag and payload hex")
    func testUnhandledControlPacketLogging() async {
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)

        // Unknown top-level control packet (< 0x41)
        await engine.handleIncomingNotification(data: Packet(tag: 0x1F, payload: Data([0xDE, 0xAD])).encode())
        // Unhandled extended error packet (e.g. Oura 0x2F / 0x2F unauthenticated error)
        await engine.handleIncomingNotification(data: Packet(tag: 0x2F, payload: Data([0x2F, 0x01])).encode())

        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.message.contains("Unhandled control packet 0x1F") && $0.message.contains("dead") })
        #expect(bleLogs.contains { $0.message.contains("Unhandled control packet 0x2F") && $0.message.contains("2f01") })
    }

    @Test("synchronizeClock encodes actual timezone half-hours offset")
    func testSynchronizeClockTimezoneOffset() async throws {
        let recorder = WriteRecorder()
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engine.setTestWriteHandler { recorder.record($0) }

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let pst = try #require(TimeZone(secondsFromGMT: -8 * 3600))
        let ist = try #require(TimeZone(secondsFromGMT: 5 * 3600 + 30 * 60))

        await engine.synchronizeClock(date: fixedDate, timeZone: pst)
        await engine.synchronizeClock(date: fixedDate, timeZone: ist)

        let writes = recorder.all()
        #expect(writes.count == 2)
        #expect(Int8(bitPattern: writes[0][10]) == -16) // -8 hours = -16 half-hours
        #expect(Int8(bitPattern: writes[1][10]) == 11)  // +5.5 hours = +11 half-hours
    }

    @Test("Scan timeout stops scanning and returns state to disconnected")
    func testScanTimeout() async {
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engine.enterScanningForTesting(timeoutSeconds: 0.05)
        #expect(await engine.state == .scanning)

        try? await Task.sleep(nanoseconds: 150_000_000)
        #expect(await engine.state == .disconnected)
    }

    @Test("DiagnosticLogger enforces bounded ring buffer, subsystem filtering, logAsync, and clear")
    func testDiagnosticLoggerRingBuffer() async {
        let logger = DiagnosticLogger(capacity: 3)

        await logger.log(.ble, level: .debug, "entry-1")
        await logger.log(.sync, level: .info, "entry-2")
        await logger.log(.database, level: .warning, "entry-3")
        await logger.log(.ble, level: .error, "entry-4")
        await logger.log(.ai, level: .info, "entry-5")

        let allEntries = await logger.entries()
        #expect(allEntries.count == 3)
        #expect(allEntries.map(\.message) == ["entry-3", "entry-4", "entry-5"])
        #expect(allEntries.map(\.subsystem) == [.database, .ble, .ai])
        #expect(allEntries.map(\.level) == [.warning, .error, .info])

        let bleOnly = await logger.entries(subsystem: .ble)
        #expect(bleOnly.count == 1)
        #expect(bleOnly[0].message == "entry-4")

        logger.logAsync(.app, level: .info, "entry-6")
        try? await Task.sleep(nanoseconds: 50_000_000)
        let afterAsync = await logger.entries()
        #expect(afterAsync.count == 3)
        #expect(afterAsync.last?.message == "entry-6")
        #expect(afterAsync.last?.subsystem == .app)

        await logger.clear()
        #expect(await logger.entries().isEmpty)
    }

    @Test("RingEvent.anchoredTimestampMs accurately maps ring deciseconds via 0x42 anchor")
    func testRingEventAnchoredTimestampMs() {
        let anchorUnix: UInt32 = 1_750_000_000 // Unix seconds
        let anchorDeciseconds: UInt32 = 50_000

        // Exact anchor match
        let atAnchor = RingEvent(
            tag: 0x42,
            name: "time_sync",
            timestampDeciseconds: anchorDeciseconds,
            rawBody: Data(),
            payload: .timeSync(unixSeconds: anchorUnix)
        )
        #expect(atAnchor.anchoredTimestampMs(anchorRingDeciseconds: anchorDeciseconds, anchorUnixSeconds: anchorUnix) == 1_750_000_000_000)

        // 300 seconds (3,000 deciseconds) AFTER anchor -> +300,000 ms
        let afterEvent = RingEvent(
            tag: 0x5D,
            name: "hrv_event",
            timestampDeciseconds: anchorDeciseconds + 3_000,
            rawBody: Data(),
            payload: .hrv(samples: [])
        )
        #expect(afterEvent.anchoredTimestampMs(anchorRingDeciseconds: anchorDeciseconds, anchorUnixSeconds: anchorUnix) == 1_750_000_300_000)

        // 120 seconds (1,200 deciseconds) BEFORE anchor -> -120,000 ms
        let beforeEvent = RingEvent(
            tag: 0x46,
            name: "temp_event",
            timestampDeciseconds: anchorDeciseconds - 1_200,
            rawBody: Data(),
            payload: .temperature(temperaturesCelsius: [36.5])
        )
        #expect(beforeEvent.anchoredTimestampMs(anchorRingDeciseconds: anchorDeciseconds, anchorUnixSeconds: anchorUnix) == 1_749_999_880_000)
    }

    @Test("OuraAuthCrypto hex conversion round-trip and KeychainAuthKeyStore length validation")
    func testHexRoundTripAndKeychainValidation() throws {
        let hex = OuraAuthCrypto.dataToHexString(defaultKey)
        #expect(hex == "0102030405060708090a0b0c0d0e0f10")
        #expect(OuraAuthCrypto.hexStringToData(hex) == defaultKey)

        let store = KeychainAuthKeyStore(service: "org.openring.auth.test", account: "validation_only")
        #expect(throws: KeychainError.invalidKeyLength(5)) {
            try store.saveKey(Data([1, 2, 3, 4, 5]))
        }
    }

    @Test("Routine CBError idle disconnects map to .disconnected while real errors and connect failures map to .error")
    func testRoutineIdleDisconnectVsRealErrors() async {
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)

        // 1. CBError.connectionTimeout (code 6) -> normal .disconnected (NOT .error)
        await engine.handleDisconnected(error: CBError(.connectionTimeout))
        #expect(await engine.state == .disconnected)

        // 2. CBError.peripheralDisconnected (code 7) -> normal .disconnected (NOT .error)
        await engine.handleDisconnected(error: CBError(.peripheralDisconnected))
        #expect(await engine.state == .disconnected)

        // 3. Genuine BLE error (peerRemovedPairingInformation) -> .error
        await engine.handleDisconnected(error: CBError(.peerRemovedPairingInformation))
        if case .error(let msg) = await engine.state {
            #expect(msg.contains("Disconnected:"))
        } else {
            Issue.record("Expected .error state for peerRemovedPairingInformation")
        }

        // 4. didFailToConnect with timeout -> .error ("Failed to connect:")
        await engine.handleDidFailToConnect(error: CBError(.connectionTimeout))
        if case .error(let msg) = await engine.state {
            #expect(msg.contains("Failed to connect:"))
        } else {
            Issue.record("Expected .error state for handleDidFailToConnect")
        }

        try? await Task.sleep(nanoseconds: 50_000_000)
        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.level == .info && $0.message.contains("Ring disconnected (idle/timeout)") })
    }

    @Test("reconnectLastRing queues before poweredOn, reconnects on poweredOn, and respects manual disconnect")
    func testReconnectLastRingAndManualDisconnectGuard() async {
        final class ConnectRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var ids: [UUID] = []
            var shouldSucceed: Bool = true
            func record(_ id: UUID) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                ids.append(id)
                return shouldSucceed
            }
            func all() -> [UUID] {
                lock.lock()
                defer { lock.unlock() }
                return ids
            }
        }

        let recorder = ConnectRecorder()
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engine.setTestConnectHandler { recorder.record($0) }

        // 1. No saved UUID -> false
        #expect(await engine.reconnectLastRing() == false)
        #expect(recorder.all().isEmpty)

        // 2. Save a ring UUID; calling reconnectLastRing before .poweredOn queues pendingAutoReconnect
        let ringId = UUID()
        await engine.saveLastRingUUID(ringId)
        #expect(await engine.lastConnectedRingUUID() == ringId)
        #expect(await engine.reconnectLastRing() == true)
        #expect(recorder.all().isEmpty) // waiting for poweredOn

        // 3. Bluetooth powers on -> automatically initiates reconnect to saved ring
        await engine.handleCentralStateChange(cbState: .poweredOn, authStatus: .allowedAlways)
        #expect(recorder.all() == [ringId])
        #expect(await engine.state == .connecting)

        // 4. Routine idle timeout drops to .disconnected (NOT manual disconnect) -> reconnectLastRing succeeds immediately
        await engine.handleDisconnected(error: CBError(.connectionTimeout))
        #expect(await engine.state == .disconnected)
        #expect(await engine.reconnectLastRing() == true)
        #expect(recorder.all() == [ringId, ringId])
        #expect(await engine.state == .connecting)

        // 5. Explicit user disconnect() sets userInitiatedDisconnect -> reconnectLastRing returns false
        await engine.disconnect()
        #expect(await engine.state == .disconnected)
        #expect(await engine.reconnectLastRing() == false)
        #expect(recorder.all().count == 2)

        // 6. Failed retrievePeripherals (handler returns false) returns to .disconnected instead of stalling in .connecting
        recorder.shouldSucceed = false
        await engine.connect(to: ringId)
        #expect(await engine.state == .disconnected)
    }

    @Test("Per-page cursor checkpointing survives mid-sync disconnect and default maxEventsPerPage is 64")
    func testPerPageCursorCheckpointingSurvivesMidSyncDisconnect() async {
        let recorder = WriteRecorder()
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engine.setTestWriteHandler { recorder.record($0) }
        await engine.setPaginationIdleTimeoutForTesting(nanoseconds: 5_000_000_000)

        // Default maxEventsPerPage must be 64
        await engine.requestHistorySync()
        #expect(recorder.all().count == 1)
        #expect(recorder.all()[0] == OuraProtocolRequests.getEvents(startTimestamp: 0, maxEvents: 64))

        // Page 1 completes with ts=1000, 2000 and bytesLeft=512 -> cursor immediately checkpoints to 2000
        let ev1 = Packet(tag: 0x5D, payload: Data([0xE8, 0x03, 0x00, 0x00, 55, 60])) // ts = 1000
        let ev2 = Packet(tag: 0x5D, payload: Data([0xD0, 0x07, 0x00, 0x00, 54, 62])) // ts = 2000
        let page1Summary = Packet(tag: 0x11, payload: Data([2, 0x00, 0x00, 0x02, 0x00, 0x00]))
        await engine.handleIncomingNotification(data: ev1.encode() + ev2.encode() + page1Summary.encode())
        #expect(await engine.lastSyncedTimestamp() == 2000)
        #expect(await engine.currentSyncStatus().isSyncing == true)

        // Page 2 delivers 1 event (ts=3500) then ring disconnects mid-page due to timeout
        let ev3 = Packet(tag: 0x5D, payload: Data([0xAC, 0x0D, 0x00, 0x00, 53, 64])) // ts = 3500
        await engine.handleIncomingNotification(data: ev3.encode())
        await engine.handleDisconnected(error: CBError(.connectionTimeout))

        #expect(await engine.state == .disconnected)
        #expect(await engine.currentSyncStatus().isSyncing == false)
        #expect(await engine.lastSyncedTimestamp() == 3500)
        #expect(await engine.currentSyncStatus().lastSyncedRingTimestamp == 3500)

        // Next incremental sync resumes from 3501 instead of restarting from 0
        await engine.requestHistorySync()
        #expect(recorder.all().last == OuraProtocolRequests.getEvents(startTimestamp: 3501, maxEvents: 64))
        await engine.disconnect()
    }

    @Test("syncCursorDefaultsKey and lastRingUUIDDefaultsKey persist and reload across BLEEngine instances")
    func testDefaultsPersistenceRoundTrip() async {
        let suffix = UUID().uuidString
        let cursorKey = "org.openring.test.cursor.\(suffix)"
        let ringKey = "org.openring.test.ring.\(suffix)"
        defer {
            UserDefaults.standard.removeObject(forKey: cursorKey)
            UserDefaults.standard.removeObject(forKey: ringKey)
        }

        let ringUUID = UUID()
        let engine1 = BLEEngine(
            authKey: defaultKey,
            logger: DiagnosticLogger(capacity: 50),
            syncCursorDefaultsKey: cursorKey,
            lastRingUUIDDefaultsKey: ringKey
        )
        await engine1.setLastSyncedTimestamp(123_456)
        await engine1.saveLastRingUUID(ringUUID)

        // Reload in a fresh BLEEngine instance pointing at the same UserDefaults keys
        let engine2 = BLEEngine(
            authKey: defaultKey,
            logger: DiagnosticLogger(capacity: 50),
            syncCursorDefaultsKey: cursorKey,
            lastRingUUIDDefaultsKey: ringKey
        )
        #expect(await engine2.lastSyncedTimestamp() == 123_456)
        #expect(await engine2.currentSyncStatus().lastSyncedRingTimestamp == 123_456)
        #expect(await engine2.lastConnectedRingUUID() == ringUUID)
    }

    @Test("GATT discovery and notify errors exit discoveringServices/authenticating into .error")
    func testGATTErrorExitsDiscoveringServices() async {
        let logger = DiagnosticLogger(capacity: 50)
        let engine = BLEEngine(authKey: defaultKey, logger: logger)

        // While discoveringServices, a GATT error must exit to .error instead of stalling
        await engine.enterDiscoveringServicesForTesting()
        #expect(await engine.state == .discoveringServices)
        await engine.handleGATTError(context: "didDiscoverServices", error: CBError(.unknown))
        if case .error(let msg) = await engine.state {
            #expect(msg.contains("didDiscoverServices"))
        } else {
            Issue.record("Expected .error state after didDiscoverServices failure")
        }

        // While disconnected, GATT error logs without clobbering .disconnected
        await engine.disconnect()
        #expect(await engine.state == .disconnected)
        await engine.handleGATTError(context: "didUpdateNotificationState(98ed0003)", error: CBError(.unknown))
        #expect(await engine.state == .disconnected)

        try? await Task.sleep(nanoseconds: 50_000_000)
        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.level == .error && $0.message.contains("didDiscoverServices") })
        #expect(bleLogs.contains { $0.level == .error && $0.message.contains("didUpdateNotificationState(98ed0003)") })
    }

    @Test("Ordered FIFO RX pump serializes fragmented MTU chunks and resets in exact arrival order")
    func testFIFOOrderedNotificationQueueAndReset() async throws {
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))

        let eventsTask = Task<[RingEvent], Never> {
            var collected: [RingEvent] = []
            for await event in engine.events {
                collected.append(event)
                if collected.count == 2 {
                    break
                }
            }
            return collected
        }

        // Packet 1 (HRV, ts=1000, HR=54, rMSSD=62) split across 3 tiny chunks
        let pkt1 = Packet(tag: 0x5D, payload: Data([0xE8, 0x03, 0x00, 0x00, 54, 62])).encode()
        let partialOrphan = Data([0x5D, 0x10, 0x01, 0x02]) // truncated 16B frame that must be cleared by reset
        // Packet 2 (HRV, ts=2000, HR=51, rMSSD=70) arriving after reset
        let pkt2 = Packet(tag: 0x5D, payload: Data([0xD0, 0x07, 0x00, 0x00, 51, 70])).encode()

        // Enqueue all actions synchronously (mirroring CoreBluetooth's serial centralQueue)
        engine.enqueueIncomingNotification(Data(pkt1[0..<2]))
        engine.enqueueIncomingNotification(Data(pkt1[2..<5]))
        engine.enqueueIncomingNotification(Data(pkt1[5..<pkt1.count]))
        engine.enqueueIncomingNotification(partialOrphan)
        engine.enqueueReassemblyReset()
        engine.enqueueIncomingNotification(Data(pkt2[0..<3]))
        engine.enqueueIncomingNotification(Data(pkt2[3..<pkt2.count]))

        await engine.flushIncomingQueueForTesting()

        let received = await eventsTask.value
        #expect(received.count == 2)
        #expect(received[0].timestampDeciseconds == 1000)
        #expect(received[1].timestampDeciseconds == 2000)
        if case .hrv(let samples1) = received[0].payload {
            #expect(samples1 == [HRVSample(averageHeartRateBpm: 54, averageRmssdMs: 62)])
        } else {
            Issue.record("Expected first .hrv event")
        }
        if case .hrv(let samples2) = received[1].payload {
            #expect(samples2 == [HRVSample(averageHeartRateBpm: 51, averageRmssdMs: 70)])
        } else {
            Issue.record("Expected second .hrv event after reset")
        }
    }

    @Test("HistorySyncStatus progressFraction and progressPercent track multi-page 0x11 drain (nil -> 0% -> 50% -> 100%)")
    func testHistorySyncProgressPercentage() async {
        let recorder = WriteRecorder()
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engine.setTestWriteHandler { recorder.record($0) }
        await engine.setPaginationIdleTimeoutForTesting(nanoseconds: 5_000_000_000)

        let statusesTask = Task<[HistorySyncStatus], Never> {
            var collected: [HistorySyncStatus] = []
            for await status in engine.syncStatuses {
                collected.append(status)
                if collected.count == 4 {
                    break
                }
            }
            return collected
        }

        // Start sync: before first 0x11 -> progressFraction == nil, progressPercent == nil
        await engine.requestHistorySync(startTimestamp: 0, maxEventsPerPage: 2, maxPages: 8)

        // Page 1: bytesLeft = 1000 (initial baseline) -> 0.0 / 0%
        let ev1 = Packet(tag: 0x5D, payload: Data([0xE8, 0x03, 0x00, 0x00, 55, 60])) // ts = 1000
        let page1 = Packet(tag: 0x11, payload: Data([1, 0x00, 0xE8, 0x03, 0x00, 0x00]))
        await engine.handleIncomingNotification(data: ev1.encode() + page1.encode())

        // Page 2: bytesLeft = 500 -> 0.5 / 50%
        let ev2 = Packet(tag: 0x5D, payload: Data([0xD0, 0x07, 0x00, 0x00, 54, 62])) // ts = 2000
        let page2 = Packet(tag: 0x11, payload: Data([1, 0x00, 0xF4, 0x01, 0x00, 0x00]))
        await engine.handleIncomingNotification(data: ev2.encode() + page2.encode())

        // Page 3: bytesLeft = 0 -> 1.0 / 100%
        let ev3 = Packet(tag: 0x5D, payload: Data([0xB8, 0x0B, 0x00, 0x00, 53, 64])) // ts = 3000
        let page3 = Packet(tag: 0x11, payload: Data([1, 0x00, 0x00, 0x00, 0x00, 0x00]))
        await engine.handleIncomingNotification(data: ev3.encode() + page3.encode())

        let statuses = await statusesTask.value
        #expect(statuses.count == 4)

        #expect(statuses[0].isSyncing == true)
        #expect(statuses[0].progressFraction == nil)
        #expect(statuses[0].progressPercent == nil)

        #expect(statuses[1].isSyncing == true)
        #expect(statuses[1].progressFraction == 0.0)
        #expect(statuses[1].progressPercent == 0)

        #expect(statuses[2].isSyncing == true)
        #expect(statuses[2].progressFraction == 0.5)
        #expect(statuses[2].progressPercent == 50)

        #expect(statuses[3].isSyncing == false)
        #expect(statuses[3].progressFraction == 1.0)
        #expect(statuses[3].progressPercent == 100)
    }

    @Test("syncDataAndTelemetry sends battery (0x0C) spaced cleanly before history sync (0x10)")
    func testSyncDataAndTelemetrySpacing() async {
        let recorder = WriteRecorder()
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        await engine.setTestWriteHandler { recorder.record($0) }
        await engine.setPaginationIdleTimeoutForTesting(nanoseconds: 5_000_000_000)

        await engine.syncDataAndTelemetry(startTimestamp: 0, includeFirmware: false)

        let writes = recorder.all()
        #expect(writes.count == 2)
        #expect(writes[0] == OuraProtocolRequests.battery())
        #expect(writes[1] == OuraProtocolRequests.getEvents(startTimestamp: 0, maxEvents: 64))
        #expect(await engine.currentSyncStatus().isSyncing == true)

        // Duplicate call while active is ignored
        await engine.syncDataAndTelemetry(startTimestamp: 0, includeFirmware: true)
        #expect(recorder.all().count == 2)

        await engine.disconnect()
    }

    @Test("autoSyncOnConnect fires 0x0C, 0x08, and 0x10 after auth 0x00 and cancels cleanly on disconnect")
    func testAutoSyncOnConnectAndDisconnectCancellation() async {
        // Case 1: auth 0x00 with autoSyncOnConnect: true -> sends 0x12, then 0x0C, 0x08, 0x10
        let recorder = WriteRecorder()
        let engine = BLEEngine(
            authKey: defaultKey,
            logger: DiagnosticLogger(capacity: 50),
            autoSyncOnConnect: true
        )
        await engine.setTestWriteHandler { recorder.record($0) }
        await engine.setPaginationIdleTimeoutForTesting(nanoseconds: 5_000_000_000)

        let authSuccess = Packet(tag: 0x2F, payload: Data([0x2E, 0x00]))
        await engine.handleIncomingNotification(data: authSuccess.encode())
        #expect(await engine.state == .connected(authenticated: true))
        #expect(recorder.all().count == 1) // 0x12 clock sync immediately

        // Wait for 250ms delay + 150ms battery spacing + 150ms firmware spacing (+ margin)
        try? await Task.sleep(for: .milliseconds(750))

        let writes = recorder.all()
        #expect(writes.count == 4)
        #expect(writes[0].first == 0x12)
        #expect(writes[1] == OuraProtocolRequests.battery())
        #expect(writes[2] == OuraProtocolRequests.firmware())
        #expect(writes[3] == OuraProtocolRequests.getEvents(startTimestamp: 0, maxEvents: 64))

        await engine.disconnect()

        // Case 2: disconnect before 250ms delay elapses -> autoSyncTask is cancelled (no 0x0C/0x08/0x10 sent)
        let cancelRecorder = WriteRecorder()
        let cancelEngine = BLEEngine(
            authKey: defaultKey,
            logger: DiagnosticLogger(capacity: 50),
            autoSyncOnConnect: true
        )
        await cancelEngine.setTestWriteHandler { cancelRecorder.record($0) }

        await cancelEngine.handleIncomingNotification(data: authSuccess.encode())
        #expect(cancelRecorder.all().count == 1) // only 0x12
        await cancelEngine.disconnect()

        try? await Task.sleep(for: .milliseconds(450))
        #expect(cancelRecorder.all().count == 1)
    }

    @Test("0x0D charging byte emits chargingStates (0x01/0x02 -> true, 0x00 -> false) and disconnect resets isRingCharging to false")
    func testRingChargingStateAndDisconnectReset() async {
        let engine = BLEEngine(authKey: defaultKey, logger: DiagnosticLogger(capacity: 50))
        #expect(await engine.isRingCharging == false)

        let streamTask = Task<[Bool], Never> {
            var collected: [Bool] = []
            for await charging in engine.chargingStates {
                collected.append(charging)
                if collected.count == 5 {
                    break
                }
            }
            return collected
        }

        // 1. 0x0D chargingByte = 0x01 (charging) -> true
        await engine.handleIncomingNotification(data: Packet(tag: 0x0D, payload: Data([85, 0x01])).encode())
        #expect(await engine.isRingCharging == true)

        // 2. 0x0D chargingByte = 0x00 (discharging) -> false
        await engine.handleIncomingNotification(data: Packet(tag: 0x0D, payload: Data([84, 0x00])).encode())
        #expect(await engine.isRingCharging == false)

        // 3. 0x0D chargingByte = 0x02 (charged on dock) -> true
        await engine.handleIncomingNotification(data: Packet(tag: 0x0D, payload: Data([100, 0x02])).encode())
        #expect(await engine.isRingCharging == true)

        // 4. disconnect() resets isRingCharging -> false
        await engine.disconnect()
        #expect(await engine.isRingCharging == false)

        // 5. Re-enter charging then handleDisconnected resets -> false
        await engine.handleIncomingNotification(data: Packet(tag: 0x0D, payload: Data([90, 0x01])).encode())
        #expect(await engine.isRingCharging == true)
        await engine.handleDisconnected(error: CBError(.connectionTimeout))
        #expect(await engine.isRingCharging == false)

        let events = await streamTask.value
        #expect(events == [true, false, true, false, true])
    }

    @Test("Workout HR (0x22) diagnostic probe requires connected + authenticated ring")
    func testWorkoutFeatureModeProbeRequiresAuth() async {
        let engine = BLEEngine(logger: DiagnosticLogger(capacity: 50))

        // 1. Disconnected -> throws .notConnected
        await #expect(throws: BLEEngineError.notConnected) {
            _ = try await engine.runWorkoutFeatureModeProbe(listenSeconds: 0.1)
        }

        // 2. Write-capable but not yet authenticated -> throws .notAuthenticated
        await engine.setTestWriteHandler { _ in }
        await #expect(throws: BLEEngineError.notAuthenticated) {
            _ = try await engine.runWorkoutFeatureModeProbe(listenSeconds: 0.1)
        }
    }

    @Test("Workout HR (0x22) diagnostic probe v2 tests candidates sequentially, ignores 0x61 rejection logs, stops on Cand 3 activation, polls maxEvents=32 without advancing cursor, and restores baseline modes")
    func testWorkoutFeatureModeProbeFullFlowCursorIsolationAndTeardown() async throws {
        // Verify 0x06 SetRealtimeMeasurements wire framing
        #expect(OuraProtocolRequests.setRealtimeMeasurements(enabled: true) == Data([0x06, 0x04, 0x01, 0x00, 0x00, 0x00]))
        #expect(OuraProtocolRequests.setRealtimeMeasurements(enabled: false) == Data([0x06, 0x04, 0x00, 0x00, 0x00, 0x00]))

        let engine = BLEEngine(logger: DiagnosticLogger(capacity: 200))
        await engine.setProbeStepDelayScaleForTesting(0.01)

        final class ProbeRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var writes: [Data] = []
            var exerciseMode: UInt8 = OuraFeatureMode.off.rawValue
            var daytimeMode: UInt8 = OuraFeatureMode.automatic.rawValue

            func record(_ data: Data) {
                lock.lock()
                writes.append(data)
                lock.unlock()
            }

            func allWrites() -> [Data] {
                lock.lock()
                defer { lock.unlock() }
                return writes
            }
        }

        let recorder = ProbeRecorder()
        await engine.setTestWriteHandler { data in
            recorder.record(data)
            guard let pkt = Packet.parse(from: data) else { return }

            if pkt.tag == 0x2F, pkt.extendedTag == 0x20, pkt.payload.count >= 2 {
                let fid = pkt.payload[pkt.payload.startIndex + 1]
                let mode: UInt8 = (fid == OuraFeatureId.exerciseHR.rawValue) ? recorder.exerciseMode : recorder.daytimeMode
                let stateByte: UInt8 = (fid == OuraFeatureId.daytimeHR.rawValue) ? 0x01 : (mode == 0x00 ? 0x00 : 0x01)
                let reply = Packet(tag: 0x2F, payload: Data([0x21, fid, mode, 0x00, stateByte, 0x00])).encode()
                Task { await engine.handleIncomingNotification(data: reply) }
            } else if pkt.tag == 0x2F, pkt.extendedTag == 0x22, pkt.payload.count >= 3 {
                let fid = pkt.payload[pkt.payload.startIndex + 1]
                let mode = pkt.payload[pkt.payload.startIndex + 2]
                if fid == OuraFeatureId.exerciseHR.rawValue {
                    // Simulate fw 2.10.4 rejecting Exercise HR mode changes with 2f/23 status=0x01 + 0x61 "EHR_NOK_MC"
                    let ack = Packet(tag: 0x2F, payload: Data([0x23, fid, mode == 0x00 ? 0x20 : 0x01])).encode()
                    var debugPayload = Data([0x10, 0x00, 0x00, 0x00])
                    debugPayload.append(contentsOf: "EHR_NOK_MC".utf8)
                    let dbg = Packet(tag: 0x61, payload: debugPayload).encode()
                    Task { await engine.handleIncomingNotification(data: ack + dbg) }
                } else if fid == OuraFeatureId.daytimeHR.rawValue {
                    // Simulate Daytime HR accepting .requested (0x02) and restoring .automatic (0x01)
                    recorder.daytimeMode = mode
                    let ack = Packet(tag: 0x2F, payload: Data([0x23, fid, 0x00])).encode()
                    Task { await engine.handleIncomingNotification(data: ack) }
                }
            } else if pkt.tag == 0x10 {
                // Reply with a higher-timestamp 0x80 event + 0x11 summary; probe MUST NOT advance lastSyncedRingTimestamp!
                var ibiPayload = Data([0x3F, 0x42, 0x0F, 0x00]) // ts = 999,999 > 123,456
                ibiPayload.append(contentsOf: [0x6A, 0x0E, 0x67, 0x0D])
                let evtPacket = Packet(tag: 0x80, payload: ibiPayload).encode()
                let summaryPacket = Packet(tag: 0x11, payload: Data([1, 0, 0, 0, 0, 0])).encode()
                Task {
                    await engine.handleIncomingNotification(data: evtPacket + summaryPacket)
                }
            }
        }

        // Authenticate & populate telemetry + saved cursor + active pagination
        await engine.handleIncomingNotification(data: Packet(tag: 0x2F, payload: Data([0x2E, 0x00])).encode())
        await engine.handleIncomingNotification(data: Packet(tag: 0x0D, payload: Data([82, 0x00])).encode())
        await engine.handleIncomingNotification(data: Packet(tag: 0x09, payload: Data([1, 18, 1, 2, 10, 4, 1, 0, 3, 5, 0, 4, 0, 0, 0, 0, 0, 0])).encode())
        await engine.setLastSyncedTimestamp(123_456)
        await engine.requestHistorySync()

        // Short listenSeconds (0.3s) stays fast and runs 1 end-of-listen poll + 1 post-teardown poll
        let result = try await engine.runWorkoutFeatureModeProbe(listenSeconds: 0.3)

        #expect(result.firmwareVersion == "2.10.4")
        #expect(result.batteryPercentage == 82)
        #expect(result.polledPacketCount >= 4) // 2 from end-of-listen poll + 2 from post-teardown poll
        #expect(result.reportText.contains("OpenRing Workout HR (0x22) Diagnostic Probe v2"))
        #expect(result.reportText.contains("Activated Candidate: Cand 3: SetFeatureModeExt(daytimeHR=0x02, requested=0x02)"))
        #expect(result.reportText.contains("ascii=\"EHR_NOK_MC\""))
        #expect(result.reportText.contains("medianBpm=71"))
        #expect(result.reportText.contains("[POST_TEARDOWN_POLL]"))
        #expect(result.reportText.contains("Sync Cursor Preserved: 123456 -> 123456 (unchanged=true)"))
        #expect(result.reportText.contains("green LED"))

        // Sync cursor strictly untouched despite 0x80 packet with ts=999,999; post-teardown poll advanced probe-local cursor to 1_000_000
        #expect(await engine.lastSyncedTimestamp() == 123_456)

        // Verified Cand 1, Cand 2, Cand 3 ran; Cand 4 & Cand 5 skipped; maxEvents=32 poll + post-teardown poll sent; both features restored
        let writes = recorder.allWrites()
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .requested)))
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .automatic)))
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.daytimeHR, mode: .requested)))
        #expect(!writes.contains(OuraProtocolRequests.setFeatureModeExtended(.daytimeHR, mode: .requestedSubscription)))
        #expect(!writes.contains(OuraProtocolRequests.setRealtimeMeasurements(enabled: true)))
        #expect(writes.contains(OuraProtocolRequests.getEvents(startTimestamp: 123_456, maxEvents: 32)))
        #expect(writes.contains(OuraProtocolRequests.getEvents(startTimestamp: 1_000_000, maxEvents: 32)))
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .off)))
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.daytimeHR, mode: .automatic)))
        #expect(recorder.daytimeMode == OuraFeatureMode.automatic.rawValue)
    }

    @Test("Workout HR (0x22) 45s probe polls at 15s/30s/45s + post-teardown advancing probe-local cursor only, and formats 0x43/0x45/0x73/0x80 hints")
    func testWorkoutFeatureModeProbe45sPeriodicPollingAndHints() async throws {
        let engine = BLEEngine(logger: DiagnosticLogger(capacity: 200))
        await engine.setProbeStepDelayScaleForTesting(0.002)

        final class PeriodicPollMock: @unchecked Sendable {
            private let lock = NSLock()
            var pollStartTimestamps: [UInt32] = []
            var exerciseMode: UInt8 = OuraFeatureMode.off.rawValue

            func nextPoll(startTs: UInt32) -> Int {
                lock.lock()
                defer { lock.unlock() }
                pollStartTimestamps.append(startTs)
                return pollStartTimestamps.count
            }

            func allStarts() -> [UInt32] {
                lock.lock()
                defer { lock.unlock() }
                return pollStartTimestamps
            }
        }

        let mock = PeriodicPollMock()
        await engine.setTestWriteHandler { data in
            guard let pkt = Packet.parse(from: data) else { return }
            if pkt.tag == 0x2F, pkt.extendedTag == 0x20, pkt.payload.count >= 2 {
                let fid = pkt.payload[pkt.payload.startIndex + 1]
                let mode = (fid == OuraFeatureId.exerciseHR.rawValue) ? mock.exerciseMode : OuraFeatureMode.automatic.rawValue
                let reply = Packet(tag: 0x2F, payload: Data([0x21, fid, mode, 0x00, mode == 0x02 ? 0x01 : 0x00, 0x00])).encode()
                Task { await engine.handleIncomingNotification(data: reply) }
            } else if pkt.tag == 0x2F, pkt.extendedTag == 0x22, pkt.payload.count >= 3 {
                let fid = pkt.payload[pkt.payload.startIndex + 1]
                let mode = pkt.payload[pkt.payload.startIndex + 2]
                if fid == OuraFeatureId.exerciseHR.rawValue {
                    mock.exerciseMode = mode
                }
                let ack = Packet(tag: 0x2F, payload: Data([0x23, fid, 0x00])).encode()
                Task { await engine.handleIncomingNotification(data: ack) }
            } else if pkt.tag == 0x10, pkt.payload.count >= 4 {
                let startTs = pkt.payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
                let callIdx = mock.nextPoll(startTs: startTs)
                let newTs = UInt32(200_000 + callIdx * 100)
                var tsBytes = Data()
                var le = newTs.littleEndian
                withUnsafeBytes(of: &le) { tsBytes.append(contentsOf: $0) }

                let replyPacket: Data
                switch callIdx {
                case 1:
                    // 0x43 ASCII debug log ("hr enable")
                    replyPacket = Packet(tag: 0x43, payload: tsBytes + Data("hr enable".utf8)).encode()
                case 2:
                    // 0x45 ASCII debug log ("PPG_cont;25")
                    replyPacket = Packet(tag: 0x45, payload: tsBytes + Data("PPG_cont;25".utf8)).encode()
                case 3:
                    // 0x73 ehr_trace_event: seq=7, 4 records (8 bytes)
                    replyPacket = Packet(tag: 0x73, payload: tsBytes + Data([7, 1, 2, 3, 4, 5, 6, 7, 8])).encode()
                default:
                    // Post-teardown 0x80 green_ibi_quality
                    replyPacket = Packet(tag: 0x80, payload: tsBytes + Data([0x6A, 0x0E, 0x67, 0x0D])).encode()
                }
                let summary = Packet(tag: 0x11, payload: Data([1, 0, 0, 0, 0, 0])).encode()
                Task { await engine.handleIncomingNotification(data: replyPacket + summary) }
            }
        }

        await engine.handleIncomingNotification(data: Packet(tag: 0x2F, payload: Data([0x2E, 0x00])).encode())
        await engine.setLastSyncedTimestamp(100_000)

        let result = try await engine.runWorkoutFeatureModeProbe(listenSeconds: 45.0)

        // 3 periodic polls at 15s, 30s, 45s + 1 POST_TEARDOWN_POLL = 4 total polls, advancing probe-local cursor only
        #expect(mock.allStarts() == [100_000, 200_101, 200_201, 200_301])
        #expect(await engine.lastSyncedTimestamp() == 100_000) // persisted cursor NEVER mutated
        #expect(result.polledPacketCount == 8) // 4 polls x (1 event + 1 0x11 summary)
        #expect(result.reportText.contains("ascii=\"hr enable\""))
        #expect(result.reportText.contains("ascii=\"PPG_cont;25\""))
        #expect(result.reportText.contains("event=ehr_trace_event"))
        #expect(result.reportText.contains("seq=7, records=4"))
        #expect(result.reportText.contains("medianBpm=71"))
        #expect(result.reportText.contains("[POST_TEARDOWN_POLL]"))
    }

    @Test("Workout HR (0x22) probe v2 falls through to Cand 5 (0x06 realtime) and guarantees full teardown on cancellation")
    func testWorkoutFeatureModeProbeAllFiveCandidatesAndCancelTeardown() async throws {
        let engine = BLEEngine(logger: DiagnosticLogger(capacity: 200))
        await engine.setProbeStepDelayScaleForTesting(0.01)

        final class WriteCapture: @unchecked Sendable {
            private let lock = NSLock()
            var writes: [Data] = []
            func append(_ d: Data) {
                lock.lock()
                writes.append(d)
                lock.unlock()
            }
            func all() -> [Data] {
                lock.lock()
                defer { lock.unlock() }
                return writes
            }
        }

        let capture = WriteCapture()
        await engine.setTestWriteHandler { data in
            capture.append(data)
            guard let pkt = Packet.parse(from: data) else { return }
            if pkt.tag == 0x06 {
                let ack = Packet(tag: 0x07, payload: Data([0x00])).encode()
                Task { await engine.handleIncomingNotification(data: ack) }
            }
        }
        await engine.handleIncomingNotification(data: Packet(tag: 0x2F, payload: Data([0x2E, 0x00])).encode())
        await engine.setLastSyncedTimestamp(55_000)

        let probeTask = Task {
            try await engine.runWorkoutFeatureModeProbe(listenSeconds: 20.0)
        }

        // Wait until all 5 candidates (through 0x06) have been sent, then cancel mid-listen
        try? await Task.sleep(nanoseconds: 140_000_000)
        probeTask.cancel()

        do {
            _ = try await probeTask.value
            Issue.record("Expected CancellationError when probe task is cancelled")
        } catch is CancellationError {
            // Expected
        }

        let writes = capture.all()
        // All 5 activation candidates executed
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .requested)))
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .automatic)))
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.daytimeHR, mode: .requested)))
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.daytimeHR, mode: .requestedSubscription)))
        #expect(writes.contains(OuraProtocolRequests.setRealtimeMeasurements(enabled: true)))
        // Full guaranteed teardown transmitted even on cancellation!
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .off)))
        #expect(writes.contains(OuraProtocolRequests.setFeatureModeExtended(.daytimeHR, mode: .automatic)))
        #expect(writes.contains(OuraProtocolRequests.setRealtimeMeasurements(enabled: false)))
        #expect(await engine.lastSyncedTimestamp() == 55_000)
    }

    @Test("Live Workout HR stream (0x22/0x73) enforces 0x10 mutual exclusion, preserves sync cursor, streams motion-filtered HR, auto-rearms on reconnect, and turns LED off on stop")
    func testWorkoutHRStreamLifecycleMutualExclusionReconnectAndTeardown() async throws {
        let engine = BLEEngine(logger: DiagnosticLogger(capacity: 200), autoSyncOnConnect: true)
        await engine.setWorkoutStreamTimingForTesting(
            pollIntervalNanos: 25_000_000,
            ackTimeoutNanos: 200_000_000,
            reconnectBackoffSeconds: [0.02, 0.04]
        )

        final class WorkoutRingResponder: @unchecked Sendable {
            private let lock = NSLock()
            var writes: [Data] = []
            var pollCount: Int = 0
            var reconnectAttempts: Int = 0

            func recordWrite(_ d: Data) -> Int {
                lock.lock()
                defer { lock.unlock() }
                writes.append(d)
                return writes.count
            }

            func nextPollIndex() -> Int {
                lock.lock()
                defer { lock.unlock() }
                pollCount += 1
                return pollCount
            }

            func recordReconnect() {
                lock.lock()
                reconnectAttempts += 1
                lock.unlock()
            }

            func snapshot() -> (writes: [Data], reconnects: Int) {
                lock.lock()
                defer { lock.unlock() }
                return (writes, reconnectAttempts)
            }
        }

        let ring = WorkoutRingResponder()
        let ringUUID = UUID()
        await engine.saveLastRingUUID(ringUUID)
        await engine.handleCentralStateChange(cbState: .poweredOn, authStatus: .allowedAlways)

        await engine.setTestConnectHandler { _ in
            ring.recordReconnect()
            return true
        }
        await engine.setTestWriteHandler { data in
            _ = ring.recordWrite(data)
            guard let pkt = Packet.parse(from: data) else { return }

            if pkt.tag == 0x2F, pkt.extendedTag == 0x22, pkt.payload.count >= 3 {
                let fid = pkt.payload[pkt.payload.startIndex + 1]
                let ack = Packet(tag: 0x2F, payload: Data([0x23, fid, 0x00])).encode()
                Task { await engine.handleIncomingNotification(data: ack) }
            } else if pkt.tag == 0x10 {
                let idx = ring.nextPollIndex()
                if idx == 1 {
                    // Real captured 0x73 PPG frame -> 76 bpm
                    let ppg1 = Packet(tag: 0x73, payload: Data([
                        0x2B, 0x4D, 0x58, 0x00, 0x16, 0x00,
                        0x4C, 0x4C, 0x0C, 0xCA, 0xCA, 0x04, 0x3A, 0x3A, 0x03, 0x7B, 0x7B, 0x01
                    ])).encode()
                    let summary = Packet(tag: 0x11, payload: Data([1, 0, 0, 0, 0, 0])).encode()
                    Task { await engine.handleIncomingNotification(data: ppg1 + summary) }
                } else if idx == 2 {
                    // Real captured 0x73 PPG + ACM motion pair (PPG arrives BEFORE ACM -> BLEEngine must feed ACM first!)
                    let ppg2 = Packet(tag: 0x73, payload: Data([
                        0xA5, 0x4D, 0x58, 0x00, 0x1A, 0x00,
                        0x3A, 0x37, 0x0B, 0x49, 0x46, 0x08, 0xC7, 0xC7, 0x04, 0x7B, 0x7B, 0x03
                    ])).encode()
                    let acm2 = Packet(tag: 0x73, payload: Data([
                        0xA7, 0x4D, 0x58, 0x00, 0x1C, 0x01,
                        0x34, 0x34, 0x3C, 0x54, 0x60, 0x23, 0x43, 0x43, 0x1A, 0x6C, 0x80, 0x15
                    ])).encode()
                    let summary = Packet(tag: 0x11, payload: Data([2, 0, 0, 0, 0, 0])).encode()
                    Task { await engine.handleIncomingNotification(data: ppg2 + acm2 + summary) }
                } else if idx == 3 {
                    // 0x80 green IBI fallback (~71 bpm)
                    let ibi = Packet(tag: 0x80, payload: Data([
                        0xF0, 0x4D, 0x58, 0x00, 0x6A, 0x0E, 0x67, 0x0D
                    ])).encode()
                    let summary = Packet(tag: 0x11, payload: Data([1, 0, 0, 0, 0, 0])).encode()
                    Task { await engine.handleIncomingNotification(data: ibi + summary) }
                }
            }
        }

        // Authenticate and set persisted cursor = 500_000
        await engine.handleIncomingNotification(data: Packet(tag: 0x2F, payload: Data([0x2E, 0x00])).encode())
        await engine.setLastSyncedTimestamp(500_000)

        let sampleCollector = Task<[LiveHeartRateSample], Never> {
            var collected: [LiveHeartRateSample] = []
            for await sample in engine.liveHeartRateSamples {
                collected.append(sample)
                if collected.count >= 3 { break }
            }
            return collected
        }

        // Start live workout stream -> sends 2f 03 22 03 02 and streams 3 live samples
        try await engine.startWorkoutHRStream()
        #expect(await engine.workoutStreamState == .streaming)

        // Manual history sync MUST be suppressed while workout stream is active
        await engine.requestHistorySync()
        await engine.syncDataAndTelemetry()
        #expect(await engine.currentSyncStatus().isSyncing == false)

        let samples = await sampleCollector.value
        #expect(samples.count == 3)
        #expect(samples[0].bpm == 76 && samples[0].source == .exerciseHRTrace0x73)
        #expect((70...73).contains(samples[1].bpm) && samples[1].source == .exerciseHRTrace0x73)
        #expect(samples[2].bpm == 71 && samples[2].source == .greenIBI0x80)
        // Persisted sync cursor strictly preserved!
        #expect(await engine.lastSyncedTimestamp() == 500_000)

        // Simulate mid-workout disconnect -> enters .reconnecting, auto-reconnects, re-arms Exercise HR on re-auth without bulk autoSync!
        await engine.handleDisconnected(error: CBError(.connectionTimeout))
        #expect(await engine.workoutStreamState == .reconnecting)
        try? await Task.sleep(nanoseconds: 60_000_000)
        #expect(ring.snapshot().reconnects >= 1)

        // Simulate re-authentication completing -> re-arms 2f 03 22 03 02 and returns to .streaming
        await engine.handleIncomingNotification(data: Packet(tag: 0x2F, payload: Data([0x2E, 0x00])).encode())
        try? await Task.sleep(nanoseconds: 350_000_000)
        #expect(await engine.workoutStreamState == .streaming)
        #expect(await engine.currentSyncStatus().isSyncing == false)

        // Stop workout stream -> turns green LED off (2f 03 22 03 00) and resets to .idle
        await engine.stopWorkoutHRStream()
        #expect(await engine.workoutStreamState == .idle)
        // Idempotent second stop + defensive LED-off helper
        await engine.stopWorkoutHRStream()
        await engine.ensureExerciseHRStopped()
        #expect(await engine.workoutStreamState == .idle)

        let allWrites = ring.snapshot().writes
        let activateCount = allWrites.filter { $0 == OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .requested) }.count
        let stopCount = allWrites.filter { $0 == OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .off) }.count
        #expect(activateCount >= 2) // initial start + reconnect re-arm
        #expect(stopCount >= 2)     // stopWorkoutHRStream + ensureExerciseHRStopped
        #expect(await engine.lastSyncedTimestamp() == 500_000)
    }

    @Test("v0.9 queryFeatureStatus, queryAllFeatureStatuses (skipping timeouts), setFeatureMode (with read-back & rejection), and disconnect cleanup")
    func testRingFeatureQueryAndSetModeAPIs() async throws {
        let engine = BLEEngine(logger: DiagnosticLogger(capacity: 100))
        await engine.setFeatureQueryTimingForTesting(timeoutNanos: 80_000_000, spacingNanos: 5_000_000)

        // 1. Disconnected -> throws .notConnected
        await #expect(throws: BLEEngineError.notConnected) {
            _ = try await engine.queryFeatureStatus(.spo2)
        }

        // 2. Write-ready but unauthenticated -> throws .notAuthenticated
        await engine.setTestWriteHandler { _ in }
        await #expect(throws: BLEEngineError.notAuthenticated) {
            _ = try await engine.queryAllFeatureStatuses()
        }

        // Wire simulated ring responder: supports daytimeHR, exerciseHR, spo2, realSteps; times out on cvaPPGSampler (0x0D); rejects realSteps=0x03
        final class FeatureMockState: @unchecked Sendable {
            private let lock = NSLock()
            var modes: [UInt8: UInt8] = [
                OuraFeatureId.daytimeHR.rawValue: OuraFeatureMode.automatic.rawValue,
                OuraFeatureId.exerciseHR.rawValue: OuraFeatureMode.off.rawValue,
                OuraFeatureId.spo2.rawValue: OuraFeatureMode.off.rawValue,
                OuraFeatureId.realSteps.rawValue: OuraFeatureMode.automatic.rawValue
            ]
            func mode(for fid: UInt8) -> UInt8? {
                lock.lock()
                defer { lock.unlock() }
                return modes[fid]
            }
            func setMode(_ mode: UInt8, for fid: UInt8) {
                lock.lock()
                modes[fid] = mode
                lock.unlock()
            }
        }
        let featureState = FeatureMockState()
        await engine.setTestWriteHandler { data in
            guard let pkt = Packet.parse(from: data), pkt.tag == 0x2F, let ext = pkt.extendedTag else { return }
            let b = Array(pkt.payload)
            if ext == 0x20, b.count >= 2 {
                let fid = b[1]
                // Intentionally ignore cvaPPGSampler (0x0D) to simulate older firmware timeout
                guard let mode = featureState.mode(for: fid) else { return }
                let activeState: UInt8 = mode == 0x00 ? 0x00 : 0x01
                let reply = Packet(tag: 0x2F, payload: Data([0x21, fid, mode, 0x01, activeState, 0x00])).encode()
                Task { await engine.handleIncomingNotification(data: reply) }
            } else if ext == 0x22, b.count >= 3 {
                let fid = b[1]
                let newMode = b[2]
                if fid == OuraFeatureId.realSteps.rawValue && newMode == OuraFeatureMode.requestedSubscription.rawValue {
                    let reject = Packet(tag: 0x2F, payload: Data([0x23, fid, 0x01])).encode()
                    Task { await engine.handleIncomingNotification(data: reject) }
                } else {
                    featureState.setMode(newMode, for: fid)
                    let ack = Packet(tag: 0x2F, payload: Data([0x23, fid, 0x00])).encode()
                    Task { await engine.handleIncomingNotification(data: ack) }
                }
            }
        }

        // Authenticate
        await engine.handleIncomingNotification(data: Packet(tag: 0x2F, payload: Data([0x2E, 0x00])).encode())
        #expect(await engine.state == .connected(authenticated: true))

        // 3. queryAllFeatureStatuses returns the 4 supported features and gracefully skips timed-out cvaPPGSampler
        let statuses = try await engine.queryAllFeatureStatuses()
        #expect(statuses.count == 4)
        #expect(statuses.map(\.feature) == [.daytimeHR, .exerciseHR, .spo2, .realSteps])
        #expect(statuses.first(where: { $0.feature == .spo2 })?.isEnabled == false)
        #expect(statuses.first(where: { $0.feature == .daytimeHR })?.mode == .automatic)

        // 4. setFeatureMode(.spo2, mode: .automatic) sends 0x2F/0x22, awaits 0x2F/0x23 status=0x00, and verifies via 0x2F/0x20 read-back
        let updatedSpo2 = try await engine.setFeatureMode(.spo2, mode: .automatic)
        #expect(updatedSpo2.feature == .spo2)
        #expect(updatedSpo2.mode == .automatic)
        #expect(updatedSpo2.isEnabled == true)
        #expect(updatedSpo2.modeDisplayName == "Automatic")

        // 5. Non-zero 0x2F/0x23 ACK throws .featureModeRejected
        await #expect(throws: BLEEngineError.featureModeRejected(.realSteps, status: 0x01)) {
            _ = try await engine.setFeatureMode(.realSteps, mode: .requestedSubscription)
        }

        // 6. Pending feature query fails cleanly with .notConnected on disconnect
        await engine.setFeatureQueryTimingForTesting(timeoutNanos: 2_000_000_000, spacingNanos: 5_000_000)
        let pendingTask = Task {
            try await engine.queryFeatureStatus(.cvaPPGSampler)
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
        await engine.disconnect()
        await #expect(throws: BLEEngineError.notConnected) {
            _ = try await pendingTask.value
        }
    }

    @Test("v1.0 willRestoreState handles connected/disconnected peripherals, bounded background sync, deadline cutoff, and cursor preservation")
    func testWillRestoreStateBackgroundSyncAndDeadline() async throws {
        let logger = DiagnosticLogger(capacity: 100)
        let engine = BLEEngine(authKey: Data(repeating: 0x33, count: 16), logger: logger, autoSyncOnConnect: true)
        await engine.setBackgroundMode(true)
        await engine.setBackgroundTimingForTesting(deadlineNanos: 3_000_000_000, maxPages: 8)

        final class SyncCapture: @unchecked Sendable {
            private let lock = NSLock()
            var writtenPackets: [Data] = []
            var completedTelemetry: [BackgroundSyncTelemetry] = []
            var connectedUUIDs: [UUID] = []

            func recordWrite(_ data: Data) {
                lock.lock(); defer { lock.unlock() }
                writtenPackets.append(data)
            }
            func recordCompletion(_ t: BackgroundSyncTelemetry) {
                lock.lock(); defer { lock.unlock() }
                completedTelemetry.append(t)
            }
            func recordConnect(_ id: UUID) {
                lock.lock(); defer { lock.unlock() }
                connectedUUIDs.append(id)
            }
            func snapshot() -> ([Data], [BackgroundSyncTelemetry], [UUID]) {
                lock.lock(); defer { lock.unlock() }
                return (writtenPackets, completedTelemetry, connectedUUIDs)
            }
        }
        let capture = SyncCapture()
        await engine.setTestWriteHandler { data in
            capture.recordWrite(data)
            if data.first == 0x10 {
                // Reply with 1 valid 0x80 event (ringTs=4200) + 0x11 completion (bytesLeft=0)
                let ts: UInt32 = 4200
                var evBody = withUnsafeBytes(of: ts.littleEndian) { Data($0) }
                evBody.append(contentsOf: [0x60, 0x05])
                let evPkt = Packet(tag: 0x80, payload: evBody).encode()
                let donePkt = Packet(tag: 0x11, payload: Data([0x01, 0x00, 0x00, 0x00, 0x00, 0x00])).encode()
                Task {
                    await engine.handleIncomingNotification(data: evPkt)
                    await engine.handleIncomingNotification(data: donePkt)
                }
            }
        }
        await engine.setTestConnectHandler { id in
            capture.recordConnect(id)
            return true
        }
        await engine.setBackgroundSyncCompletionHandler { telemetry in
            capture.recordCompletion(telemetry)
        }

        // 1. Restore connected peripheral BEFORE poweredOn -> queued until .poweredOn
        let ringUUID = UUID()
        await engine.handleWillRestoreState(descriptors: [
            RestoredPeripheralDescriptor(identifier: ringUUID, state: .connected(hasServices: true))
        ])
        #expect(await engine.lastConnectedRingUUID() == ringUUID)

        // Power on triggers restoration handoff -> simulate GATT readiness -> auth 0x2F/0x2E OK -> bounded background drain
        await engine.handleCentralStateChange(cbState: .poweredOn, authStatus: .allowedAlways)
        #expect(await engine.state == .discoveringServices)
        await engine.simulateCharacteristicReadiness(writeReady: true, notifyReady: true, isNotifying: true)
        await engine.handleIncomingNotification(data: Packet(tag: 0x2F, payload: Data([0x2E, 0x00])).encode())

        // Wait briefly for 250ms auto-sync + 150ms battery spacing + 0x10 reply
        try? await Task.sleep(nanoseconds: 650_000_000)

        let bgStats = await engine.currentBackgroundSyncTelemetry()
        #expect(bgStats.wakeCount == 1)
        #expect(bgStats.lastOutcome == "Completed")
        #expect(bgStats.lastEventsDrained == 1)
        #expect(await engine.lastSyncedTimestamp() == 4200)

        let (_, completions1, _) = capture.snapshot()
        #expect(completions1.count == 1)
        #expect(completions1.first?.lastOutcome == "Completed")

        // 2. Bounded deadline cutoff cancels an active stall cleanly and preserves incremental cursor
        await engine.setTestWriteHandler { data in
            capture.recordWrite(data)
            // Intentionally never reply to 0x10 so deadline triggers
        }
        await engine.setBackgroundTimingForTesting(deadlineNanos: 120_000_000, maxPages: 8)
        await engine.handleWillRestoreState(descriptors: [
            RestoredPeripheralDescriptor(identifier: ringUUID, state: .connecting)
        ])
        try? await Task.sleep(nanoseconds: 250_000_000)
        let deadlineStats = await engine.currentBackgroundSyncTelemetry()
        #expect(deadlineStats.wakeCount == 2)
        #expect(deadlineStats.lastOutcome == "Deadline Reached")
        #expect(await engine.lastSyncedTimestamp() == 4200)

        // 3. Restored disconnected peripheral arms pending reconnect without scanning
        await engine.setBackgroundTimingForTesting(deadlineNanos: 2_000_000_000, maxPages: 8)
        await engine.handleWillRestoreState(descriptors: [
            RestoredPeripheralDescriptor(identifier: ringUUID, state: .disconnected)
        ])
        try? await Task.sleep(nanoseconds: 50_000_000)
        let disconnectStats = await engine.currentBackgroundSyncTelemetry()
        #expect(disconnectStats.wakeCount == 3)
        #expect(disconnectStats.lastOutcome == "Pending Reconnect")
        let (_, _, connects) = capture.snapshot()
        #expect(connects.contains(ringUUID))
    }
}

private extension BLEEngine {
    func setBackgroundTimingForTesting(deadlineNanos: UInt64, maxPages: Int) {
        self.backgroundSyncDeadlineNanos = deadlineNanos
        self.backgroundMaxPages = maxPages
    }

    func setFeatureQueryTimingForTesting(timeoutNanos: UInt64, spacingNanos: UInt64) {
        self.featureQueryTimeoutNanos = timeoutNanos
        self.featureQuerySpacingNanos = spacingNanos
    }

    func setTestWriteHandler(_ handler: (@Sendable (Data) -> Void)?) {
        self.testWriteHandler = handler
    }

    func setTestConnectHandler(_ handler: (@Sendable (UUID) -> Bool)?) {
        self.testConnectHandler = handler
    }

    func setPaginationIdleTimeoutForTesting(nanoseconds: UInt64) {
        self.paginationIdleTimeoutNanos = nanoseconds
    }

    func setProvisioningTimeoutForTesting(nanoseconds: UInt64) {
        self.provisioningTimeoutNanos = nanoseconds
    }

    func setProbeStepDelayScaleForTesting(_ scale: Double) {
        self.probeStepDelayScale = scale
    }

    func setWorkoutStreamTimingForTesting(
        pollIntervalNanos: UInt64,
        ackTimeoutNanos: UInt64,
        reconnectBackoffSeconds: [Double]
    ) {
        self.workoutPollIntervalNanos = pollIntervalNanos
        self.workoutActivationAckTimeoutNanos = ackTimeoutNanos
        self.workoutReconnectBackoffSeconds = reconnectBackoffSeconds
    }
}
