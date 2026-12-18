import Foundation
import OpenRingCore
import OpenRingMock
import OpenRingStorage
import OpenRingAI
import OpenRingUI

@MainActor
func runAllTests() async {
    print("==================================================")
    print("      OpenRing Swift 6 Core & Mock Test Suite     ")
    print("==================================================")
    
    var passedCount = 0
    var failedCount = 0
    
    func runTest(_ name: String, block: () async throws -> Void) async {
        do {
            try await block()
            print("  ✅ [PASS] \(name)")
            passedCount += 1
        } catch {
            print("  ❌ [FAIL] \(name): \(error.localizedDescription)")
            failedCount += 1
        }
    }
    
    // MARK: - Protocol & Framing Tests
    print("\n--- [1] Protocol & Packet Framing ---")
    
    await runTest("Packet round-trip encode and decode") {
        let originalPayload = Data([0x01, 0x02, 0x03, 0x04])
        let packet = Packet(tag: 0x5D, payload: originalPayload)
        let encoded = packet.encode()
        
        assert(encoded.count == 6, "Expected encoded count to be 6")
        assert(encoded[0] == 0x5D, "Expected tag 0x5D")
        assert(encoded[1] == 4, "Expected length 4")
        
        guard let parsed = Packet.parse(from: encoded) else {
            fatalError("Failed to parse packet")
        }
        assert(parsed.tag == 0x5D, "Parsed tag mismatch")
        assert(parsed.payload == originalPayload, "Payload mismatch")
    }
    
    await runTest("Parse multiple concatenated packets in one notification buffer") {
        let p1 = Packet(tag: 0x46, payload: Data([0x01, 0x02]))
        let p2 = Packet(tag: 0x5D, payload: Data([0x03, 0x04]))
        var combined = Data()
        combined.append(p1.encode())
        combined.append(p2.encode())
        
        let parsedList = Packet.parseMany(from: combined)
        assert(parsedList.count == 2, "Expected 2 packets")
        assert(parsedList[0].tag == 0x46, "Packet 1 tag mismatch")
        assert(parsedList[1].tag == 0x5D, "Packet 2 tag mismatch")
    }
    
    await runTest("PacketReassemblyEngine handles fragmented chunks across BLE packets") {
        let engine = PacketReassemblyEngine()
        let completePayload = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
        let fullPacket = Packet(tag: 0x5D, payload: completePayload)
        let encoded = fullPacket.encode()
        
        let chunk1 = encoded.prefix(3)
        let chunk2 = encoded.suffix(from: 3)
        
        let packets1 = await engine.ingestChunk(chunk1)
        assert(packets1.isEmpty, "Chunk 1 should yield 0 packets")
        
        let packets2 = await engine.ingestChunk(chunk2)
        assert(packets2.count == 1, "Chunk 2 should complete 1 packet")
        assert(packets2[0].tag == 0x5D, "Tag should be 0x5D")
        assert(packets2[0].payload == completePayload, "Payload should match")
    }
    
    await runTest("Request builders emit valid protocol byte shapes") {
        assert(OuraProtocolRequests.firmware() == Data([0x08, 0x03, 0x00, 0x00, 0x00]))
        assert(OuraProtocolRequests.battery() == Data([0x0C, 0x00]))
        assert(OuraProtocolRequests.authNonce() == Data([0x2F, 0x01, 0x2B]))
        
        let dummyCiphertext = Data(repeating: 0xAB, count: 16)
        let authReq = OuraProtocolRequests.authenticate(ciphertext: dummyCiphertext)
        assert(authReq.count == 19)
        assert(authReq[0] == 0x2F)
        assert(authReq[1] == 17)
        assert(authReq[2] == 0x2D)
    }
    
    // MARK: - Cryptographic Handshake Tests
    print("\n--- [2] Cryptographic Handshake (AES-128-ECB PKCS#7) ---")
    
    await runTest("Random 16-byte key generation") {
        let key1 = try OuraAuthCrypto.generateRandomKey()
        let key2 = try OuraAuthCrypto.generateRandomKey()
        assert(key1.count == 16, "Key 1 must be 16 bytes")
        assert(key2.count == 16, "Key 2 must be 16 bytes")
        assert(key1 != key2, "Generated keys must be distinct")
    }
    
    await runTest("AES-128-ECB PKCS#7 encryption and decryption round-trip") {
        let key = Data((1...16).map { UInt8($0) })
        let nonce = Data([
            0x10, 0x20, 0x30, 0x40, 0x50,
            0x60, 0x70, 0x80, 0x90, 0xA0,
            0xB0, 0xC0, 0xD0, 0xE0, 0xF0
        ]) // 15 bytes
        assert(nonce.count == 15)
        
        let ciphertext = try OuraAuthCrypto.encryptNonce(nonce, key: key)
        assert(ciphertext.count == 16, "Ciphertext must be 16 bytes")
        
        let decrypted = try OuraAuthCrypto.decryptCiphertext(ciphertext, key: key)
        assert(decrypted == nonce, "Decrypted nonce must match original")
    }
    
    await runTest("Validation of invalid key and nonce lengths") {
        let invalidKey = Data([0x01, 0x02, 0x03])
        let validNonce = Data(repeating: 0x0A, count: 15)
        var caughtError = false
        do {
            _ = try OuraAuthCrypto.encryptNonce(validNonce, key: invalidKey)
        } catch {
            caughtError = true
        }
        assert(caughtError, "Should throw on invalid key length")
    }
    
    await runTest("AuthResult status decoding") {
        assert(AuthResult(byte: 0x00) == .success)
        assert(AuthResult(byte: 0x00).isSuccess == true)
        assert(AuthResult(byte: 0x01) == .authenticationError)
        assert(AuthResult(byte: 0x02) == .inFactoryReset)
        assert(AuthResult(byte: 0x03) == .notOriginalOnboardedDevice)
        assert(AuthResult(byte: 0x99) == .unknown)
    }
    
    // MARK: - Event Decoder Tests
    print("\n--- [3] History Event Decoders ---")
    
    await runTest("Decode HRV Event (Tag 0x5D)") {
        var payload = Data([0x80, 0x1A, 0x06, 0x00]) // timestamp: 400000 deciseconds
        payload.append(contentsOf: [54, 62, 52, 68])
        
        let packet = Packet(tag: 0x5D, payload: payload)
        let event = RingEvent.from(packet: packet)
        
        assert(event.tag == 0x5D)
        assert(event.name == "hrv_event")
        assert(event.timestampDeciseconds == 400000)
        
        if case .hrv(let samples) = event.payload {
            assert(samples.count == 2)
            assert(samples[0].averageHeartRateBpm == 54)
            assert(samples[0].averageRmssdMs == 62)
            assert(samples[1].averageHeartRateBpm == 52)
            assert(samples[1].averageRmssdMs == 68)
        } else {
            fatalError("Expected .hrv payload")
        }
    }
    
    await runTest("Decode Temperature Event (Tag 0x46)") {
        var payload = Data([0x00, 0x00, 0x00, 0x00])
        var t1: Int16 = 3350
        var t2: Int16 = 3412
        withUnsafeBytes(of: &t1) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &t2) { payload.append(contentsOf: $0) }
        
        let packet = Packet(tag: 0x46, payload: payload)
        let event = RingEvent.from(packet: packet)
        
        assert(event.name == "temp_event")
        if case .temperature(let temps) = event.payload {
            assert(temps.count == 2)
            assert(temps[0] == 33.5)
            assert(temps[1] == 34.12)
        } else {
            fatalError("Expected .temperature payload")
        }
    }
    
    await runTest("Decode Sleep Phase Hypnogram (Tag 0x4B)") {
        let payload = Data([0x00, 0x00, 0x00, 0x00, 0xE4])
        let packet = Packet(tag: 0x4B, payload: payload)
        let event = RingEvent.from(packet: packet)
        
        assert(event.name == "sleep_phase_info")
        if case .sleepPhases(let stages) = event.payload {
            assert(stages.count == 4)
            assert(stages[0] == .deep)
            assert(stages[1] == .light)
            assert(stages[2] == .rem)
            assert(stages[3] == .awake)
        } else {
            fatalError("Expected .sleepPhases payload")
        }
    }
    
    // MARK: - DSP Math Tests
    print("\n--- [4] Deterministic DSP & Readiness Algorithm ---")
    
    await runTest("rMSSD computation on synthetic IBI series") {
        let ibiSeries: [Double] = [
            1000.0, 1020.0, 990.0, 1015.0, 980.0, 1030.0, 995.0, 1010.0
        ]
        let rmssd = SignalProcessor.computeRmssd(ibiSeries: ibiSeries)
        assert(rmssd != nil)
        if let val = rmssd {
            assert(val > 20.0 && val < 50.0, "rMSSD should be in reasonable resting range")
        }
    }
    
    await runTest("Artifact filtering in rMSSD computation") {
        let dirtySeries: [Double] = [
            1000.0, 1020.0, 150.0, 2500.0, 1010.0, 990.0
        ]
        let rmssd = SignalProcessor.computeRmssd(ibiSeries: dirtySeries)
        assert(rmssd != nil, "Artifacts should be filtered without crashing")
    }
    
    await runTest("Exponential Moving Average 14-day update") {
        let day1 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: nil, newDailyValue: 50.0)
        assert(day1 == 50.0)
        
        let day2 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: day1, newDailyValue: 60.0)
        assert(day2 > 50.0 && day2 < 52.0)
    }
    
    await runTest("Readiness score bounds and penalty calculation") {
        let optimalScore = SignalProcessor.computeReadinessScore(
            nightlyRhr: 50.0,
            baselineRhr: 52.0,
            nightlyHrv: 65.0,
            baselineHrv: 60.0,
            temperatureDeviationCelsius: 0.0,
            sleepEfficiencyPercent: 100.0
        )
        assert(optimalScore == 100, "Optimal readiness should be 100")
        
        let strainedScore = SignalProcessor.computeReadinessScore(
            nightlyRhr: 60.0,
            baselineRhr: 52.0,
            nightlyHrv: 36.0,
            baselineHrv: 60.0,
            temperatureDeviationCelsius: 0.65,
            sleepEfficiencyPercent: 70.0
        )
        assert(strainedScore < 75 && strainedScore >= 0, "Strained readiness should reflect penalties")
    }
    
    await runTest("Sleep score mathematical bounds and component weights (DEC-016)") {
        // Optimal 8-hour sleep session with full deep and REM stages
        let perfectScore = SignalProcessor.computeSleepScore(
            durationSeconds: 28800, // 8 hours
            efficiencyRatio: 0.92,  // 92%
            deepSleepSeconds: 6000, // 100 min (>90 min target)
            remSleepSeconds: 6000   // 100 min (>90 min target)
        )
        assert(perfectScore == 100, "Optimal sleep session must achieve score 100, got \(perfectScore)")
        
        // Short sleep session (4 hours) with standard efficiency
        let shortSleepScore = SignalProcessor.computeSleepScore(
            durationSeconds: 14400, // 4 hours -> (4/7) * 35 = 20 pts
            efficiencyRatio: 0.85,  // 85% -> 30 pts
            deepSleepSeconds: 5400, // 90 min -> 20 pts
            remSleepSeconds: 5400   // 90 min -> 15 pts
        )
        assert(shortSleepScore == 85, "4-hour sleep session should scale to 85, got \(shortSleepScore)")
        
        // Poor sleep efficiency (60%)
        let restlessScore = SignalProcessor.computeSleepScore(
            durationSeconds: 25200, // 7 hours -> 35 pts
            efficiencyRatio: 0.60,  // (0.60 / 0.85) * 30 = 21.17 pts
            deepSleepSeconds: 5400, // 20 pts
            remSleepSeconds: 5400   // 15 pts
        )
        assert(restlessScore == 91, "Restless sleep (60% efficiency) should be 91, got \(restlessScore)")
        
        // Zero sleep edge case
        let zeroScore = SignalProcessor.computeSleepScore(
            durationSeconds: 0,
            efficiencyRatio: 0.0,
            deepSleepSeconds: 0,
            remSleepSeconds: 0
        )
        assert(zeroScore == 0, "Zero sleep duration must yield 0, got \(zeroScore)")
    }
    
    await runTest("Open heuristic sleep stage fallback classifier (DEC-011)") {
        let baselineRhr = 55.0
        
        // High motion -> Awake
        let awakeStage = SignalProcessor.classifySleepStageHeuristic(
            heartRateBpm: 54.0,
            baselineRhr: baselineRhr,
            motionIntensity: 0.45
        )
        assert(awakeStage == .awake, "High motion (>0.30) must classify as awake")
        
        // Low motion (<0.05) and bradycardia (<= 95% of baseline) -> Deep
        let deepStage = SignalProcessor.classifySleepStageHeuristic(
            heartRateBpm: 50.0, // 50 <= 55 * 0.95 = 52.25
            baselineRhr: baselineRhr,
            motionIntensity: 0.02
        )
        assert(deepStage == .deep, "Low motion and deep HR drop must classify as deep")
        
        // Mild motion (<0.15) and sympathetic activation (> 105% of baseline) -> REM
        let remStage = SignalProcessor.classifySleepStageHeuristic(
            heartRateBpm: 60.0, // 60 > 55 * 1.05 = 57.75
            baselineRhr: baselineRhr,
            motionIntensity: 0.08
        )
        assert(remStage == .rem, "Mild motion and elevated HR must classify as REM")
        
        // Standard resting -> Light
        let lightStage = SignalProcessor.classifySleepStageHeuristic(
            heartRateBpm: 54.0,
            baselineRhr: baselineRhr,
            motionIntensity: 0.10
        )
        assert(lightStage == .light, "Normal resting values must classify as light sleep")
        
        // Multi-epoch batch classifier
        let epochSamples: [(heartRateBpm: Double, motionIntensity: Double)] = [
            (50.0, 0.01), // deep
            (54.0, 0.10), // light
            (62.0, 0.09), // rem
            (70.0, 0.50)  // awake
        ]
        let batchStages = SignalProcessor.classifySleepStagesHeuristic(samples: epochSamples, baselineRhr: baselineRhr)
        assert(batchStages == [.deep, .light, .rem, .awake], "Batch classification should match expected stages")
    }
    
    await runTest("14-day EMA multi-day convergence progression") {
        var baseline: Double? = nil
        
        // Day 1 initialization
        baseline = SignalProcessor.updateExponentialMovingAverage(currentBaseline: baseline, newDailyValue: 50.0)
        assert(baseline == 50.0, "Day 1 should establish initial baseline")
        
        // 14 days of sustained 65.0 bpm
        let alpha = 2.0 / 15.0 // ~0.1333
        var expected = 50.0
        for _ in 1...14 {
            baseline = SignalProcessor.updateExponentialMovingAverage(currentBaseline: baseline, newDailyValue: 65.0)
            expected = (65.0 * alpha) + (expected * (1.0 - alpha))
            assert(abs(baseline! - expected) < 0.0001, "EMA should follow mathematical recurrence")
        }
        
        // After 14 days of +15 bpm, baseline should smoothly transition to ~62.9 bpm
        assert(baseline! > 62.0 && baseline! < 64.0, "EMA should smoothly trend towards sustained mean")
    }
    
    // MARK: - Mock Peripheral & Generator Tests
    print("\n--- [5] Virtual BLE Mock & Synthetic Stream Generator ---")
    
    await runTest("Synthetic challenge nonce is 15 bytes") {
        let generator = MockDataGenerator()
        let nonce = generator.generateAuthChallengeNonce()
        assert(nonce.count == 15)
    }
    
    await runTest("Synthetic full night stream parses through reassembly engine (190 events, today-anchored 0x42, 4-stage packing)") {
        let generator = MockDataGenerator()
        let stream = generator.generateFullNightStream()
        assert(!stream.isEmpty)
        
        let engine = PacketReassemblyEngine()
        let events = await engine.ingestAndExtractEvents(stream)
        
        assert(events.count == 190, "Expected 190 events (1 timeSync + 84 HRV + 84 temp + 21 sleep), got \(events.count)")
        let timeSyncEvents = events.filter { $0.tag == 0x42 }
        let hrvEvents = events.filter { $0.tag == 0x5D }
        let tempEvents = events.filter { $0.tag == 0x46 }
        let sleepEvents = events.filter { $0.tag == 0x4B }
        
        assert(timeSyncEvents.count == 1, "Expected 1 time-sync anchor event (0x42)")
        assert(hrvEvents.count == 84, "Expected 84 HRV 5-min intervals")
        assert(tempEvents.count == 84, "Expected 84 Temperature intervals")
        assert(sleepEvents.count == 21, "Expected 21 four-stage-per-byte Sleep hypnogram packets, got \(sleepEvents.count)")
        
        // Verify 0x42 time-sync anchor carries a today-anchored non-zero Unix timestamp
        if case .timeSync(let unixSeconds) = timeSyncEvents[0].payload {
            assert(unixSeconds > 1_700_000_000, "0x42 anchor must be modern Unix time, got \(unixSeconds)")
            let expectedStart = MockDataGenerator.defaultNightStartUnixSeconds()
            assert(abs(Int64(unixSeconds) - Int64(expectedStart)) <= 86_400, "0x42 anchor must be anchored to today's wake window")
        } else {
            fatalError("Expected .timeSync payload on 0x42 event")
        }
        
        // Verify 4-stage-per-byte packing yields exact 84 realistic epochs with zero spurious .deep padding
        var allStages: [SleepStage] = []
        for sleepEvent in sleepEvents {
            if case .sleepPhases(let stages) = sleepEvent.payload {
                assert(stages.count == 4, "Each 0x4B packet must unpack exactly 4 stages, got \(stages.count)")
                allStages.append(contentsOf: stages)
            } else {
                fatalError("Expected .sleepPhases payload on 0x4B event")
            }
        }
        assert(allStages.count == 84, "Expected 84 total sleep epochs (21 x 4), got \(allStages.count)")
        assert(allStages.filter { $0 == .awake }.count == 5, "Expected 5 awake epochs")
        assert(allStages.filter { $0 == .light }.count == 39, "Expected 39 light epochs")
        assert(allStages.filter { $0 == .deep }.count == 20, "Expected 20 deep epochs (zero padding)")
        assert(allStages.filter { $0 == .rem }.count == 20, "Expected 20 REM epochs")
    }
    
    await runTest("Challenge-response simulation round-trip") {
        let key = Data((1...16).map { UInt8($0) })
        let generator = MockDataGenerator()
        let challengeNonce = generator.generateAuthChallengeNonce()
        
        let ciphertext = try OuraAuthCrypto.encryptNonce(challengeNonce, key: key)
        assert(ciphertext.count == 16)
        
        let decrypted = try OuraAuthCrypto.decryptCiphertext(ciphertext, key: key)
        assert(decrypted == challengeNonce)
    }
    
    // MARK: - [6] BLEEngine Central State Machine & Streams
    print("\n--- [6] BLEEngine Central State Machine & Streams ---")
    
    await runTest("BLEEngine initializes with valid 16-byte key") {
        let key = Data(repeating: 0x01, count: 16)
        let engine = BLEEngine(authKey: key)
        
        let initialState = await engine.state
        assert(initialState == .disconnected, "Initial state should be disconnected")
    }
    
    await runTest("BLEEngine streams and state transition verification") {
        let key = Data((1...16).map { UInt8($0) })
        let engine = BLEEngine(authKey: key)
        
        // Verify streams are accessible and active
        let _ = engine.states
        let _ = engine.events
        let _ = engine.discoveredRings
        
        let state = await engine.state
        assert(state == .disconnected)
    }
    
    await runTest("BLEEngine history request & time sync builders") {
        let key = Data(repeating: 0xFF, count: 16)
        let _ = BLEEngine(authKey: key)
        
        // Verify getEvents packet structure matches spec
        let getEventsData = OuraProtocolRequests.getEvents(startTimestamp: 1000, maxEvents: 8)
        assert(getEventsData.count == 11) // 1 tag + 1 len + 4 ts + 1 max + 4 flags
        assert(getEventsData[0] == 0x10)
        assert(getEventsData[1] == 9)
        
        // Verify time sync packet structure matches spec
        let syncData = OuraProtocolRequests.syncTime()
        assert(syncData.count == 11) // 1 tag + 1 len + 8 unix + 1 tz
        assert(syncData[0] == 0x12)
        assert(syncData[1] == 9)
    }
    
    await runTest("BLEEngine handles incoming challenge nonce notification") {
        let key = Data((1...16).map { UInt8($0) })
        let engine = BLEEngine(authKey: key)
        
        let nonce = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F])
        let noncePacket = Packet(tag: 0x2F, payload: Data([0x2C]) + nonce)
        
        await engine.handleIncomingNotification(data: noncePacket.encode())
        let pending = await engine.pendingChallengeNonce
        assert(pending == nonce, "BLEEngine should record pending challenge nonce")
    }
    
    await runTest("BLEEngine handles authentication success packet") {
        let key = Data((1...16).map { UInt8($0) })
        let engine = BLEEngine(authKey: key)
        
        let authSuccess = Packet(tag: 0x2F, payload: Data([0x2E, 0x00]))
        await engine.handleIncomingNotification(data: authSuccess.encode())
        
        let state = await engine.state
        assert(state == .connected(authenticated: true), "State must be connected(authenticated: true)")
    }
    
    await runTest("BLEEngine handles authentication failure packet") {
        let key = Data((1...16).map { UInt8($0) })
        let engine = BLEEngine(authKey: key)
        
        let authFail = Packet(tag: 0x2F, payload: Data([0x2E, 0x01]))
        await engine.handleIncomingNotification(data: authFail.encode())
        
        let state = await engine.state
        if case .error(let msg) = state {
            assert(msg.contains("authenticationError") || msg.contains("failed"), "Expected error state")
        } else {
            fatalError("Expected error state but got \(state)")
        }
    }
    
    await runTest("BLEEngine routes incoming history packets to events stream") {
        let key = Data((1...16).map { UInt8($0) })
        let engine = BLEEngine(authKey: key)
        
        // Listen on events stream in background Task
        let eventExpectation = Task<RingEvent?, Never> {
            for await event in engine.events {
                return event
            }
            return nil
        }
        
        // Ingest HRV telemetry packet (Tag 0x5D, timestamp 400000 deciseconds, HR 54, RMSSD 62)
        let hrvPayload = Data([0x80, 0x1A, 0x06, 0x00, 54, 62])
        let packet = Packet(tag: 0x5D, payload: hrvPayload)
        await engine.handleIncomingNotification(data: packet.encode())
        
        // Await yielded event
        let receivedEvent = await eventExpectation.value
        assert(receivedEvent != nil, "Events stream should yield decoded event")
        assert(receivedEvent?.tag == 0x5D, "Event tag should be 0x5D")
        assert(receivedEvent?.timestampDeciseconds == 400000, "Timestamp mismatch")
        if case .hrv(let samples) = receivedEvent?.payload {
            assert(samples.count == 1, "Expected 1 HRV sample")
            assert(samples[0].averageHeartRateBpm == 54)
            assert(samples[0].averageRmssdMs == 62)
        } else {
            fatalError("Expected .hrv payload")
        }
    }
    
    // MARK: - [7] Local Storage Engine (SQLite WAL) & Range Queries
    print("\n--- [7] Local Storage Engine (SQLite WAL) & Range Queries ---")
    
    await runTest("DatabaseService in-memory initialization and schema migration") {
        let db = try DatabaseService(inMemory: true)
        let evals = try await db.fetchLatestDailyEvaluations()
        assert(evals.isEmpty, "New database should have no daily evaluations")
    }
    
    await runTest("DatabaseService disk initialization with WAL mode pragmas") {
        let tempDir = NSTemporaryDirectory()
        let tempPath = (tempDir as NSString).appendingPathComponent("test_openring_\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(atPath: tempPath)
            try? FileManager.default.removeItem(atPath: tempPath + "-wal")
            try? FileManager.default.removeItem(atPath: tempPath + "-shm")
        }
        
        let db = try DatabaseService(customPath: tempPath)
        let path = await db.databasePath
        assert(path == tempPath, "Database path should match custom path")
        assert(FileManager.default.fileExists(atPath: tempPath), "SQLite file must exist on disk")
    }
    
    await runTest("Raw packet ingestion audit logging") {
        let db = try DatabaseService(inMemory: true)
        let payload = Data([0x01, 0x02, 0x03, 0x04])
        let raw = RawIngestionRecord(
            receivedTimestamp: 1715000000000,
            packetType: 0x5D,
            sequenceId: 1,
            framePayload: payload
        )
        try await db.saveRawPacket(raw)
        
        let fetched = try await db.fetchRawPackets(limit: 10)
        assert(fetched.count == 1, "Expected 1 raw record")
        assert(fetched[0].packetType == 0x5D)
        assert(fetched[0].sequenceId == 1)
        assert(fetched[0].framePayload == payload)
    }
    
    await runTest("Batch save and range query biometric samples") {
        let db = try DatabaseService(inMemory: true)
        let samples = (0..<10).map { i in
            BiometricSampleRecord(
                timestamp: 1000 + Int64(i * 300_000),
                heartRateBpm: 50.0 + Double(i),
                rmssdMs: 60.0 + Double(i),
                motionIntensity: 0.1 * Double(i),
                ppgSignalQuality: 0.95
            )
        }
        try await db.saveBiometricSamples(samples)
        
        let fetched = try await db.fetchBiometrics(from: 1000 + 300_000, to: 1000 + 3 * 300_000)
        assert(fetched.count == 3, "Expected 3 samples in range")
        assert(fetched[0].heartRateBpm == 51.0)
        assert(fetched[1].heartRateBpm == 52.0)
        assert(fetched[2].heartRateBpm == 53.0)
    }
    
    await runTest("Save and range query temperature telemetry") {
        let db = try DatabaseService(inMemory: true)
        let temps = (0..<5).map { i in
            TemperatureTelemetryRecord(
                timestamp: 2000 + Int64(i * 300_000),
                rawCelsius: 34.0 + Double(i) * 0.1,
                baselineOffsetCelsius: Double(i) * 0.05
            )
        }
        try await db.saveTemperatureRecords(temps)
        
        let fetched = try await db.fetchTemperature(from: 2000, to: 2000 + 2 * 300_000)
        assert(fetched.count == 3, "Expected 3 temperature records")
        assert(abs(fetched[0].rawCelsius - 34.0) < 0.001)
        assert(abs(fetched[1].rawCelsius - 34.1) < 0.001)
    }
    
    await runTest("Save and query sleep episodes") {
        let db = try DatabaseService(inMemory: true)
        let episode = SleepEpisodeRecord(
            sessionId: "sleep_session_100",
            startTime: 10000,
            endTime: 35200,
            durationSeconds: 25200,
            efficiencyRatio: 0.88,
            deepSleepSeconds: 5400,
            remSleepSeconds: 4800,
            lightSleepSeconds: 12000,
            awakeSeconds: 3000,
            lowestHeartRate: 48,
            averageHeartRate: 52.5,
            averageRmssd: 68.0,
            temperatureDeviation: -0.15
        )
        try await db.saveSleepEpisode(episode)
        
        let fetched = try await db.fetchSleepEpisodes(from: 5000, to: 15000)
        assert(fetched.count == 1, "Expected 1 sleep episode")
        assert(fetched[0].sessionId == "sleep_session_100")
        assert(fetched[0].lowestHeartRate == 48)
        assert(fetched[0].deepSleepSeconds == 5400)
        assert(fetched[0].efficiencyRatio == 0.88)
    }
    
    await runTest("Save and query daily evaluations") {
        let db = try DatabaseService(inMemory: true)
        let eval = DailyEvaluationRecord(
            evaluationDate: "2026-09-17",
            readinessScore: 92,
            sleepScore: 88,
            rhrBaseline: 51.2,
            hrvBaseline: 64.5,
            aiSynthesisMarkdown: "Optimal autonomic recovery detected.",
            aiModelTag: "Llama-3.2-3B-Instruct-Q4_K_M",
            generatedAt: 1715000000
        )
        try await db.saveDailyEvaluation(eval)
        
        let fetched = try await db.fetchLatestDailyEvaluations(limit: 5)
        assert(fetched.count == 1, "Expected 1 daily evaluation")
        assert(fetched[0].evaluationDate == "2026-09-17")
        assert(fetched[0].readinessScore == 92)
        assert(fetched[0].aiSynthesisMarkdown == "Optimal autonomic recovery detected.")
    }
    
    await runTest("Idempotency and update verification (INSERT OR REPLACE)") {
        let db = try DatabaseService(inMemory: true)
        let s1 = BiometricSampleRecord(
            timestamp: 50000,
            heartRateBpm: 55.0,
            rmssdMs: 60.0,
            motionIntensity: 0.1,
            ppgSignalQuality: 0.9
        )
        try await db.saveBiometricSamples([s1])
        
        // Re-insert with updated heart rate and rmssd at same timestamp
        let s1Updated = BiometricSampleRecord(
            timestamp: 50000,
            heartRateBpm: 52.0,
            rmssdMs: 65.0,
            motionIntensity: 0.1,
            ppgSignalQuality: 0.95
        )
        try await db.saveBiometricSamples([s1Updated])
        
        let fetched = try await db.fetchBiometrics(from: 40000, to: 60000)
        assert(fetched.count == 1, "Duplicate timestamp must replace existing record")
        assert(fetched[0].heartRateBpm == 52.0, "Updated heart rate must overwrite original")
        assert(fetched[0].rmssdMs == 65.0, "Updated RMSSD must overwrite original")
    }
    
    await runTest("Performance Benchmark: 30-day range query latency (<10ms target)") {
        let db = try DatabaseService(inMemory: true)
        // 30 days of 5-minute intervals = 30 * 24 * 12 = 8,640 samples
        let sampleCount = 8640
        var samples: [BiometricSampleRecord] = []
        samples.reserveCapacity(sampleCount)
        let baseTime: Int64 = 1700000000000
        
        for i in 0..<sampleCount {
            samples.append(BiometricSampleRecord(
                timestamp: baseTime + Int64(i * 300_000),
                heartRateBpm: 50.0 + Double(i % 30),
                rmssdMs: 60.0 + Double(i % 40),
                motionIntensity: 0.1,
                ppgSignalQuality: 0.98
            ))
        }
        
        try await db.saveBiometricSamples(samples)
        
        // Benchmark range query over entire 30 days
        let startTime = DispatchTime.now()
        let fetched = try await db.fetchBiometrics(from: baseTime, to: baseTime + Int64(sampleCount * 300_000))
        let endTime = DispatchTime.now()
        
        let elapsedNanos = endTime.uptimeNanoseconds - startTime.uptimeNanoseconds
        let elapsedMs = Double(elapsedNanos) / 1_000_000.0
        
        assert(fetched.count == sampleCount, "Expected all 8,640 samples returned")
        print("     ⚡ 30-day range query (8,640 samples) completed in \(String(format: "%.2f", elapsedMs)) ms (Target: < 10.0 ms)")
        assert(elapsedMs < 10.0, "Query latency exceeded 10ms budget: \(elapsedMs) ms")
    }
    
    await runTest("RawTagSummary inspector distinguishes recognized vs unrecognized tags") {
        let db = try DatabaseService(inMemory: true)
        let nowMs: Int64 = 1_780_000_000_000
        try await db.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: nowMs, packetType: 0x5D, sequenceId: 1, framePayload: Data([0x01, 0x02])),
            RawIngestionRecord(receivedTimestamp: nowMs + 1000, packetType: 0x5D, sequenceId: 2, framePayload: Data([0x03, 0x04])),
            RawIngestionRecord(receivedTimestamp: nowMs + 2000, packetType: 0x42, sequenceId: 3, framePayload: Data([0x10, 0x20, 0x30, 0x40])),
            RawIngestionRecord(receivedTimestamp: nowMs + 3000, packetType: 0x99, sequenceId: 4, framePayload: Data([0xDE, 0xAD, 0xBE, 0xEF]))
        ])
        
        let summaries = try await db.fetchRawTagSummaries()
        assert(summaries.count == 3, "Expected 3 distinct raw tag summaries, got \(summaries.count)")
        
        let hrvSummary = summaries.first { $0.tag == 0x5D }
        assert(hrvSummary?.count == 2, "Expected 2 0x5D packets")
        assert(hrvSummary?.isRecognized == true, "0x5D must be recognized")
        
        let unknownSummary = summaries.first { $0.tag == 0x99 }
        assert(unknownSummary?.count == 1, "Expected 1 0x99 packet")
        assert(unknownSummary?.isRecognized == false, "0x99 must be flagged as unrecognized (.raw)")
        assert(unknownSummary?.latestHexPreview == "de ad be ef", "Latest hex preview must contain space-separated raw bytes, got \(unknownSummary?.latestHexPreview ?? "nil")")
        
        let recent = try await db.fetchRecentRawEvents(limit: 2)
        assert(recent.count == 2, "Expected 2 most recent raw events")
        assert(recent[0].packetType == 0x99, "Most recent event should be 0x99")
    }
    
    // MARK: - [8] SyncCoordinator Event Ingestion Pipeline
    print("\n--- [8] SyncCoordinator Event Ingestion Pipeline ---")
    
    await runTest("SyncCoordinator ingests single events and updates state") {
        let db = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: db)
        
        let hrvEvent = RingEvent(
            tag: 0x5D,
            name: "hrv_event",
            timestampDeciseconds: 400000,
            rawBody: Data([54, 62]),
            payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 54, averageRmssdMs: 62)])
        )
        let tempEvent = RingEvent(
            tag: 0x46,
            name: "temp_event",
            timestampDeciseconds: 400000,
            rawBody: Data([0x0D, 0x16]),
            payload: .temperature(temperaturesCelsius: [33.5])
        )
        let sleepEvent = RingEvent(
            tag: 0x4B,
            name: "sleep_event",
            timestampDeciseconds: 400000,
            rawBody: Data([0xE4]),
            payload: .sleepPhases(stages: [.deep, .light, .rem, .awake])
        )
        
        try await coordinator.processEvents([hrvEvent, tempEvent, sleepEvent])
        
        let count = await coordinator.eventsProcessedCount
        assert(count == 3, "Expected 3 events processed")
        
        let rawLogs = try await db.fetchRawPackets(limit: 10)
        assert(rawLogs.count == 3, "All 3 events must be losslessly logged")
        
        let biometrics = try await db.fetchBiometrics(from: 0, to: Int64.max)
        assert(biometrics.count == 1, "Expected 1 biometric record from HRV event")
        assert(biometrics[0].timestamp > 1_700_000_000_000, "Host fallback timestamp must not be in 1970/1975")
        assert(biometrics[0].heartRateBpm == 54.0)
        assert(biometrics[0].rmssdMs == 62.0)
        
        let temps = try await db.fetchTemperature(from: 0, to: Int64.max)
        assert(temps.count == 1, "Expected 1 temperature record")
        assert(abs(temps[0].rawCelsius - 33.5) < 0.001)
        
        let episodes = try await db.fetchSleepEpisodes(from: 0, to: Int64.max)
        assert(episodes.count == 1, "Expected 1 sleep episode")
        assert(episodes[0].durationSeconds == 1200, "4 stages x 300s should be 1200s")
        assert(episodes[0].deepSleepSeconds == 300)
        assert(episodes[0].awakeSeconds == 300)
        assert(episodes[0].sleepStages == [.deep, .light, .rem, .awake], "All 4 unpacked hardware sleep stages must be persisted")
    }
    
    await runTest("SyncCoordinator ingests full synthetic night (190 events, today-anchored 0x42)") {
        let generator = MockDataGenerator()
        let fullNightStream = generator.generateFullNightStream()
        
        let reassembler = PacketReassemblyEngine()
        let events = await reassembler.ingestAndExtractEvents(fullNightStream)
        assert(events.count == 190, "Expected 190 night events, got \(events.count)")
        
        let db = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: db)
        
        try await coordinator.processEvents(events)
        
        let processed = await coordinator.eventsProcessedCount
        assert(processed == 190, "Coordinator should process all 190 events")
        
        let anchorUnix = await coordinator.anchorUnixSeconds
        assert(anchorUnix != nil && anchorUnix! > 1_700_000_000, "Coordinator must record modern 0x42 Unix anchor")
        
        let allBiometrics = try await db.fetchBiometrics(from: 0, to: Int64.max)
        assert(allBiometrics.count == 84, "Expected 84 5-minute biometric intervals in DB")
        assert(allBiometrics[0].timestamp == Int64(anchorUnix!) * 1000, "First biometric timestamp must match 0x42 anchor")
        
        let allTemps = try await db.fetchTemperature(from: 0, to: Int64.max)
        assert(allTemps.count == 84, "Expected 84 temperature records in DB")
        
        let allRaw = try await db.fetchRawPackets(limit: 500)
        assert(allRaw.count == 190, "All 190 raw event frames must be losslessly stored")
    }
    
    await runTest("SyncCoordinator stream subscription lifecycle") {
        let db = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: db)
        
        var continuation: AsyncStream<RingEvent>.Continuation?
        let stream = AsyncStream<RingEvent> { continuation = $0 }
        
        await coordinator.startSync(from: stream)
        let isSyncing = await coordinator.isSyncing
        assert(isSyncing == true, "Coordinator should be syncing")
        
        let testEvent = RingEvent(
            tag: 0x5D,
            name: "hrv_event",
            timestampDeciseconds: 500000,
            rawBody: Data([56, 68]),
            payload: .hrv(samples: [HRVSample(averageHeartRateBpm: 56, averageRmssdMs: 68)])
        )
        continuation?.yield(testEvent)
        continuation?.finish()
        
        // Give background Task time to process yielded event
        try await Task.sleep(nanoseconds: 50_000_000)
        
        await coordinator.stopSync()
        let finalSyncing = await coordinator.isSyncing
        assert(finalSyncing == false, "Coordinator should be stopped")
        
        let count = await coordinator.eventsProcessedCount
        assert(count == 1, "Yielded event should be processed")
    }
    
    // MARK: - DailyEvaluationEngine & End-to-End Evaluation Pipeline
    print("\n--- [9] DailyEvaluationEngine & End-to-End Evaluation Pipeline ---")
    
    await runTest("DatabaseService targeted queries for evaluations and sleep sessions") {
        let db = try DatabaseService(inMemory: true)
        
        let eval1 = DailyEvaluationRecord(
            evaluationDate: "2026-05-08",
            readinessScore: 88,
            sleepScore: 92,
            rhrBaseline: 52.0,
            hrvBaseline: 65.0,
            generatedAt: 1000
        )
        let eval2 = DailyEvaluationRecord(
            evaluationDate: "2026-05-09",
            readinessScore: 84,
            sleepScore: 78,
            rhrBaseline: 53.0,
            hrvBaseline: 62.0,
            generatedAt: 2000
        )
        try await db.saveDailyEvaluation(eval1)
        try await db.saveDailyEvaluation(eval2)
        
        let fetchedExact = try await db.fetchDailyEvaluation(for: "2026-05-08")
        assert(fetchedExact?.evaluationDate == "2026-05-08")
        assert(fetchedExact?.readinessScore == 88)
        
        let fetchedBefore = try await db.fetchLatestDailyEvaluation(before: "2026-05-09")
        assert(fetchedBefore?.evaluationDate == "2026-05-08")
        
        let fetchedLatest = try await db.fetchLatestDailyEvaluation(before: nil)
        assert(fetchedLatest?.evaluationDate == "2026-05-09")
        
        let episode = SleepEpisodeRecord(
            sessionId: "session_123",
            startTime: 10000,
            endTime: 35200,
            durationSeconds: 25200,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12600,
            awakeSeconds: 1800,
            lowestHeartRate: 48,
            averageHeartRate: 52.0,
            averageRmssd: 68.0,
            temperatureDeviation: 0.05
        )
        try await db.saveSleepEpisode(episode)
        
        let fetchedEp = try await db.fetchSleepEpisode(sessionId: "session_123")
        assert(fetchedEp?.sessionId == "session_123")
        assert(fetchedEp?.lowestHeartRate == 48)
        
        let latestEp = try await db.fetchLatestSleepEpisode()
        assert(latestEp?.sessionId == "session_123")
    }
    
    await runTest("DailyEvaluationEngine correlates biometrics, temperature, and computes scores") {
        let db = try DatabaseService(inMemory: true)
        let engine = DailyEvaluationEngine(database: db)
        
        let startMs: Int64 = 1715000000000
        let endMs: Int64 = startMs + (28800 * 1000) // 8 hours later
        
        // Initial sleep episode without correlated metrics
        let initialEpisode = SleepEpisodeRecord(
            sessionId: "sleep_session_1",
            startTime: startMs,
            endTime: endMs,
            durationSeconds: 28800,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 6000,
            remSleepSeconds: 6000,
            lightSleepSeconds: 14400,
            awakeSeconds: 2400,
            lowestHeartRate: 0,
            averageHeartRate: 0.0,
            averageRmssd: 0.0,
            temperatureDeviation: 0.0
        )
        try await db.saveSleepEpisode(initialEpisode)
        
        // Insert nocturnal biometrics within sleep window
        let samples: [BiometricSampleRecord] = [
            BiometricSampleRecord(timestamp: startMs + 1000, heartRateBpm: 54.0, rmssdMs: 70.0, motionIntensity: 0.01, ppgSignalQuality: 1.0),
            BiometricSampleRecord(timestamp: startMs + 300000, heartRateBpm: 48.0, rmssdMs: 82.0, motionIntensity: 0.01, ppgSignalQuality: 1.0),
            BiometricSampleRecord(timestamp: startMs + 600000, heartRateBpm: 52.0, rmssdMs: 76.0, motionIntensity: 0.02, ppgSignalQuality: 1.0)
        ]
        try await db.saveBiometricSamples(samples)
        
        // Insert temperature telemetry within sleep window
        let temps: [TemperatureTelemetryRecord] = [
            TemperatureTelemetryRecord(timestamp: startMs + 1000, rawCelsius: 33.6, baselineOffsetCelsius: 0.15),
            TemperatureTelemetryRecord(timestamp: startMs + 300000, rawCelsius: 33.7, baselineOffsetCelsius: 0.25)
        ]
        try await db.saveTemperatureRecords(temps)
        
        // Evaluate
        let (maybeEvaluation, updatedEpisode) = try await engine.evaluateSleepSession(initialEpisode)
        assert(maybeEvaluation != nil, "8-hour primary sleep episode must produce a DailyEvaluationRecord")
        let evaluation = maybeEvaluation!
        
        // Verify biometric correlation
        assert(updatedEpisode.lowestHeartRate == 48, "Lowest HR should be 48 bpm")
        assert(abs(updatedEpisode.averageHeartRate - 51.33) < 0.1, "Average HR should be ~51.33")
        assert(abs(updatedEpisode.averageRmssd - 76.0) < 0.1, "Average RMSSD should be 76.0 ms")
        assert(abs(updatedEpisode.temperatureDeviation) < 0.01, "First night establishes rolling thermal EMA baseline (deviation ~0.0 C)")
        assert(abs((evaluation.temperatureBaseline ?? 0.0) - 33.65) < 0.01, "First night temperature baseline should be mean raw temp (33.65 C)")
        
        // Verify scores & baselines
        assert(evaluation.sleepScore == 100, "8 hours, 90% efficiency, >90m deep/REM must achieve Sleep Score 100")
        assert(evaluation.readinessScore >= 95, "Optimal biometrics should yield readiness >= 95")
        assert(evaluation.rhrBaseline == 48.0, "First night RHR baseline should be 48.0")
        assert(abs(evaluation.hrvBaseline - 76.0) < 0.1, "First night HRV baseline should be 76.0")
    }
    
    await runTest("DailyEvaluationEngine multi-day baseline tracking and non-copied prior AI synthesis") {
        let db = try DatabaseService(inMemory: true)
        let engine = DailyEvaluationEngine(database: db)
        let utc = TimeZone(identifier: "UTC")!
        
        // Day 1: 2024-05-08 (ended at 07:00 UTC)
        let day1End: Int64 = 1715151600000 // 2024-05-08 07:00:00 UTC
        let day1Start: Int64 = day1End - (28800 * 1000)
        let day1Episode = SleepEpisodeRecord(
            sessionId: "night_1",
            startTime: day1Start,
            endTime: day1End,
            durationSeconds: 28800,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 15600,
            awakeSeconds: 2400,
            lowestHeartRate: 0,
            averageHeartRate: 0.0,
            averageRmssd: 0.0,
            temperatureDeviation: 0.0
        )
        try await db.saveSleepEpisode(day1Episode)
        try await db.saveBiometricSamples([
            BiometricSampleRecord(timestamp: day1Start + 1000, heartRateBpm: 50.0, rmssdMs: 70.0, motionIntensity: 0.0, ppgSignalQuality: 1.0)
        ])
        try await db.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: day1Start + 1000, rawCelsius: 33.4, baselineOffsetCelsius: 0.4)
        ])
        let (maybeEval1, _) = try await engine.evaluateSleepSession(day1Episode, timeZone: utc)
        assert(maybeEval1 != nil, "Day 1 primary sleep must produce a DailyEvaluationRecord")
        let eval1 = maybeEval1!
        assert(eval1.evaluationDate == "2024-05-08")
        assert(eval1.rhrBaseline == 50.0)
        assert(eval1.hrvBaseline == 70.0)
        assert(abs((eval1.temperatureBaseline ?? 0.0) - 33.4) < 0.01)
        
        // Persist AI coaching synthesis on Day 1
        let day1WithAI = DailyEvaluationRecord(
            evaluationDate: eval1.evaluationDate,
            readinessScore: eval1.readinessScore,
            sleepScore: eval1.sleepScore,
            rhrBaseline: eval1.rhrBaseline,
            hrvBaseline: eval1.hrvBaseline,
            temperatureBaseline: eval1.temperatureBaseline,
            aiSynthesisMarkdown: "Day 1 unique AI synthesis.",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: eval1.generatedAt
        )
        try await db.saveDailyEvaluation(day1WithAI)
        
        // Re-evaluating Day 1 must preserve Day 1's own AI text
        let (maybeDay1Reevaluated, _) = try await engine.evaluateSleepSession(day1Episode, timeZone: utc)
        assert(maybeDay1Reevaluated != nil, "Day 1 re-evaluation must return a DailyEvaluationRecord")
        let day1Reevaluated = maybeDay1Reevaluated!
        assert(day1Reevaluated.aiSynthesisMarkdown == "Day 1 unique AI synthesis.", "Same-day re-evaluation must preserve today's AI synthesis")
        assert(day1Reevaluated.aiModelTag == "simulated-mock-v0.1")
        
        // Day 2: 2024-05-09 (ended at 07:00 UTC, slightly elevated RHR 56 bpm, lower HRV 55 ms, +0.60 C temp rise)
        let day2End: Int64 = day1End + (86400 * 1000)
        let day2Start: Int64 = day2End - (28800 * 1000)
        let day2Episode = SleepEpisodeRecord(
            sessionId: "night_2",
            startTime: day2Start,
            endTime: day2End,
            durationSeconds: 28800,
            efficiencyRatio: 0.88,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 15600,
            awakeSeconds: 2400,
            lowestHeartRate: 0,
            averageHeartRate: 0.0,
            averageRmssd: 0.0,
            temperatureDeviation: 0.0
        )
        try await db.saveSleepEpisode(day2Episode)
        try await db.saveBiometricSamples([
            BiometricSampleRecord(timestamp: day2Start + 1000, heartRateBpm: 56.0, rmssdMs: 55.0, motionIntensity: 0.0, ppgSignalQuality: 1.0)
        ])
        try await db.saveTemperatureRecords([
            TemperatureTelemetryRecord(timestamp: day2Start + 1000, rawCelsius: 34.0, baselineOffsetCelsius: 1.0)
        ])
        let (maybeEval2, updatedDay2Ep) = try await engine.evaluateSleepSession(day2Episode, timeZone: utc)
        assert(maybeEval2 != nil, "Day 2 primary sleep must produce a DailyEvaluationRecord")
        let eval2 = maybeEval2!
        assert(eval2.evaluationDate == "2024-05-09")
        assert(eval2.aiSynthesisMarkdown == nil, "Day 2 evaluation must NOT copy yesterday's AI synthesis")
        assert(eval2.aiModelTag == nil, "Day 2 evaluation must NOT copy yesterday's AI model tag")
        assert(abs(updatedDay2Ep.temperatureDeviation - 0.60) < 0.01, "Day 2 thermal deviation should be +0.60 C vs Day 1 EMA baseline")
        
        // Verify 14-day EMA update: alpha = 2/15 = 0.13333
        let alpha = 2.0 / 15.0
        let expectedRhr = (56.0 * alpha) + (50.0 * (1.0 - alpha))
        let expectedHrv = (55.0 * alpha) + (70.0 * (1.0 - alpha))
        assert(abs(eval2.rhrBaseline - expectedRhr) < 0.001, "RHR baseline should update according to 14-day EMA")
        assert(abs(eval2.hrvBaseline - expectedHrv) < 0.001, "HRV baseline should update according to 14-day EMA")
        
        // Readiness penalty due to elevated RHR, suppressed HRV, and thermal strain
        assert(eval2.readinessScore < eval1.readinessScore, "Readiness score should drop on physiological strain")
    }
    
    await runTest("End-to-End Pipeline: Synthetic night ingestion automatically evaluates scores and baselines in SQLite") {
        let generator = MockDataGenerator()
        let fullNightStream = generator.generateFullNightStream()
        
        let reassembler = PacketReassemblyEngine()
        let events = await reassembler.ingestAndExtractEvents(fullNightStream)
        assert(events.count == 190, "Expected 190 synthetic night events")
        
        let db = try DatabaseService(inMemory: true)
        let coordinator = SyncCoordinator(database: db)
        
        // Process entire 190-event night history stream
        try await coordinator.processEvents(events)
        
        // Verify sleep episode consolidation: 21 four-stage packets (84 epochs) consolidated into 1 7-hour session
        let episodes = try await db.fetchSleepEpisodes(from: 0, to: Int64.max)
        assert(episodes.count == 1, "21 four-stage packets must consolidate into 1 episode")
        let episode = episodes[0]
        assert(episode.durationSeconds == 25200, "Duration should be 25,200s (7 hours)")
        assert(episode.deepSleepSeconds == 6000, "Expected 100 min (6000s) deep sleep")
        assert(episode.remSleepSeconds == 6000, "Expected 100 min (6000s) REM sleep")
        assert(episode.lightSleepSeconds == 11700, "Expected 195 min (11700s) light sleep")
        assert(episode.awakeSeconds == 1500, "Expected 25 min (1500s) awake")
        assert(episode.sleepStages?.count == 84, "Expected 84 persisted hardware sleep stages")
        assert(episode.lowestHeartRate == 50, "Lowest heart rate should be 50 bpm (from generator: 50 + (i % 8))")
        assert(episode.averageRmssd > 60.0, "Average RMSSD should be > 60 ms")
        assert(abs(episode.temperatureDeviation) < 0.01, "First night establishes baseline so thermal deviation should be ~0.0 C")
        
        // Verify daily evaluation was automatically generated for today's wake date (NOT 1975)
        let evaluations = try await db.fetchLatestDailyEvaluations(limit: 5)
        assert(evaluations.count == 1, "Exactly 1 daily evaluation record must be generated")
        let eval = evaluations[0]
        let expectedTodayDate = DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: Int64(Date().timeIntervalSince1970 * 1000))
        assert(eval.evaluationDate == expectedTodayDate, "Evaluation date should match today (\(expectedTodayDate)), got \(eval.evaluationDate)")
        assert((eval.temperatureBaseline ?? 0.0) > 33.0, "Rolling temperature baseline must be initialized")
        assert(eval.sleepScore >= 95, "Sleep score for 7h sleep with healthy stages should be >= 95, got \(eval.sleepScore)")
        assert(eval.readinessScore >= 90, "Readiness score should be high for nominal synthetic vitals, got \(eval.readinessScore)")
        assert(eval.rhrBaseline == 50.0, "Initial RHR baseline should match night RHR of 50.0")
        assert(eval.hrvBaseline > 60.0, "Initial HRV baseline should match night HRV")
    }
    
    // MARK: - Edge AI Engine (LLMInferenceService & Prompt Pipeline)
    print("\n--- [10] Edge AI Engine (LLMInferenceService & Prompt Pipeline) ---")
    
    await runTest("PromptBuilder formats valid Llama-3.2 instruct template with biometric table") {
        let eval = DailyEvaluationRecord(
            evaluationDate: "2026-05-08",
            readinessScore: 62,
            sleepScore: 74,
            rhrBaseline: 52.0,
            hrvBaseline: 65.0,
            generatedAt: 1000
        )
        let episode = SleepEpisodeRecord(
            sessionId: "night_session_test",
            startTime: 1000,
            endTime: 26200000,
            durationSeconds: 26200,
            efficiencyRatio: 0.88,
            deepSleepSeconds: 4200, // 70 min (<90 min)
            remSleepSeconds: 4800,  // 80 min (<90 min)
            lightSleepSeconds: 15400,
            awakeSeconds: 1800,
            lowestHeartRate: 58,    // elevated vs baseline 52
            averageHeartRate: 61.0,
            averageRmssd: 44.0,     // suppressed vs baseline 65
            temperatureDeviation: 0.55 // elevated
        )
        let prompt = PromptBuilder.buildPrompt(evaluation: eval, episode: episode)
        
        assert(PromptBuilder.validatePromptStructure(prompt), "Prompt must conform to structure validator")
        assert(prompt.hasPrefix("<|begin_of_text|><|start_header_id|>system<|end_header_id|>"), "Prompt must start with Llama-3.2 BOS and system header")
        assert(prompt.contains("<|start_header_id|>assistant<|end_header_id|>"), "Prompt must terminate ready for assistant generation")
        assert(prompt.contains("| Resting Heart Rate (RHR) | 58 bpm | 52 bpm | Elevated (+6 bpm) |"))
        assert(prompt.contains("| Sleep Efficiency | 88.0% | 85% (Target) | Optimal (+3.0%) |"))
        assert(prompt.contains("Suppressed"), "HRV should be labeled as suppressed")
        assert(prompt.contains("Elevated (Strain)"), "Thermal deviation >= +0.50 should indicate strain")
        
        // Verify nil episode renders N/A rather than fabricated zeros
        let nilEpisodePrompt = PromptBuilder.buildPrompt(evaluation: eval, episode: nil)
        assert(PromptBuilder.validatePromptStructure(nilEpisodePrompt), "Nil-episode prompt must still pass structure validator")
        assert(nilEpisodePrompt.contains("N/A (No sleep episode synced)"), "Nil episode must render N/A placeholder")
        assert(nilEpisodePrompt.contains("Unavailable"), "Nil episode deltas must render Unavailable")
        assert(!nilEpisodePrompt.contains("0h 0m"), "Nil episode must not fabricate 0h 0m duration")
        assert(!nilEpisodePrompt.contains("Deficit (-420m)"), "Nil episode must not fabricate -420m deficit")
    }
    
    await runTest("PromptBuilder system prompt enforces non-diagnostic constraints and 3-paragraph format") {
        let systemPrompt = PromptBuilder.systemPrompt
        assert(systemPrompt.contains("without diagnostic claims or clinical hedging"), "System prompt must forbid diagnostic claims")
        assert(systemPrompt.contains("1. Autonomic Load"), "Must require Autonomic Load paragraph")
        assert(systemPrompt.contains("2. Sleep Architecture"), "Must require Sleep Architecture paragraph")
        assert(systemPrompt.contains("3. Actionable Recovery Protocol"), "Must require Actionable Protocol paragraph")
        assert(systemPrompt.contains("under 140 words"), "Must specify word limit under 140 words")
    }
    
    await runTest("MockInferenceBackend lifecycle management and honest simulated metadata") {
        let backend = MockInferenceBackend(isLoadedInitially: false)
        assert(backend.modelTag == "simulated-mock-v0.1", "MockInferenceBackend modelTag must be simulated-mock-v0.1")
        assert(backend.isSimulated == true, "MockInferenceBackend must honestly declare isSimulated == true")
        assert(backend.backendDisplayName.contains("Simulated AI"), "Display name must clearly label Simulated AI")
        let initialLoaded = await backend.isLoaded
        assert(!initialLoaded, "Backend should initially not be loaded")
        
        do {
            _ = try await backend.generate(prompt: "test")
            fatalError("Should throw modelNotLoaded")
        } catch let err as InferenceError {
            assert(err == .modelNotLoaded, "Expected modelNotLoaded error")
        }
        
        try await backend.loadModel(at: "Models/mock.gguf")
        let loadedState = await backend.isLoaded
        assert(loadedState, "Backend should be loaded after loadModel")
        
        await backend.unloadModel()
        let unloadedState = await backend.isLoaded
        assert(!unloadedState, "Backend should be unloaded after unloadModel")
    }
    
    await runTest("LLMInferenceService foreground Jetsam safety gate and isBusy throw recovery") {
        let backend = MockInferenceBackend(isLoadedInitially: false)
        let db = try DatabaseService(inMemory: true)
        
        // Background state
        let service = LLMInferenceService(backend: backend, database: db, isForeground: false)
        let isFg = await service.isForeground
        assert(!isFg, "Service should be marked background")
        
        // Model loading should be blocked in background
        do {
            try await service.loadModel(at: "Models/mock.gguf")
            fatalError("Background loadModel should be rejected")
        } catch let err as InferenceError {
            assert(err == .backgroundExecutionBlocked, "Expected backgroundExecutionBlocked on loadModel")
        }
        
        // Synthesis should be blocked in background
        do {
            _ = try await service.synthesizeDailyRecovery(for: "2026-05-08")
            fatalError("Background synthesis should be rejected")
        } catch let err as InferenceError {
            assert(err == .backgroundExecutionBlocked, "Expected backgroundExecutionBlocked error")
        }
        
        // Custom prompt streaming should also be blocked in background
        do {
            _ = try await service.streamCustomPrompt("test")
            fatalError("Background prompt should be rejected")
        } catch let err as InferenceError {
            assert(err == .backgroundExecutionBlocked, "Expected backgroundExecutionBlocked error")
        }
        
        // Restore foreground and verify isBusy recovers cleanly after backend throws .modelNotLoaded
        await service.setForeground(true)
        let restoredFg = await service.isForeground
        assert(restoredFg, "Service should now be foreground")
        
        do {
            _ = try await service.streamCustomPrompt("test while unloaded")
            fatalError("Expected modelNotLoaded when backend is unloaded")
        } catch let err as InferenceError {
            assert(err == .modelNotLoaded, "Expected modelNotLoaded error")
        }
        let busyAfterThrow = await service.isBusy
        assert(!busyAfterThrow, "isBusy must reset to false after backend.generate throws")
        
        // Subsequent load + stream must succeed without .serviceBusy deadlock
        try await service.loadModel(at: "Models/mock.gguf")
        let recoveredStream = try await service.streamCustomPrompt("Computed Biometric Status: Optimal Recovery")
        var recoveredText = ""
        for await token in recoveredStream {
            recoveredText.append(token)
        }
        assert(!recoveredText.isEmpty, "Service must recover and stream cleanly after prior throw")
        let busyAfterRecovery = await service.isBusy
        assert(!busyAfterRecovery, "isBusy must be false immediately after stream finishes")
    }
    
    await runTest("LLMInferenceService token streaming and output formatting (<140 words, 3 paragraphs)") {
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let service = LLMInferenceService(backend: backend, isForeground: true)
        
        let stream = try await service.streamCustomPrompt("Computed Biometric Status: Critical Recovery")
        var accumulated = ""
        var tokenCount = 0
        
        for await token in stream {
            accumulated.append(token)
            tokenCount += 1
        }
        
        assert(tokenCount > 5, "Stream should yield multiple tokens")
        assert(!accumulated.isEmpty, "Accumulated text must not be empty")
        
        // Check paragraph count (3 paragraphs separated by \n\n)
        let paragraphs = accumulated.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        assert(paragraphs.count == 3, "Output must contain exactly 3 paragraphs, got \(paragraphs.count)")
        
        // Check word count constraint (<140 words)
        let words = accumulated.split(whereSeparator: { $0.isWhitespace })
        assert(words.count < 140, "Word count must be under 140 words, got \(words.count)")
        
        // Check non-diagnostic tone
        assert(!accumulated.contains("diagnose") && !accumulated.contains("disease"), "Output must not contain clinical diagnostic claims")
    }
    
    await runTest("End-to-End Edge AI Synthesis Pipeline with SQLite WAL") {
        let db = try DatabaseService(inMemory: true)
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let service = LLMInferenceService(backend: backend, database: db, isForeground: true)
        
        let evalDate = "2026-05-08"
        let evalRecord = DailyEvaluationRecord(
            evaluationDate: evalDate,
            readinessScore: 82,
            sleepScore: 90,
            rhrBaseline: 51.0,
            hrvBaseline: 64.0,
            aiSynthesisMarkdown: nil, // initially ungenerated
            aiModelTag: nil,
            generatedAt: 1000
        )
        try await db.saveDailyEvaluation(evalRecord)
        
        // Execute synthesis
        let stream = try await service.synthesizeDailyRecovery(for: evalDate)
        var tokenBuffer = ""
        for await token in stream {
            tokenBuffer.append(token)
        }
        
        assert(!tokenBuffer.isEmpty, "Stream must deliver generated text")
        
        // Persisted BEFORE continuation.finish() — no Task.sleep needed!
        let busyAfterFinish = await service.isBusy
        assert(!busyAfterFinish, "isBusy must be false immediately upon stream completion")
        
        // Fetch updated evaluation record from SQLite immediately
        let updatedEval = try await db.fetchDailyEvaluation(for: evalDate)
        assert(updatedEval?.aiSynthesisMarkdown != nil, "aiSynthesisMarkdown must be populated in SQLite immediately after stream finish")
        assert(updatedEval?.aiSynthesisMarkdown == tokenBuffer, "Persisted markdown must match streamed tokens")
        assert(updatedEval?.aiModelTag == "simulated-mock-v0.1", "aiModelTag must match simulated-mock-v0.1")
        assert(updatedEval?.aiModelTag == backend.modelTag, "aiModelTag must match backend modelTag")
    }
    
    await runTest("LlamaCppBackend weight file validation") {
        let backend = LlamaCppBackend()
        assert(backend.isSimulated == true, "Phase 6A LlamaCppBackend stub must report isSimulated == true")
        let isInitiallyLoaded = await backend.isLoaded
        assert(!isInitiallyLoaded)
        
        do {
            try await backend.loadModel(at: "/nonexistent/path/model.gguf")
            fatalError("Should fail for nonexistent model path")
        } catch let err as InferenceError {
            if case .modelLoadFailed(let msg) = err {
                assert(msg.contains("does not exist"))
            } else {
                fatalError("Unexpected error type: \(err)")
            }
        }
    }
    
    // MARK: - [11] Native SwiftUI ViewModels & Presentation Logic
    print("\n--- [11] Native SwiftUI ViewModels & Presentation Logic ---")
    
    await runTest("Theme physiological recovery palette and tier title mapping") {
        // Test score tier titles
        assert(Theme.scoreTierTitle(for: 95) == "Optimal Recovery")
        assert(Theme.scoreTierTitle(for: 85) == "Optimal Recovery")
        assert(Theme.scoreTierTitle(for: 80) == "Good Recovery")
        assert(Theme.scoreTierTitle(for: 70) == "Good Recovery")
        assert(Theme.scoreTierTitle(for: 65) == "Moderate Strain")
        assert(Theme.scoreTierTitle(for: 55) == "Moderate Strain")
        assert(Theme.scoreTierTitle(for: 50) == "Critical Recovery")
        assert(Theme.scoreTierTitle(for: 20) == "Critical Recovery")
        
        // Test sleep tier titles
        assert(Theme.sleepTierTitle(for: 90) == "Optimal Sleep")
        assert(Theme.sleepTierTitle(for: 75) == "Good Rest")
        assert(Theme.sleepTierTitle(for: 60) == "Fair Rest")
        assert(Theme.sleepTierTitle(for: 40) == "Fragmented Sleep")
        
        // Test HypnogramEpoch stage mapping
        let now = Date()
        let deepEpoch = HypnogramEpoch(timestamp: now, stage: .deep)
        let lightEpoch = HypnogramEpoch(timestamp: now, stage: .light)
        let remEpoch = HypnogramEpoch(timestamp: now, stage: .rem)
        let awakeEpoch = HypnogramEpoch(timestamp: now, stage: .awake)
        
        assert(deepEpoch.stageIndex == 0)
        assert(lightEpoch.stageIndex == 1)
        assert(remEpoch.stageIndex == 2)
        assert(awakeEpoch.stageIndex == 3)
        assert(deepEpoch.stageTitle == "Deep Sleep")
        assert(remEpoch.stageTitle == "REM Sleep")
    }
    
    await runTest("DashboardViewModel empty state and live evaluation binding") {
        let db = try DatabaseService(inMemory: true)
        let vm = DashboardViewModel(database: db)
        
        // Verify initial empty state
        assert(vm.readinessScore == 0)
        assert(!vm.hasEvaluation)
        
        await vm.refresh(for: "2026-05-15")
        assert(!vm.hasEvaluation)
        assert(vm.readinessTitle == "Pair Ring to Begin")
        
        // Seed evaluation record into SQLite
        let eval = DailyEvaluationRecord(
            evaluationDate: "2026-05-15",
            readinessScore: 88,
            sleepScore: 85,
            rhrBaseline: 52.0,
            hrvBaseline: 65.0,
            aiSynthesisMarkdown: nil,
            aiModelTag: nil,
            generatedAt: 1000
        )
        try await db.saveDailyEvaluation(eval)
        
        // Update vitals on ViewModel
        vm.updateVitals(rhr: 50, hrv: 70, efficiency: 90, temp: -0.1)
        
        // Refresh with target date
        await vm.refresh(for: "2026-05-15")
        
        assert(vm.hasEvaluation)
        assert(vm.readinessScore == 88)
        assert(vm.readinessTitle == "Optimal Recovery")
        assert(vm.rhrBaseline == 52)
        assert(vm.hrvBaseline == 65)
        assert(vm.rhrDeltaString == "-2 bpm")
        assert(vm.rhrStatus == .optimal)
        assert(vm.sleepEfficiencyStatus == .optimal)
        
        // Test BLE state update and telemetry
        vm.updateBLEState(.connected(authenticated: true), battery: 94)
        assert(vm.bleState == .connected(authenticated: true))
        assert(vm.ringBattery == 94)
        vm.updateTelemetry(RingTelemetry(batteryPercent: 87, firmwareVersion: "3.0.1"))
        assert(vm.batteryPercent == 87)
    }
    
    await runTest("DashboardViewModel loads real SleepEpisodeRecord vitals from SQLite") {
        let db = try DatabaseService(inMemory: true)
        let vm = DashboardViewModel(database: db)
        
        // Seed both evaluation and date-matched SleepEpisodeRecord for today's local morning wake time
        let wakeDate = Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: Date()) ?? Date()
        let endMs = Int64(wakeDate.timeIntervalSince1970 * 1000)
        let startMs = endMs - (25_200 * 1000)
        let evalDate = DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: endMs)
        
        let episode = SleepEpisodeRecord(
            sessionId: "dashboard_vitals_ep",
            startTime: startMs,
            endTime: endMs,
            durationSeconds: 25_200,
            efficiencyRatio: 0.91,
            deepSleepSeconds: 5400,
            remSleepSeconds: 5400,
            lightSleepSeconds: 12_600,
            awakeSeconds: 1800,
            lowestHeartRate: 49,
            averageHeartRate: 53.0,
            averageRmssd: 74.0,
            temperatureDeviation: -0.12
        )
        try await db.saveSleepEpisode(episode)
        
        let eval = DailyEvaluationRecord(
            evaluationDate: evalDate,
            readinessScore: 91,
            sleepScore: 94,
            rhrBaseline: 52.0,
            hrvBaseline: 64.0,
            generatedAt: endMs
        )
        try await db.saveDailyEvaluation(eval)
        
        // Refresh directly from SQLite without calling updateVitals
        await vm.refresh(for: evalDate)
        
        assert(vm.hasEvaluation)
        assert(vm.evaluationDate == evalDate)
        assert(vm.rhrValue == 49, "Expected RHR 49 loaded from SleepEpisodeRecord, got \(vm.rhrValue)")
        assert(vm.hrvValue == 74, "Expected HRV 74 loaded from SleepEpisodeRecord, got \(vm.hrvValue)")
        assert(vm.sleepEfficiencyPct == 91, "Expected 91% efficiency loaded from SleepEpisodeRecord, got \(vm.sleepEfficiencyPct)")
        assert(abs(vm.tempDeviation - (-0.12)) < 0.001, "Expected -0.12 C temp deviation loaded from SleepEpisodeRecord")
        assert(vm.rhrDeltaString == "-3 bpm")
        assert(vm.rhrStatus == .optimal)
        assert(vm.sleepEfficiencyStatus == .optimal)
    }
    
    await runTest("SleepViewModel hardware sleep stages and heuristic fallback staging") {
        let db = try DatabaseService(inMemory: true)
        let vm = SleepViewModel(database: db)
        
        // Initial empty state
        assert(!vm.hasSleepSession)
        assert(vm.sleepScore == 0)
        assert(vm.hypnogramEpochs.isEmpty)
        
        // Seed a realistic sleep episode WITHOUT hardware stages -> exercises heuristic fallback
        let episode = SleepEpisodeRecord(
            sessionId: "sleep_test_1",
            startTime: 100_000,
            endTime: 128_800,
            durationSeconds: 28800, // 8 hours
            efficiencyRatio: 0.90,
            deepSleepSeconds: 7200, // 2 hours (25%)
            remSleepSeconds: 5760,  // 1.6 hours (20%)
            lightSleepSeconds: 12960,
            awakeSeconds: 2880,
            lowestHeartRate: 46,
            averageHeartRate: 50.0,
            averageRmssd: 72.0,
            temperatureDeviation: -0.08
        )
        try await db.saveSleepEpisode(episode)
        
        // Seed biometric samples with varying HR and motion to test heuristic stage classification:
        // Baseline RHR = 50.0
        // Sample 1: motion 0.40 (> 0.30) -> .awake
        // Sample 2: HR 45 (<= 50 * 0.95), motion 0.02 (< 0.05) -> .deep
        // Sample 3: HR 55 (> 50 * 1.05), motion 0.10 (< 0.15) -> .rem
        // Sample 4: HR 50, motion 0.10 -> .light
        let samples = [
            BiometricSampleRecord(timestamp: 105_000, heartRateBpm: 60.0, rmssdMs: 40.0, motionIntensity: 0.40, ppgSignalQuality: 0.95),
            BiometricSampleRecord(timestamp: 110_000, heartRateBpm: 45.0, rmssdMs: 80.0, motionIntensity: 0.02, ppgSignalQuality: 0.98),
            BiometricSampleRecord(timestamp: 115_000, heartRateBpm: 55.0, rmssdMs: 65.0, motionIntensity: 0.10, ppgSignalQuality: 0.96),
            BiometricSampleRecord(timestamp: 120_000, heartRateBpm: 50.0, rmssdMs: 70.0, motionIntensity: 0.10, ppgSignalQuality: 0.97)
        ]
        try await db.saveBiometricSamples(samples)
        
        await vm.loadLatestSleep()
        
        assert(vm.hasSleepSession)
        assert(!vm.isUsingHardwareStages, "Fallback heuristic staging should set isUsingHardwareStages == false")
        assert(vm.durationString == "8h 0m")
        assert(vm.efficiencyPercentage == 90)
        assert(vm.sleepScore >= 80, "Expected high sleep score for 8h sleep and 90% efficiency, got \(vm.sleepScore)")
        assert(vm.hypnogramEpochs.count == 4, "Expected 4 epochs, got \(vm.hypnogramEpochs.count)")
        assert(vm.hypnogramEpochs[0].stage == .awake, "Epoch 0 should be awake")
        assert(vm.hypnogramEpochs[1].stage == .deep, "Epoch 1 should be deep")
        assert(vm.hypnogramEpochs[2].stage == .rem, "Epoch 2 should be rem")
        assert(vm.hypnogramEpochs[3].stage == .light, "Epoch 3 should be light")
        
        // Seed a newer episode WITH persisted hardware sleep stages -> exercises hardware hypnogram path
        let hwEpisode = SleepEpisodeRecord(
            sessionId: "sleep_hw_2",
            startTime: 200_000,
            endTime: 201_200_000,
            durationSeconds: 1200,
            efficiencyRatio: 0.75,
            deepSleepSeconds: 300,
            remSleepSeconds: 300,
            lightSleepSeconds: 300,
            awakeSeconds: 300,
            lowestHeartRate: 50,
            averageHeartRate: 52.0,
            averageRmssd: 68.0,
            temperatureDeviation: 0.0,
            sleepStages: [.deep, .light, .rem, .awake]
        )
        try await db.saveSleepEpisode(hwEpisode)
        await vm.refresh()
        assert(vm.isUsingHardwareStages, "Persisted sleepStages must activate hardware hypnogram path")
        assert(vm.hypnogramEpochs.map(\.stage) == [.deep, .light, .rem, .awake])
    }
    
    await runTest("CoachViewModel synthesis state transitions, simulated AI labeling, and streaming consumption") {
        let db = try DatabaseService(inMemory: true)
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let inferenceService = LLMInferenceService(backend: backend, database: db, isForeground: true)
        let vm = CoachViewModel(database: db, inferenceService: inferenceService)
        
        let eval = DailyEvaluationRecord(
            evaluationDate: "2026-05-15",
            readinessScore: 82,
            sleepScore: 90,
            rhrBaseline: 51.0,
            hrvBaseline: 64.0,
            aiSynthesisMarkdown: nil,
            aiModelTag: nil,
            generatedAt: 1000
        )
        try await db.saveDailyEvaluation(eval)
        
        await vm.loadTodaySynthesis(date: "2026-05-15")
        assert(vm.hasEvaluation)
        assert(vm.isSimulated == true, "CoachViewModel must reflect simulated mock backend")
        assert(vm.modelTag == "simulated-mock-v0.1")
        assert(vm.backendDisplayName.contains("Simulated AI"))
        assert(vm.isModelLoaded == true)
        assert(vm.synthesisText.isEmpty)
        assert(!vm.isGenerating)
        assert(vm.errorMessage == nil)
        
        // Trigger live generation
        await vm.generateSynthesis()
        assert(!vm.isGenerating)
        assert(!vm.synthesisText.isEmpty)
        assert(vm.errorMessage == nil)
        
        let paragraphs = vm.synthesisText.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        assert(paragraphs.count == 3, "Output should contain 3 paragraphs")
        
        // Test direct synthesis override
        vm.setDirectSynthesis(text: "Direct synthesis test", modelTag: "TestModel")
        assert(vm.synthesisText == "Direct synthesis test")
        assert(vm.modelTag == "TestModel")
    }
    
    await runTest("SettingsViewModel key management, RawTagSummary inspector, honest offline posture, and export") {
        let db = try DatabaseService(inMemory: true)
        let logger = DiagnosticLogger(capacity: 50)
        let backend = MockInferenceBackend(isLoadedInitially: true)
        let inferenceService = LLMInferenceService(backend: backend, database: db, isForeground: true, logger: logger)
        let testKeyStore = KeychainAuthKeyStore(service: "org.openring.testrunner.\(UUID().uuidString)", account: "test_key")
        defer { try? testKeyStore.deleteKey() }
        
        let vm = SettingsViewModel(
            database: db,
            keyStore: testKeyStore,
            inferenceService: inferenceService,
            diagnosticLogger: logger
        )
        
        // Key generation (async)
        let generated = await vm.generateRandomKey()
        assert(generated)
        assert(vm.currentKeyHex.count == 32)
        assert(vm.keyStatusMessage?.contains("pairing key") == true)
        assert(vm.showAlert)
        
        // Key import validation: invalid hex length
        vm.importKeyInput = "deadbeef"
        let invalidImported = await vm.importSecretKey()
        assert(!invalidImported)
        assert(vm.keyStatusMessage?.contains("Invalid key") == true)
        assert(vm.currentKeyHex != "deadbeef")
        
        // Key import validation: valid 32-character hex
        let validKey = "0123456789abcdef0123456789abcdef"
        vm.importKeyInput = validKey
        let validImported = await vm.importSecretKey()
        assert(validImported)
        assert(vm.currentKeyHex == validKey)
        assert(vm.keyStatusMessage?.contains("successfully") == true)
        
        // BLE state & telemetry update
        vm.updateBLEState(.connected(authenticated: true), name: "Oura Ring Gen3 1234", battery: 85)
        assert(vm.bleState == .connected(authenticated: true))
        assert(vm.isConnected)
        assert(vm.connectedRingName == "Oura Ring Gen3 1234")
        assert(vm.ringBatteryLevel == 85)
        vm.updateTelemetry(RingTelemetry(batteryPercent: 87, firmwareVersion: "3.0.1"))
        assert(vm.ringBatteryLevel == 87)
        assert(vm.firmwareVersion == "3.0.1")
        
        // Honest offline-first posture (sandbox audit pending Phase 8)
        assert(!vm.zeroNetworkVerified, "zeroNetworkVerified must honestly report false until Phase 8 audit")
        assert(vm.networkPostureDetail.contains("Offline-First Architecture"))
        
        // Seed samples, evaluations, and raw packets for stats, export, and RawTagSummary inspector
        let sample = BiometricSampleRecord(
            timestamp: 1715000000000,
            heartRateBpm: 58.0,
            rmssdMs: 62.0,
            motionIntensity: 0.05,
            ppgSignalQuality: 0.99
        )
        try await db.saveBiometricSamples([sample])
        
        let eval = DailyEvaluationRecord(
            evaluationDate: "2026-05-15",
            readinessScore: 84,
            sleepScore: 88,
            rhrBaseline: 52.0,
            hrvBaseline: 60.0,
            aiSynthesisMarkdown: "Great recovery status.",
            aiModelTag: "simulated-mock-v0.1",
            generatedAt: 1715000000000
        )
        try await db.saveDailyEvaluation(eval)
        
        try await db.saveRawPackets([
            RawIngestionRecord(receivedTimestamp: 1715000000000, packetType: 0x5D, sequenceId: 1, framePayload: Data([0x36, 0x3E])),
            RawIngestionRecord(receivedTimestamp: 1715000001000, packetType: 0xEE, sequenceId: 2, framePayload: Data([0xCA, 0xFE]))
        ])
        
        await vm.refresh()
        assert(vm.totalBiometricSamples == 1)
        assert(vm.totalDailyEvaluations == 1)
        assert(vm.aiIsSimulated == true)
        assert(vm.aiModelTag == "simulated-mock-v0.1")
        assert(vm.rawTagSummaries.count == 2, "Expected 2 raw tag summaries in SettingsViewModel")
        assert(vm.rawTagSummaries.contains { $0.tag == 0x5D && $0.isRecognized })
        assert(vm.rawTagSummaries.contains { $0.tag == 0xEE && !$0.isRecognized })
        assert(vm.recentRawEvents.count == 2)
        assert(!vm.diagnosticEntries.isEmpty, "Diagnostic logger should contain entries from key operations")
        
        // Test CSV export
        let csv = await vm.exportBiometricsToCSV()
        assert(csv.contains("timestamp_ms,heart_rate_bpm,rmssd_ms,motion_intensity,signal_quality"))
        assert(csv.contains("1715000000000,58.0,62.0,0.05,0.99"))
        assert(vm.exportFormat == "CSV")
        
        // Test JSON export
        let json = await vm.exportEvaluationsToJSON()
        assert(json.contains("\"evaluationDate\" : \"2026-05-15\""))
        assert(json.contains("\"readinessScore\" : 84"))
        assert(json.contains("\"aiModelTag\" : \"simulated-mock-v0.1\""))
        assert(vm.exportFormat == "JSON")
    }
    
    print("\n==================================================")
    print(" Test Results: \(passedCount) Passed, \(failedCount) Failed")
    print("==================================================")
    if failedCount > 0 {
        exit(1)
    }
}

Task {
    await runAllTests()
    exit(0)
}

RunLoop.main.run()

