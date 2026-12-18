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

    @Test("provisionAuthKey validates connection and key length, sends Packet 0x24, and updates key")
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

        // Connected write path sends 0x24 packet and updates key
        let recorder = WriteRecorder()
        await engine.setTestWriteHandler { recorder.record($0) }
        try await engine.provisionAuthKey(newKey)

        #expect(await engine.currentAuthKey() == newKey)
        #expect(recorder.all() == [OuraProtocolRequests.setAuthKey(newKey)])

        let entries = await logger.entries(subsystem: .ble)
        #expect(entries.contains { $0.message.contains("0x24") })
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

        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.message.contains("0x11") && $0.message.contains("eventsReceived=2") && $0.message.contains("bytesLeft=1000") })
        #expect(bleLogs.contains { $0.message.contains("0x11_completion") })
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
}

private extension BLEEngine {
    func setTestWriteHandler(_ handler: (@Sendable (Data) -> Void)?) {
        self.testWriteHandler = handler
    }

    func setPaginationIdleTimeoutForTesting(nanoseconds: UInt64) {
        self.paginationIdleTimeoutNanos = nanoseconds
    }
}
