import Foundation
@preconcurrency import CoreBluetooth
import OpenRingCore

/// Virtual Oura Ring BLE Peripheral simulator running on macOS / iOS.
/// Advertises GATT Service 0x98ED and simulates the challenge-response authentication
/// handshake, key provisioning (0x24), time sync (0x12), battery/firmware queries (0x0C/0x08),
/// and MTU-chunked history event buffer streaming (0x10).
public final class OuraRingMock: NSObject, CBPeripheralManagerDelegate, @unchecked Sendable {
    
    /// Default 16-byte testing AES-128 key (`0102030405060708090a0b0c0d0e0f10`).
    public static let defaultAuthKey = Data((1...16).map { UInt8($0) })
    
    /// Default simulated battery percentage reported for opcode `0x0C` → `0x0D`.
    public static let defaultBatteryPercent: UInt8 = 87
    
    /// Default simulated API version bytes (`1.18.1`) in the 18-byte `0x09` firmware response.
    public static let defaultApiVersion: [UInt8] = [1, 18, 1]
    
    /// Default simulated firmware version bytes reported for opcode `0x08` → `0x09` (`3.0.1`).
    public static let defaultFirmwareVersion: [UInt8] = [3, 0, 1]
    
    /// Default simulated bootloader version bytes (`1.0.3`) in the 18-byte `0x09` firmware response.
    public static let defaultBootloaderVersion: [UInt8] = [1, 0, 3]
    
    /// Default simulated Bluetooth stack version bytes (`5.0.4`) in the 18-byte `0x09` firmware response.
    public static let defaultBluetoothStackVersion: [UInt8] = [5, 0, 4]
    
    /// Default simulated 6-byte hardware MAC address in the 18-byte `0x09` firmware response.
    public static let defaultMacAddress: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
    
    private let lock = NSLock()
    private let bleQueue = DispatchQueue(label: "org.openring.mock.peripheral", qos: .userInitiated)
    private let generator = MockDataGenerator()
    
    private var peripheralManager: CBPeripheralManager?
    private var writeCharacteristic: CBMutableCharacteristic?
    private var notifyCharacteristic: CBMutableCharacteristic?
    
    private var _activeKey: Data
    private var _pendingChallengeNonce: Data?
    private var _isAuthenticated: Bool = false
    private var _isAdvertising: Bool = false
    private var _batteryPercent: UInt8
    private var _firmwareVersion: [UInt8]
    private var _onLog: (@Sendable (String) -> Void)?
    
    private struct MockHistoryEntry {
        let timestamp: UInt32
        let encoded: Data
    }
    
    // MTU-safe notification FIFO queue state
    private var _pendingNotificationQueue: [Data] = []
    private var _subscribedCentralMTUs: [UUID: Int] = [:]
    private var _negotiatedMTU: Int = 20
    private var _isWaitingForSubscribers: Bool = false
    
    private static func defaultFeatureModes() -> [UInt8: UInt8] {
        [
            OuraFeatureId.daytimeHR.rawValue: OuraFeatureMode.automatic.rawValue,
            OuraFeatureId.exerciseHR.rawValue: OuraFeatureMode.off.rawValue,
            OuraFeatureId.spo2.rawValue: OuraFeatureMode.off.rawValue,
            OuraFeatureId.realSteps.rawValue: OuraFeatureMode.automatic.rawValue,
            OuraFeatureId.cvaPPGSampler.rawValue: OuraFeatureMode.off.rawValue
        ]
    }

    // Paginated 0x10 history stream state
    private var _cachedHistoryEntries: [MockHistoryEntry] = []
    private var _nextHistoryIndex: Int = 0
    private var _lastPageEndTimestamp: UInt32? = nil
    private var _featureModes: [UInt8: UInt8] = OuraRingMock.defaultFeatureModes()
    private var _realtimeMeasurementsEnabled: Bool = false
    private var _workoutTraceSequence: UInt8 = 1
    private var _workoutPollStep: Int = 0
    private var _lastWorkoutTraceTimestamp: UInt32 = MockDataGenerator.defaultBaseDeciseconds + 500_000
    private static let simulatedWorkoutBpmCurve: [UInt8] = [96, 114, 132, 146, 158, 166, 162, 148, 128, 112]
    
    /// Whether the virtual peripheral is currently advertising over BLE.
    public var isAdvertising: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isAdvertising
    }
    
    /// Whether the currently subscribed central has completed the 0x2F authentication handshake.
    public var isAuthenticated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isAuthenticated
    }
    
    /// Returns the active 16-byte AES-128 authentication key.
    public var activeAuthKey: Data {
        lock.lock()
        defer { lock.unlock() }
        return _activeKey
    }
    
    /// Returns the active 16-byte AES-128 authentication key formatted as lowercase hexadecimal.
    public var activeAuthKeyHex: String {
        let key = activeAuthKey
        return key.map { String(format: "%02x", $0) }.joined()
    }
    
    /// Current negotiated ATT notification chunk size (at least 20 bytes).
    public var negotiatedMTU: Int {
        lock.lock()
        defer { lock.unlock() }
        return _negotiatedMTU
    }
    
    /// Number of queued notification chunks waiting to be sent to subscribers.
    public var pendingChunkCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _pendingNotificationQueue.count
    }
    
    /// Optional callback invoked for every diagnostic log line emitted by the mock peripheral.
    public var onLog: (@Sendable (String) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onLog
        }
        set {
            lock.lock()
            _onLog = newValue
            lock.unlock()
        }
    }
    
    /// Splits arbitrary binary data into MTU-safe notification chunks of size `max(20, mtu)`.
    public static func chunkData(_ data: Data, mtu: Int) -> [Data] {
        guard !data.isEmpty else { return [] }
        let chunkSize = max(20, mtu)
        var chunks: [Data] = []
        chunks.reserveCapacity((data.count + chunkSize - 1) / chunkSize)
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = min(offset + chunkSize, data.endIndex)
            chunks.append(Data(data[offset..<end]))
            offset = end
        }
        return chunks
    }
    
    public init(
        authKey: Data? = nil,
        batteryPercent: UInt8 = OuraRingMock.defaultBatteryPercent,
        firmwareVersion: [UInt8] = OuraRingMock.defaultFirmwareVersion
    ) {
        if let key = authKey, key.count == 16 {
            self._activeKey = key
        } else {
            self._activeKey = Self.defaultAuthKey
        }
        self._batteryPercent = batteryPercent
        self._firmwareVersion = firmwareVersion.isEmpty ? Self.defaultFirmwareVersion : firmwareVersion
        super.init()
    }
    
    public func start() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.peripheralManager = CBPeripheralManager(delegate: self, queue: self.bleQueue)
        }
    }
    
    public func stop() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.peripheralManager?.stopAdvertising()
            self.peripheralManager?.removeAllServices()
            self.lock.lock()
            self._isAdvertising = false
            self._isAuthenticated = false
            self._pendingChallengeNonce = nil
            self._pendingNotificationQueue.removeAll()
            self._subscribedCentralMTUs.removeAll()
            self._negotiatedMTU = 20
            self._isWaitingForSubscribers = false
            self._cachedHistoryEntries.removeAll()
            self._nextHistoryIndex = 0
            self._lastPageEndTimestamp = nil
            self._featureModes = Self.defaultFeatureModes()
            self._realtimeMeasurementsEnabled = false
            self._workoutTraceSequence = 1
            self._workoutPollStep = 0
            self.lock.unlock()
        }
    }
    
    /// Resets session authentication and queued notifications (called when centrals unsubscribe).
    public func resetSession() {
        lock.lock()
        _isAuthenticated = false
        _pendingChallengeNonce = nil
        _pendingNotificationQueue.removeAll()
        _isWaitingForSubscribers = false
        _cachedHistoryEntries.removeAll()
        _nextHistoryIndex = 0
        _lastPageEndTimestamp = nil
        _featureModes = Self.defaultFeatureModes()
        _realtimeMeasurementsEnabled = false
        _workoutTraceSequence = 1
        _workoutPollStep = 0
        lock.unlock()
    }
    
    // MARK: - Protocol Command Processor (Unit-Testable Core)
    
    /// Processes a raw write payload targeting the Oura write characteristic (`98ed0002`)
    /// and returns the raw response bytes (if any) to be chunked and notified on `98ed0003`.
    public func processCommand(_ data: Data) -> Data? {
        log("Received write (\(data.count)B): \(data.map { String(format: "%02X", $0) }.joined(separator: " "))")
        
        guard let packet = Packet.parse(from: data) else {
            log("WARNING: Ignoring malformed write (< 2 bytes)")
            return nil
        }
        
        // 1. Auth Nonce Request: Packet 0x2F, sub-tag 0x2B ([0x2f, 0x01, 0x2b])
        if packet.tag == 0x2f, packet.extendedTag == 0x2b {
            let nonce = generator.generateAuthChallengeNonce()
            lock.lock()
            _pendingChallengeNonce = nonce
            lock.unlock()
            
            log("Generated 15-byte challenge nonce. Emitting notify challenge (0x2F/0x2C)...")
            var challengePayload = Data([0x2c])
            challengePayload.append(nonce)
            return Packet(tag: 0x2f, payload: challengePayload).encode()
        }
        
        // 2. Auth Response: Packet 0x2F, sub-tag 0x2D + 16-byte ciphertext
        if packet.tag == 0x2f, packet.extendedTag == 0x2d {
            guard packet.payload.count >= 17 else {
                log("Handshake FAILED: Invalid auth response length (\(packet.payload.count) bytes)")
                lock.lock()
                _isAuthenticated = false
                lock.unlock()
                return Packet(tag: 0x2f, payload: Data([0x2e, 0x01])).encode()
            }
            
            let ciphertextStart = packet.payload.startIndex + 1
            let ciphertext = Data(packet.payload[ciphertextStart..<(ciphertextStart + 16)])
            
            lock.lock()
            let key = _activeKey
            let expectedNonce = _pendingChallengeNonce
            lock.unlock()
            
            log("Received 16-byte auth response ciphertext. Verifying against active key...")
            do {
                let decryptedNonce = try OuraAuthCrypto.decryptCiphertext(ciphertext, key: key)
                if let expected = expectedNonce, decryptedNonce.prefix(expected.count) == expected {
                    lock.lock()
                    _isAuthenticated = true
                    _pendingChallengeNonce = nil
                    lock.unlock()
                    log("Handshake SUCCESS! Auth result: 0x00 (authenticated=true)")
                    return Packet(tag: 0x2f, payload: Data([0x2e, 0x00])).encode()
                } else {
                    lock.lock()
                    _isAuthenticated = false
                    lock.unlock()
                    log("Handshake FAILED: Nonce mismatch (check active AES-128 key)")
                    return Packet(tag: 0x2f, payload: Data([0x2e, 0x01])).encode()
                }
            } catch {
                lock.lock()
                _isAuthenticated = false
                lock.unlock()
                log("Handshake Decryption error: \(error.localizedDescription)")
                return Packet(tag: 0x2f, payload: Data([0x2e, 0x01])).encode()
            }
        }
        
        // 3. Set Auth Key / Factory Provisioning: Tag 0x24 + 16-byte key -> Tag 0x25 ACK
        if packet.tag == 0x24 {
            guard packet.payload.count == 16 else {
                log("WARNING: Rejected SetAuthKey (0x24) — expected 16-byte payload, got \(packet.payload.count) bytes.")
                return Packet(tag: 0x25, payload: Data([0x01])).encode()
            }
            
            let newKey = Data(packet.payload)
            lock.lock()
            _activeKey = newKey
            _pendingChallengeNonce = nil
            lock.unlock()
            
            let newKeyHex = newKey.map { String(format: "%02x", $0) }.joined()
            log("Provisioned new 16-byte AES-128 auth key (0x24 -> 0x25): \(newKeyHex)")
            return Packet(tag: 0x25, payload: Data([0x00])).encode()
        }
        
        // 4. Time Sync: Tag 0x12 ([8-byte LE unixSeconds, 1-byte Int8 timezoneHalfHours]) -> Tag 0x13 ACK
        if packet.tag == 0x12 {
            let p = packet.payload
            let unixSeconds: UInt64
            if p.count >= 8 {
                unixSeconds = p.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt64.self).littleEndian }
            } else if p.count >= 4 {
                unixSeconds = UInt64(p.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian })
            } else {
                unixSeconds = 0
            }
            let tzHalfHours: Int8 = p.count >= 9 ? Int8(bitPattern: p[p.startIndex + 8]) : 0
            let totalMinutes = Int(tzHalfHours) * 30
            let sign = totalMinutes >= 0 ? "+" : "-"
            let absMinutes = abs(totalMinutes)
            let tzFormatted = String(format: "UTC%@%02d:%02d", sign, absMinutes / 60, absMinutes % 60)
            let dateStr = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(unixSeconds)))
            
            log("TimeSync (0x12 -> 0x13) acknowledged: hostUnix=\(unixSeconds) (\(dateStr)), tz=\(tzHalfHours) half-hours (\(tzFormatted))")
            return Packet(tag: 0x13, payload: Data([0x00])).encode()
        }
        
        // 5. Battery Status: Tag 0x0C -> Tag 0x0D ([batteryPercent, chargingProgress])
        if packet.tag == 0x0C {
            lock.lock()
            let level = _batteryPercent
            lock.unlock()
            log("Battery request (0x0C -> 0x0D): replying with \(level)% (charging=0x00)")
            return Packet(tag: 0x0D, payload: Data([level, 0x00])).encode()
        }
        
        // 6. Firmware Version: Tag 0x08 -> Tag 0x09 (18B: [api(3), fw(3), boot(3), bt(3), mac(6)])
        if packet.tag == 0x08 {
            lock.lock()
            let fw = _firmwareVersion
            lock.unlock()
            var normalizedFw = Array(fw.prefix(3))
            while normalizedFw.count < 3 {
                normalizedFw.append(0)
            }
            var responsePayload = Data(capacity: 18)
            responsePayload.append(contentsOf: Self.defaultApiVersion)
            responsePayload.append(contentsOf: normalizedFw)
            responsePayload.append(contentsOf: Self.defaultBootloaderVersion)
            responsePayload.append(contentsOf: Self.defaultBluetoothStackVersion)
            responsePayload.append(contentsOf: Self.defaultMacAddress)
            let fwString = normalizedFw.map(String.init).joined(separator: ".")
            log("Firmware request (0x08 -> 0x09): replying with 18B block (fw=v\(fwString))")
            return Packet(tag: 0x09, payload: responsePayload).encode()
        }
        
        // 7. Get Events (History Sync): Tag 0x10 -> paginated events + Tag 0x11 summary — gated on authentication
        if packet.tag == 0x10 {
            lock.lock()
            let authed = _isAuthenticated
            lock.unlock()
            
            guard authed else {
                log("WARNING: Rejected GetEvents (0x10) — central is not authenticated. Complete 0x2F handshake first.")
                return nil
            }
            
            let requestedStart: UInt32
            if packet.payload.count >= 4 {
                requestedStart = packet.payload.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian
                }
            } else {
                requestedStart = 0
            }
            
            let maxEvents: Int
            if packet.payload.count >= 5 {
                maxEvents = max(1, Int(packet.payload[packet.payload.startIndex + 4]))
            } else {
                maxEvents = 16
            }

            // When Exercise HR (.requested = 0x02) is active, emit live 0x73 workout HR trace pairs!
            lock.lock()
            let exerciseActive = _featureModes[OuraFeatureId.exerciseHR.rawValue] == OuraFeatureMode.requested.rawValue
            if exerciseActive {
                let step = _workoutPollStep
                let targetBpm = Self.simulatedWorkoutBpmCurve[step % Self.simulatedWorkoutBpmCurve.count]
                let traceTs = max(requestedStart, _lastWorkoutTraceTimestamp &+ 60)
                let seq = _workoutTraceSequence
                _workoutPollStep += 1
                _workoutTraceSequence &+= 3
                _lastWorkoutTraceTimestamp = traceTs &+ 2
                lock.unlock()

                let tracePackets = generator.generateWorkoutEhrTracePair(
                    timestampDeciseconds: traceTs,
                    baseSequence: seq,
                    targetBpm: targetBpm,
                    includeMotionArtifact: true
                )
                var stream = Data()
                for pkt in tracePackets {
                    stream.append(pkt.encode())
                }
                var summaryPayload = Data(capacity: 6)
                summaryPayload.append(UInt8(clamping: tracePackets.count))
                summaryPayload.append(0x00)
                var zeroBytesLeft: UInt32 = 0
                withUnsafeBytes(of: &zeroBytesLeft) { summaryPayload.append(contentsOf: $0) }
                stream.append(Packet(tag: 0x11, payload: summaryPayload).encode())
                log("Exercise HR micro-poll (0x10): emitting \(tracePackets.count)x 0x73 trace packets (targetBpm=\(targetBpm), ts=\(traceTs))")
                return stream
            }
            lock.unlock()
            
            lock.lock()
            let includeSpO2 = (_featureModes[OuraFeatureId.spo2.rawValue] ?? OuraFeatureMode.off.rawValue) != OuraFeatureMode.off.rawValue
            if _cachedHistoryEntries.isEmpty {
                let rawStream = generator.generateFullNightStream(includeSpO2: includeSpO2)
                let parsedPackets = Packet.parseMany(from: rawStream)
                _cachedHistoryEntries = parsedPackets.map { pkt in
                    let ts: UInt32
                    if pkt.payload.count >= 4 {
                        ts = pkt.payload.withUnsafeBytes {
                            $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian
                        }
                    } else {
                        ts = 0
                    }
                    return MockHistoryEntry(timestamp: ts, encoded: pkt.encode())
                }
            }
            
            let entries = _cachedHistoryEntries
            let startIndex: Int
            if requestedStart == 0 {
                startIndex = 0
            } else if let lastEndTs = _lastPageEndTimestamp, requestedStart == lastEndTs {
                startIndex = min(_nextHistoryIndex, entries.count)
            } else {
                startIndex = entries.firstIndex(where: { $0.timestamp >= requestedStart }) ?? entries.count
            }
            
            let endIndex = min(entries.count, startIndex + maxEvents)
            let pageSlice = entries[startIndex..<endIndex]
            let remainingBytesCount = entries[endIndex..<entries.count].reduce(0) { $0 + $1.encoded.count }
            let bytesLeft = UInt32(clamping: remainingBytesCount)
            
            _nextHistoryIndex = endIndex
            _lastPageEndTimestamp = pageSlice.last?.timestamp ?? _lastPageEndTimestamp
            lock.unlock()
            
            var stream = Data()
            for entry in pageSlice {
                stream.append(entry.encoded)
            }
            
            // Trailing 0x11 summary: [eventsReceived(1B), sleepProgress=0(1B), bytesLeft(4B LE)]
            var summaryPayload = Data(capacity: 6)
            summaryPayload.append(UInt8(clamping: pageSlice.count))
            summaryPayload.append(0x00)
            var leBytesLeft = bytesLeft.littleEndian
            withUnsafeBytes(of: &leBytesLeft) { summaryPayload.append(contentsOf: $0) }
            stream.append(Packet(tag: 0x11, payload: summaryPayload).encode())
            
            log("Received GetEvents (0x10) (startTs=\(requestedStart), maxEvents=\(maxEvents)): returning \(pageSlice.count) events, bytesLeft=\(bytesLeft) (\(stream.count)B total)")
            return stream
        }
        
        // 7b. Extended Feature Status (0x2F / 0x20) & SetFeatureModeExtended (0x2F / 0x22) — gated on authentication
        if packet.tag == 0x2F, let extTag = packet.extendedTag, (extTag == 0x20 || extTag == 0x22) {
            lock.lock()
            let authed = _isAuthenticated
            lock.unlock()
            guard authed else {
                log("WARNING: Rejected 0x2F/0x\(String(format: "%02X", extTag)) — central is not authenticated.")
                return nil
            }
            let b = Array(packet.payload)
            guard b.count >= 2 else { return nil }
            let featureId = b[1]
            let mode: UInt8
            lock.lock()
            if extTag == 0x22, b.count >= 3 {
                mode = b[2]
                let previousMode = _featureModes[featureId]
                _featureModes[featureId] = mode
                if featureId == OuraFeatureId.exerciseHR.rawValue && mode == OuraFeatureMode.requested.rawValue {
                    _workoutPollStep = 0
                    _workoutTraceSequence = 1
                }
                if featureId == OuraFeatureId.spo2.rawValue && previousMode != mode {
                    _cachedHistoryEntries.removeAll()
                    _nextHistoryIndex = 0
                    _lastPageEndTimestamp = nil
                }
                lock.unlock()
                log(String(format: "Feature 0x2F/0x22 (fid=0x%02X mode=0x%02X): replying 0x2F/0x23 status=0x00", featureId, mode))
                return Packet(tag: 0x2F, payload: Data([0x23, featureId, 0x00])).encode()
            } else {
                mode = _featureModes[featureId] ?? OuraFeatureMode.off.rawValue
            }
            lock.unlock()
            let activeState: UInt8 = (mode == OuraFeatureMode.requested.rawValue) ? 0x02 : (mode == OuraFeatureMode.automatic.rawValue ? 0x01 : 0x00)
            let subFlag: UInt8 = (mode == OuraFeatureMode.requestedSubscription.rawValue) ? 0x01 : 0x00
            log(String(format: "Feature 0x2F/0x20 (fid=0x%02X): replying 0x2F/0x21 mode=0x%02X state=0x%02X sub=0x%02X", featureId, mode, activeState, subFlag))
            return Packet(tag: 0x2F, payload: Data([0x21, featureId, mode, 0x01, activeState, subFlag])).encode()
        }

        // 7c. Top-level SetFeatureMode (0x22) -> 0x23 ACK — gated on authentication
        if packet.tag == 0x22 {
            lock.lock()
            let authed = _isAuthenticated
            lock.unlock()
            guard authed else {
                log("WARNING: Rejected SetFeatureMode (0x22) — central is not authenticated.")
                return nil
            }
            let b = Array(packet.payload)
            guard b.count >= 2 else { return nil }
            let featureId = b[0]
            let mode = b[1]
            lock.lock()
            let previousMode = _featureModes[featureId]
            _featureModes[featureId] = mode
            if featureId == OuraFeatureId.spo2.rawValue && previousMode != mode {
                _cachedHistoryEntries.removeAll()
                _nextHistoryIndex = 0
                _lastPageEndTimestamp = nil
            }
            lock.unlock()
            log(String(format: "SetFeatureMode (0x22 -> 0x23): fid=0x%02X mode=0x%02X", featureId, mode))
            return Packet(tag: 0x23, payload: Data([0x00, featureId, mode])).encode()
        }

        // 7d. SetRealtimeMeasurements (0x06) -> 0x07 [0x00] ACK — gated on authentication
        if packet.tag == 0x06 {
            lock.lock()
            let authed = _isAuthenticated
            lock.unlock()
            guard authed else {
                log("WARNING: Rejected SetRealtimeMeasurements (0x06) — central is not authenticated.")
                return nil
            }
            let enabled = (packet.payload.first ?? 0x00) != 0x00
            lock.lock()
            _realtimeMeasurementsEnabled = enabled
            lock.unlock()
            log("SetRealtimeMeasurements (0x06 -> 0x07): enabled=\(enabled)")
            return Packet(tag: 0x07, payload: Data([0x00])).encode()
        }

        log("Unhandled opcode 0x\(String(format: "%02X", packet.tag)) (\(packet.payload.count) payload bytes)")
        return nil
    }
    
    // MARK: - CBPeripheralManagerDelegate
    
    public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn:
            log("CBPeripheralManager powered ON. Setting up Oura GATT Services...")
            setupServices()
        case .poweredOff:
            log("Bluetooth powered OFF")
            lock.lock()
            _isAdvertising = false
            lock.unlock()
        case .unauthorized:
            log("Bluetooth unauthorized — grant Bluetooth access in System Settings > Privacy & Security > Bluetooth")
        case .unsupported:
            log("Bluetooth unsupported on this hardware")
        default:
            break
        }
    }
    
    private func setupServices() {
        guard let manager = peripheralManager else { return }
        
        let writeChar = CBMutableCharacteristic(
            type: GATTConstants.writeUUID,
            properties: [.write, .writeWithoutResponse],
            value: nil,
            permissions: [.writeable]
        )
        self.writeCharacteristic = writeChar
        
        let notifyChar = CBMutableCharacteristic(
            type: GATTConstants.notifyUUID,
            properties: [.notify, .read],
            value: nil,
            permissions: [.readable]
        )
        self.notifyCharacteristic = notifyChar
        
        let service = CBMutableService(type: GATTConstants.serviceUUID, primary: true)
        service.characteristics = [writeChar, notifyChar]
        
        manager.add(service)
    }
    
    public func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: (any Error)?) {
        if let error = error {
            log("Failed to add service: \(error.localizedDescription)")
            return
        }
        
        log("Service 0x98ED added successfully. Starting BLE advertisement...")
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [GATTConstants.serviceUUID],
            CBAdvertisementDataLocalNameKey: "Oura Ring Gen3 Mock"
        ])
    }
    
    public func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: (any Error)?) {
        if let error = error {
            log("Failed to start advertising: \(error.localizedDescription)")
            lock.lock()
            _isAdvertising = false
            lock.unlock()
        } else {
            lock.lock()
            _isAdvertising = true
            lock.unlock()
            log("Advertising as 'Oura Ring Gen3 Mock' on GATT \(GATTConstants.serviceUUID)")
        }
    }
    
    public func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        let centralMTU = max(20, central.maximumUpdateValueLength)
        lock.lock()
        _subscribedCentralMTUs[central.identifier] = centralMTU
        _negotiatedMTU = max(20, _subscribedCentralMTUs.values.min() ?? 20)
        let activeMTU = _negotiatedMTU
        lock.unlock()
        
        log("Central \(central.identifier.uuidString) subscribed to \(characteristic.uuid) (maxUpdateValueLength=\(central.maximumUpdateValueLength), activeMTU=\(activeMTU))")
    }
    
    public func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        lock.lock()
        _subscribedCentralMTUs.removeValue(forKey: central.identifier)
        _negotiatedMTU = max(20, _subscribedCentralMTUs.values.min() ?? 20)
        _isAuthenticated = false
        _pendingChallengeNonce = nil
        if _subscribedCentralMTUs.isEmpty {
            _pendingNotificationQueue.removeAll()
            _isWaitingForSubscribers = false
            _cachedHistoryEntries.removeAll()
            _nextHistoryIndex = 0
            _lastPageEndTimestamp = nil
            _featureModes = Self.defaultFeatureModes()
            _realtimeMeasurementsEnabled = false
            _workoutTraceSequence = 1
            _workoutPollStep = 0
        }
        lock.unlock()
        
        log("Central \(central.identifier.uuidString) unsubscribed from \(characteristic.uuid). Reset authentication state.")
    }
    
    public func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            guard let data = request.value, !data.isEmpty else {
                peripheral.respond(to: request, withResult: .invalidAttributeValueLength)
                continue
            }
            
            // Record central MTU if write arrives before subscribe callback completes
            let requestMTU = max(20, request.central.maximumUpdateValueLength)
            lock.lock()
            if _subscribedCentralMTUs.isEmpty {
                _negotiatedMTU = requestMTU
            }
            lock.unlock()
            
            let response = processCommand(data)
            peripheral.respond(to: request, withResult: .success)
            
            if let response, !response.isEmpty {
                enqueueNotification(response)
            }
        }
    }
    
    public func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        lock.lock()
        _isWaitingForSubscribers = false
        let remaining = _pendingNotificationQueue.count
        lock.unlock()
        
        if remaining > 0 {
            log("Peripheral ready to update subscribers; resuming FIFO drain (\(remaining) chunks remaining)...")
            drainNotificationQueue()
        }
    }
    
    // MARK: - MTU-Safe FIFO Notification Queue
    
    private func enqueueNotification(_ data: Data) {
        lock.lock()
        let mtu = _negotiatedMTU
        let chunks = Self.chunkData(data, mtu: mtu)
        _pendingNotificationQueue.append(contentsOf: chunks)
        let queuedCount = _pendingNotificationQueue.count
        lock.unlock()
        
        if chunks.count > 1 {
            log("Enqueued \(data.count) bytes as \(chunks.count) MTU chunks (mtu=\(mtu), queueDepth=\(queuedCount))")
        }
        drainNotificationQueue()
    }
    
    private func drainNotificationQueue() {
        guard let manager = peripheralManager, let notifyChar = notifyCharacteristic else { return }
        
        var sentCount = 0
        while true {
            lock.lock()
            guard let nextChunk = _pendingNotificationQueue.first else {
                _isWaitingForSubscribers = false
                lock.unlock()
                if sentCount > 1 {
                    log("Drained \(sentCount) notification chunks cleanly (queue empty).")
                }
                return
            }
            lock.unlock()
            
            let didSend = manager.updateValue(nextChunk, for: notifyChar, onSubscribedCentrals: nil)
            if didSend {
                lock.lock()
                if !_pendingNotificationQueue.isEmpty {
                    _pendingNotificationQueue.removeFirst()
                }
                lock.unlock()
                sentCount += 1
            } else {
                lock.lock()
                let alreadyWaiting = _isWaitingForSubscribers
                _isWaitingForSubscribers = true
                let remaining = _pendingNotificationQueue.count
                lock.unlock()
                
                if !alreadyWaiting {
                    log("Transmit queue full after \(sentCount) chunks (\(remaining) chunks queued); awaiting peripheralManagerIsReady(toUpdateSubscribers:)...")
                }
                return
            }
        }
    }
    
    private func log(_ message: String) {
        let formatted = "[OuraRingMock] \(message)"
        print(formatted)
        lock.lock()
        let callback = _onLog
        lock.unlock()
        callback?(formatted)
    }
}
