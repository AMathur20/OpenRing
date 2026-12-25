import Testing
import Foundation
@testable import OpenRingCore
@testable import OpenRingMock

@Suite("Mock Peripheral & Generator Tests")
struct MockGeneratorTests {
    
    @Test("Synthetic challenge nonce is 15 bytes")
    func testMockNonce() {
        let generator = MockDataGenerator()
        let nonce = generator.generateAuthChallengeNonce()
        #expect(nonce.count == 15)
    }
    
    @Test("0x42 time-sync packet decodes with non-zero unixSeconds matching input")
    func testTimeSyncPacketDecode() {
        let generator = MockDataGenerator()
        let ringDeciseconds: UInt32 = 1_234_560
        let expectedUnix: UInt32 = 1_760_000_000
        
        let packet = generator.generateTimeSyncPacket(
            timestampDeciseconds: ringDeciseconds,
            unixSeconds: expectedUnix
        )
        #expect(packet.tag == 0x42)
        #expect(packet.payload.count == 8)
        
        let event = RingEvent.from(packet: packet)
        #expect(event.tag == 0x42)
        #expect(event.timestampDeciseconds == ringDeciseconds)
        #expect(event.payload == .timeSync(unixSeconds: expectedUnix))
        
        if case .timeSync(let decodedUnix) = event.payload {
            #expect(decodedUnix != 0)
            #expect(decodedUnix == expectedUnix)
        } else {
            Issue.record("Expected .timeSync payload, got \(event.payload)")
        }
    }
    
    @Test("4-stage-per-byte sleep stage packing decodes exact stages with zero spurious .deep padding")
    func testFourStagePerBytePacking() {
        let generator = MockDataGenerator()
        
        // Choose 4 non-.deep stages so any spurious zero-padding would immediately show up as .deep
        let fourNonDeepStages: [SleepStage] = [.light, .rem, .awake, .light]
        let singleBytePacket = generator.generateSleepPhasePacket(
            timestampDeciseconds: 1_000_000,
            stages: fourNonDeepStages
        )
        #expect(singleBytePacket.tag == 0x4B)
        #expect(singleBytePacket.payload.count == 5) // 4-byte timestamp + 1 packed stage byte
        
        let decodedSingle = RingEvent.from(packet: singleBytePacket)
        #expect(decodedSingle.payload == .sleepPhases(stages: fourNonDeepStages))
        if case .sleepPhases(let stages) = decodedSingle.payload {
            #expect(stages.count == 4)
            #expect(!stages.contains(.deep))
        } else {
            Issue.record("Expected .sleepPhases payload")
        }
        
        // Verify multi-byte packing (8 stages -> 2 bytes -> exact 8 decoded stages)
        let eightStages: [SleepStage] = [.awake, .light, .deep, .rem, .rem, .light, .awake, .deep]
        let twoBytePacket = generator.generateSleepPhasePacket(
            timestampDeciseconds: 1_012_000,
            stages: eightStages
        )
        #expect(twoBytePacket.payload.count == 6) // 4-byte timestamp + 2 packed stage bytes
        let decodedMulti = RingEvent.from(packet: twoBytePacket)
        #expect(decodedMulti.payload == .sleepPhases(stages: eightStages))
    }
    
    @Test("Full night stream has realistic 7-hour stages and deterministic 07:00 wake window anchor")
    func testFullNightStreamStagesAndTodayAnchor() async throws {
        let generator = MockDataGenerator()
        let expectedStages = generator.generateRealisticNightSleepStages()
        #expect(expectedStages.count == 84)
        
        // Pin a deterministic reference date & UTC calendar so the test never flakes near midnight or across timezones
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let fixedReferenceDate = try #require(
            utcCalendar.date(from: DateComponents(year: 2026, month: 10, day: 15, hour: 12, minute: 0, second: 0))
        )
        
        let stream = generator.generateFullNightStream(
            referenceDate: fixedReferenceDate,
            calendar: utcCalendar
        )
        #expect(!stream.isEmpty)
        
        let engine = PacketReassemblyEngine()
        let events = await engine.ingestAndExtractEvents(stream)
        
        // 1 timeSync (0x42) + 84 HRV (0x5D) + 84 Temp (0x46) + 21 Sleep (0x4B, 4 stages each) = 190 events
        let timeSyncEvents = events.filter { $0.tag == 0x42 }
        let hrvEvents = events.filter { $0.tag == 0x5D }
        let tempEvents = events.filter { $0.tag == 0x46 }
        let sleepEvents = events.filter { $0.tag == 0x4B }
        
        #expect(timeSyncEvents.count == 1)
        #expect(hrvEvents.count == 84)
        #expect(tempEvents.count == 84)
        #expect(sleepEvents.count == 21)
        #expect(events.count == 190)
        
        // Verify 0x42 anchor resolves to the pinned 00:00–07:00 UTC morning wake window (not 1975)
        let timeSync = timeSyncEvents[0]
        guard case .timeSync(let anchorUnix) = timeSync.payload else {
            Issue.record("Missing .timeSync payload on 0x42 packet")
            return
        }
        #expect(anchorUnix > 1_700_000_000)
        #expect(timeSync.timestampDeciseconds == MockDataGenerator.defaultBaseDeciseconds)
        
        let sessionEndUnix = Double(anchorUnix) + (7.0 * 3600.0)
        let wakeDate = Date(timeIntervalSince1970: sessionEndUnix)
        #expect(utcCalendar.isDate(wakeDate, inSameDayAs: fixedReferenceDate))
        let wakeHour = utcCalendar.component(.hour, from: wakeDate)
        #expect(wakeHour == 7)
        
        // Verify all 21 sleep packets unpack cleanly to the exact 84-epoch hypnogram with all 4 stages represented
        var decodedStages: [SleepStage] = []
        for event in sleepEvents {
            if case .sleepPhases(let chunkStages) = event.payload {
                #expect(chunkStages.count == 4)
                decodedStages.append(contentsOf: chunkStages)
            }
        }
        #expect(decodedStages == expectedStages)
        #expect(decodedStages.filter { $0 == .awake }.count > 0)
        #expect(decodedStages.filter { $0 == .light }.count > 0)
        #expect(decodedStages.filter { $0 == .deep }.count > 0)
        #expect(decodedStages.filter { $0 == .rem }.count > 0)
    }
    
    @Test("Full night stream parses cleanly through PacketReassemblyEngine across arbitrary MTU chunks")
    func testChunkedFullNightStreamReassembly() async {
        let generator = MockDataGenerator()
        let stream = generator.generateFullNightStream()
        
        for mtu in [20, 23, 64, 185, 512] {
            let chunks = OuraRingMock.chunkData(stream, mtu: mtu)
            #expect(!chunks.isEmpty)
            #expect(chunks.allSatisfy { $0.count <= max(20, mtu) })
            
            // Concatenating chunks must exactly reproduce the original stream
            let rejoined = chunks.reduce(into: Data()) { $0.append($1) }
            #expect(rejoined == stream)
            
            let engine = PacketReassemblyEngine()
            var extractedEvents: [RingEvent] = []
            for chunk in chunks {
                let chunkEvents = await engine.ingestAndExtractEvents(chunk)
                extractedEvents.append(contentsOf: chunkEvents)
            }
            
            let metrics = await engine.metrics()
            #expect(metrics.bufferCount == 0)
            #expect(metrics.bytesIngested == stream.count)
            #expect(extractedEvents.count == 190)
            #expect(extractedEvents.filter { $0.tag == 0x42 }.count == 1)
            #expect(extractedEvents.filter { $0.tag == 0x5D }.count == 84)
            #expect(extractedEvents.filter { $0.tag == 0x46 }.count == 84)
            #expect(extractedEvents.filter { $0.tag == 0x4B }.count == 21)
        }
    }
    
    @Test("OuraRingMock.chunkData handles empty data, small MTU clamp, and non-zero Data slices")
    func testChunkDataEdgeCases() {
        #expect(OuraRingMock.chunkData(Data(), mtu: 20).isEmpty)
        
        // MTU below BLE ATT minimum (20) clamps to 20 bytes
        let payload = Data(repeating: 0xAB, count: 45)
        let clampedChunks = OuraRingMock.chunkData(payload, mtu: 5)
        #expect(clampedChunks.map(\.count) == [20, 20, 5])
        
        // Non-zero startIndex Data slice
        let slice = payload[5..<45] // 40 bytes starting at index 5
        let sliceChunks = OuraRingMock.chunkData(slice, mtu: 20)
        #expect(sliceChunks.map(\.count) == [20, 20])
        #expect(sliceChunks.reduce(into: Data(), { $0.append($1) }) == Data(slice))
    }
    
    @Test("Challenge-response encryption round-trip against default mock key")
    func testMockAuthChallengeResponse() throws {
        let mock = OuraRingMock()
        #expect(mock.activeAuthKeyHex == "0102030405060708090a0b0c0d0e0f10")
        #expect(mock.activeAuthKey == OuraRingMock.defaultAuthKey)
        
        let generator = MockDataGenerator()
        let challengeNonce = generator.generateAuthChallengeNonce()
        
        // Client encrypts using default mock key
        let ciphertext = try OuraAuthCrypto.encryptNonce(challengeNonce, key: mock.activeAuthKey)
        #expect(ciphertext.count == 16)
        
        // Mock ring peripheral decrypts & checks
        let decrypted = try OuraAuthCrypto.decryptCiphertext(ciphertext, key: mock.activeAuthKey)
        #expect(decrypted == challengeNonce)
    }
    
    @Test("OuraRingMock gates 0x10 on auth and emits real Gen 3 odd response tags (0x0D, 0x09, 0x13, 0x11, 0x25)")
    func testMockCommandHandlingAndProvisioning() async throws {
        let mock = OuraRingMock()
        #expect(mock.isAuthenticated == false)
        
        // 1. 0x10 GetEvents must be rejected while unauthenticated
        let rejectedEvents = mock.processCommand(OuraProtocolRequests.getEvents())
        #expect(rejectedEvents == nil)
        
        // 2. 0x0C Battery query returns 0x0D [87%, charging=0x00]
        let batteryBytes = try #require(mock.processCommand(OuraProtocolRequests.battery()))
        let batteryPacket = try #require(Packet.parse(from: batteryBytes))
        #expect(batteryPacket.tag == 0x0D)
        #expect(batteryPacket.payload == Data([OuraRingMock.defaultBatteryPercent, 0x00]))
        
        // 3. 0x08 Firmware query returns 0x09 18-byte layout [api(3), fw(3), boot(3), bt(3), mac(6)]
        let fwBytes = try #require(mock.processCommand(OuraProtocolRequests.firmware()))
        let fwPacket = try #require(Packet.parse(from: fwBytes))
        #expect(fwPacket.tag == 0x09)
        #expect(fwPacket.payload.count == 18)
        #expect(Array(fwPacket.payload[0..<3]) == OuraRingMock.defaultApiVersion)
        #expect(Array(fwPacket.payload[3..<6]) == OuraRingMock.defaultFirmwareVersion)
        #expect(Array(fwPacket.payload[6..<9]) == OuraRingMock.defaultBootloaderVersion)
        #expect(Array(fwPacket.payload[9..<12]) == OuraRingMock.defaultBluetoothStackVersion)
        #expect(Array(fwPacket.payload[12..<18]) == OuraRingMock.defaultMacAddress)
        
        // 4. 0x12 Time Sync returns 0x13 ACK [0x00]
        let timeSyncBytes = try #require(mock.processCommand(OuraProtocolRequests.syncTime(date: Date(), timezoneHalfHours: -14)))
        let timeSyncPacket = try #require(Packet.parse(from: timeSyncBytes))
        #expect(timeSyncPacket.tag == 0x13)
        #expect(timeSyncPacket.payload == Data([0x00]))
        
        // 5. Full AES-128-ECB auth handshake using default key
        let challengeBytes = try #require(mock.processCommand(OuraProtocolRequests.authNonce()))
        let challengePacket = try #require(Packet.parse(from: challengeBytes))
        #expect(challengePacket.tag == 0x2f)
        #expect(challengePacket.extendedTag == 0x2c)
        let nonce = challengePacket.payload.subdata(in: 1..<challengePacket.payload.count)
        #expect(nonce.count == 15)
        
        let ciphertext = try OuraAuthCrypto.encryptNonce(nonce, key: mock.activeAuthKey)
        let authResultBytes = try #require(mock.processCommand(OuraProtocolRequests.authenticate(ciphertext: ciphertext)))
        let authResultPacket = try #require(Packet.parse(from: authResultBytes))
        #expect(authResultPacket.tag == 0x2f)
        #expect(authResultPacket.payload == Data([0x2e, 0x00]))
        #expect(mock.isAuthenticated == true)
        
        // 6. 0x10 GetEvents now respects maxEvents and reports remaining bytesLeft in 0x11 summary
        let page1Bytes = try #require(mock.processCommand(OuraProtocolRequests.getEvents(startTimestamp: 0, maxEvents: 16)))
        let reassembler = PacketReassemblyEngine()
        let page1Packets = await reassembler.ingestChunk(page1Bytes)
        let page1History = page1Packets.filter { $0.isHistoryEvent }
        let page1Summary = try #require(page1Packets.last)
        #expect(page1History.count == 16)
        #expect(page1Summary.tag == 0x11)
        #expect(page1Summary.payload.count == 6)
        #expect(page1Summary.payload[0] == 16)
        let page1BytesLeft = page1Summary.payload.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 2, as: UInt32.self).littleEndian
        }
        #expect(page1BytesLeft > 0)
        
        // Requesting all 190 events in one large page (maxEvents: 255) yields bytesLeft == 0
        let fullBytes = try #require(mock.processCommand(OuraProtocolRequests.getEvents(startTimestamp: 0, maxEvents: 255)))
        let fullPackets = await reassembler.ingestChunk(fullBytes)
        let fullHistory = fullPackets.filter { $0.isHistoryEvent }
        let fullSummary = try #require(fullPackets.last)
        #expect(fullHistory.count == 190)
        #expect(fullSummary.tag == 0x11)
        #expect(fullSummary.payload == Data([190, 0x00, 0x00, 0x00, 0x00, 0x00]))
        
        // Paginated request past end of synthetic night terminates cleanly with 0x11 summary (0 events, 0 bytesLeft)
        let nextPageBytes = try #require(mock.processCommand(OuraProtocolRequests.getEvents(startTimestamp: MockDataGenerator.defaultBaseDeciseconds + 83 * 3000 + 1)))
        let nextPagePacket = try #require(Packet.parse(from: nextPageBytes))
        #expect(nextPagePacket.tag == 0x11)
        #expect(nextPagePacket.payload == Data([0x00, 0x00, 0x00, 0x00, 0x00, 0x00]))
        let nextPageEvents = await reassembler.ingestAndExtractEvents(nextPageBytes)
        #expect(nextPageEvents.isEmpty)
        
        // 7. Resetting session (unsubscribe) clears auth and blocks 0x10 again
        mock.resetSession()
        #expect(mock.isAuthenticated == false)
        #expect(mock.processCommand(OuraProtocolRequests.getEvents()) == nil)
        
        // 8. 0x24 Set Auth Key provisioning returns 0x25 ACK, updates active key, and accepts new key on re-auth
        let newKey = Data((0xA0...0xAF).map { UInt8($0) })
        let provisionBytes = try #require(mock.processCommand(OuraProtocolRequests.setAuthKey(newKey)))
        let provisionPacket = try #require(Packet.parse(from: provisionBytes))
        #expect(provisionPacket.tag == 0x25)
        #expect(provisionPacket.payload == Data([0x00]))
        #expect(mock.activeAuthKey == newKey)
        #expect(mock.activeAuthKeyHex == "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf")
        
        // Re-authenticate with newly provisioned key
        let challenge2Bytes = try #require(mock.processCommand(OuraProtocolRequests.authNonce()))
        let challenge2Packet = try #require(Packet.parse(from: challenge2Bytes))
        let nonce2 = challenge2Packet.payload.subdata(in: 1..<challenge2Packet.payload.count)
        let newCiphertext = try OuraAuthCrypto.encryptNonce(nonce2, key: newKey)
        let auth2Bytes = try #require(mock.processCommand(OuraProtocolRequests.authenticate(ciphertext: newCiphertext)))
        let auth2Packet = try #require(Packet.parse(from: auth2Bytes))
        #expect(auth2Packet.payload == Data([0x2e, 0x00]))
        #expect(mock.isAuthenticated == true)
    }

    @Test("BLEEngine decodes OuraRingMock 0x0D battery and 18-byte 0x09 firmware end-to-end")
    func testBLEEngineAndMockTelemetryRoundTrip() async throws {
        let mock = OuraRingMock()
        let engine = BLEEngine(authKey: mock.activeAuthKey, logger: DiagnosticLogger(capacity: 50))

        let batteryResp = try #require(mock.processCommand(OuraProtocolRequests.battery()))
        let firmwareResp = try #require(mock.processCommand(OuraProtocolRequests.firmware()))

        await engine.handleIncomingNotification(data: batteryResp)
        await engine.handleIncomingNotification(data: firmwareResp)

        let telemetry = await engine.currentTelemetry()
        #expect(telemetry.batteryPercent == Int(OuraRingMock.defaultBatteryPercent))
        #expect(telemetry.firmwareVersion == "3.0.1")
    }

    @Test("BLEEngine drains all 190 events across multi-page 0x10/0x11 bytesLeft sync with OuraRingMock")
    func testBLEEngineMultiPageSyncWithMock() async throws {
        let mock = OuraRingMock()
        let engine = BLEEngine(authKey: mock.activeAuthKey, logger: DiagnosticLogger(capacity: 200))

        // Authenticate mock session first
        let challenge = try #require(mock.processCommand(OuraProtocolRequests.authNonce()))
        let challengePkt = try #require(Packet.parse(from: challenge))
        let nonce = challengePkt.payload.subdata(in: 1..<challengePkt.payload.count)
        let ciphertext = try OuraAuthCrypto.encryptNonce(nonce, key: mock.activeAuthKey)
        let authResp = try #require(mock.processCommand(OuraProtocolRequests.authenticate(ciphertext: ciphertext)))
        await engine.handleIncomingNotification(data: authResp)
        #expect(mock.isAuthenticated == true)

        // Drive paginated 0x10 requests manually via test write queue
        final class PendingWrites: @unchecked Sendable {
            private let lock = NSLock()
            private var queue: [Data] = []
            func enqueue(_ d: Data) { lock.lock(); queue.append(d); lock.unlock() }
            func dequeue() -> Data? { lock.lock(); defer { lock.unlock() }; return queue.isEmpty ? nil : queue.removeFirst() }
        }
        let writes = PendingWrites()
        await engine.setTestWriteHandlerForMockTest { writes.enqueue($0) }

        // Start paginated sync with 16 events per page -> 12 pages total (11 * 16 + 14 = 190)
        await engine.requestHistorySync(startTimestamp: 0, maxEventsPerPage: 16, maxPages: 32)
        var pagesProcessed = 0
        while let req = writes.dequeue() {
            let resp = try #require(mock.processCommand(req))
            pagesProcessed += 1
            await engine.handleIncomingNotification(data: resp)
        }

        let finalStatus = await engine.currentSyncStatus()
        #expect(pagesProcessed == 12)
        #expect(finalStatus.isSyncing == false)
        #expect(finalStatus.pagesCompleted == 12)
        #expect(finalStatus.eventsReceived == 190)
        #expect(finalStatus.bytesRemaining == 0)
        #expect(finalStatus.lastSyncedRingTimestamp == MockDataGenerator.defaultBaseDeciseconds + 83 * 3000)

        // Follow-up incremental sync (startTimestamp: nil) resumes at lastSynced + 1 and finishes in 1 empty page
        await engine.requestHistorySync(startTimestamp: nil, maxEventsPerPage: 16, maxPages: 32)
        var incrementalPages = 0
        while let req = writes.dequeue() {
            let resp = try #require(mock.processCommand(req))
            incrementalPages += 1
            await engine.handleIncomingNotification(data: resp)
        }

        let incrementalStatus = await engine.currentSyncStatus()
        #expect(incrementalPages == 1)
        #expect(incrementalStatus.isSyncing == false)
        #expect(incrementalStatus.eventsReceived == 0)
        #expect(incrementalStatus.bytesRemaining == 0)
        #expect(incrementalStatus.lastSyncedRingTimestamp == MockDataGenerator.defaultBaseDeciseconds + 83 * 3000)

        // Default maxEventsPerPage = 64 drains all 190 events in just 3 pages (64 + 64 + 62)
        await engine.resetSyncCursor()
        await engine.requestHistorySync()
        var fastPages = 0
        while let req = writes.dequeue() {
            let resp = try #require(mock.processCommand(req))
            fastPages += 1
            await engine.handleIncomingNotification(data: resp)
        }
        let fastStatus = await engine.currentSyncStatus()
        #expect(fastPages == 3)
        #expect(fastStatus.pagesCompleted == 3)
        #expect(fastStatus.eventsReceived == 190)
        #expect(fastStatus.bytesRemaining == 0)
    }

    @Test("OuraRingMock simulates live Exercise HR (0x22 -> 0x73 micro-poll) end-to-end with BLEEngine")
    func testOuraRingMockLiveWorkout0x73StreamWithBLEEngine() async throws {
        let mock = OuraRingMock()
        let engine = BLEEngine(authKey: OuraRingMock.defaultAuthKey)
        await engine.setWorkoutPollIntervalForMockTest(nanoseconds: 25_000_000)

        await engine.setTestWriteHandlerForMockTest { data in
            if let resp = mock.processCommand(data) {
                Task { await engine.handleIncomingNotification(data: resp) }
            }
        }

        // Authenticate via 0x2F challenge-response
        await engine.simulateAuthWithMock(mock: mock)
        #expect(mock.isAuthenticated == true)
        #expect(await engine.state == .connected(authenticated: true))

        let collectedTask = Task<[LiveHeartRateSample], Never> {
            var samples: [LiveHeartRateSample] = []
            for await sample in engine.liveHeartRateSamples {
                samples.append(sample)
                if samples.count >= 3 { break }
            }
            return samples
        }

        try await engine.startWorkoutHRStream()
        let samples = await collectedTask.value
        await engine.stopWorkoutHRStream()

        #expect(samples.count == 3)
        #expect(samples.allSatisfy { $0.source == .exerciseHRTrace0x73 })
        // Mock workout curve ramps warmup -> aerobic (96 -> 114 -> 132 bpm)
        #expect(samples[0].bpm == 96)
        #expect(samples[1].bpm == 114)
        #expect(samples[2].bpm == 132)
        #expect(await engine.workoutStreamState == .idle)
    }

    @Test("v0.9 OuraRingMock tracks all 5 OuraFeatureIds and emits synthetic 0x6F SpO2 events when spo2 is enabled")
    func testOuraRingMockFeatureStatusesAndSpO2Emission() async throws {
        let mock = OuraRingMock()
        let engine = BLEEngine(authKey: OuraRingMock.defaultAuthKey)
        await engine.setFeatureQueryTimingForMockTest(timeoutNanos: 500_000_000, spacingNanos: 5_000_000)

        await engine.setTestWriteHandlerForMockTest { data in
            if let resp = mock.processCommand(data) {
                Task { await engine.handleIncomingNotification(data: resp) }
            }
        }

        // Authenticate via 0x2F challenge-response
        await engine.simulateAuthWithMock(mock: mock)
        #expect(mock.isAuthenticated == true)
        #expect(await engine.state == .connected(authenticated: true))

        // 1. Default status for all 5 OuraFeatureIds
        let statuses = try await engine.queryAllFeatureStatuses()
        #expect(statuses.count == 5)
        let byFeature = Dictionary(uniqueKeysWithValues: statuses.map { ($0.feature, $0) })
        #expect(byFeature[.daytimeHR]?.mode == .automatic)
        #expect(byFeature[.exerciseHR]?.mode == .off)
        #expect(byFeature[.spo2]?.mode == .off)
        #expect(byFeature[.realSteps]?.mode == .automatic)
        #expect(byFeature[.cvaPPGSampler]?.mode == .off)

        // 2. Enable Overnight SpO2 via setFeatureMode -> read-back confirms .automatic
        let enabledSpo2 = try await engine.setFeatureMode(.spo2, mode: .automatic)
        #expect(enabledSpo2.mode == .automatic)
        #expect(enabledSpo2.isEnabled == true)

        // 3. Subsequent 0x10 history sync emits valid multi-sample 0x6F SpO2 events alongside the 190 baseline events
        let fullBytes = try #require(mock.processCommand(OuraProtocolRequests.getEvents(startTimestamp: 0, maxEvents: 255)))
        let reassembler = PacketReassemblyEngine()
        let events = await reassembler.ingestAndExtractEvents(fullBytes)
        let spo2Events = events.compactMap { evt -> SpO2Event? in
            if case .spo2(let spo2) = evt.payload { return spo2 }
            return nil
        }
        #expect(spo2Events.count == 14)
        #expect(spo2Events.allSatisfy { $0.isValid && $0.spo2Values.count == 5 })
        #expect(events.count == 204) // 190 baseline + 14 SpO2 0x6F events

        // Feed decoded mock SpO2 samples into SignalProcessor.computeSpO2Summary
        let flatSamples: [(timestampMs: Int64, spo2Percent: Double)] = events.enumerated().flatMap { idx, evt -> [(Int64, Double)] in
            guard case .spo2(let spo2) = evt.payload else { return [] }
            let baseMs = Int64(evt.timestampDeciseconds) * 100
            return spo2.spo2Values.enumerated().map { offset, val in
                (baseMs + Int64(offset + idx) * 1_000, Double(val))
            }
        }
        let summary = try #require(SignalProcessor.computeSpO2Summary(samples: flatSamples, sleepDurationHours: 7.0))
        #expect(summary.sampleCount == 70)
        #expect(summary.averageSpO2 >= 95.0 && summary.averageSpO2 <= 99.0)
    }
}

private extension BLEEngine {
    func setFeatureQueryTimingForMockTest(timeoutNanos: UInt64, spacingNanos: UInt64) {
        self.featureQueryTimeoutNanos = timeoutNanos
        self.featureQuerySpacingNanos = spacingNanos
    }

    func setTestWriteHandlerForMockTest(_ handler: (@Sendable (Data) -> Void)?) {
        self.testWriteHandler = handler
    }

    func setWorkoutPollIntervalForMockTest(nanoseconds: UInt64) {
        self.workoutPollIntervalNanos = nanoseconds
    }

    func simulateAuthWithMock(mock: OuraRingMock) async {
        if let challenge = mock.processCommand(OuraProtocolRequests.authNonce()) {
            await handleIncomingNotification(data: challenge)
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
    }
}
