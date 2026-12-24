import Testing
import Foundation
@testable import OpenRingCore

@Suite("Protocol & Packet Framing Tests")
struct ProtocolAndFramingTests {
    
    @Test("Packet round-trip encode and decode")
    func testPacketRoundTrip() {
        let originalPayload = Data([0x01, 0x02, 0x03, 0x04])
        let packet = Packet(tag: 0x5D, payload: originalPayload)
        let encoded = packet.encode()
        
        #expect(encoded.count == 6)
        #expect(encoded[0] == 0x5D)
        #expect(encoded[1] == 4)
        
        let parsed = Packet.parse(from: encoded)
        #expect(parsed != nil)
        #expect(parsed?.tag == 0x5D)
        #expect(parsed?.payload == originalPayload)
    }
    
    @Test("Parse multiple concatenated packets in one notification buffer")
    func testParseMany() {
        let p1 = Packet(tag: 0x46, payload: Data([0x01, 0x02]))
        let p2 = Packet(tag: 0x5D, payload: Data([0x03, 0x04]))
        var combined = Data()
        combined.append(p1.encode())
        combined.append(p2.encode())
        
        let parsedList = Packet.parseMany(from: combined)
        #expect(parsedList.count == 2)
        #expect(parsedList[0].tag == 0x46)
        #expect(parsedList[1].tag == 0x5D)
    }
    
    @Test("PacketReassemblyEngine handles fragmented chunks across BLE packets")
    func testReassemblyEngineFragmentation() async {
        let engine = PacketReassemblyEngine()
        let completePayload = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
        let fullPacket = Packet(tag: 0x5D, payload: completePayload)
        let encoded = fullPacket.encode() // [0x5D, 0x05, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE]
        
        // Split across 2 chunks: 3 bytes first, 4 bytes second
        let chunk1 = encoded.prefix(3)
        let chunk2 = encoded.suffix(from: 3)
        
        let packets1 = await engine.ingestChunk(chunk1)
        #expect(packets1.isEmpty)
        
        let packets2 = await engine.ingestChunk(chunk2)
        #expect(packets2.count == 1)
        #expect(packets2[0].tag == 0x5D)
        #expect(packets2[0].payload == completePayload)
    }
    
    @Test("Request builders emit valid protocol byte shapes")
    func testRequestBuilders() {
        #expect(OuraProtocolRequests.firmware() == Data([0x08, 0x03, 0x00, 0x00, 0x00]))
        #expect(OuraProtocolRequests.battery() == Data([0x0C, 0x00]))
        #expect(OuraProtocolRequests.authNonce() == Data([0x2F, 0x01, 0x2B]))
        
        let dummyCiphertext = Data(repeating: 0xAB, count: 16)
        let authReq = OuraProtocolRequests.authenticate(ciphertext: dummyCiphertext)
        #expect(authReq.count == 19)
        #expect(authReq[0] == 0x2F)
        #expect(authReq[1] == 17)
        #expect(authReq[2] == 0x2D)

        // Workout / Feature Mode requests (Gate 0)
        #expect(OuraProtocolRequests.getFeatureStatus(.daytimeHR) == Data([0x2F, 0x02, 0x20, 0x02]))
        #expect(OuraProtocolRequests.getFeatureStatus(.exerciseHR) == Data([0x2F, 0x02, 0x20, 0x03]))
        #expect(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .requestedSubscription) == Data([0x2F, 0x03, 0x22, 0x03, 0x03]))
        #expect(OuraProtocolRequests.setFeatureModeExtended(.exerciseHR, mode: .automatic) == Data([0x2F, 0x03, 0x22, 0x03, 0x01]))
        #expect(OuraProtocolRequests.setFeatureMode(featureId: OuraFeatureId.exerciseHR.rawValue, mode: OuraFeatureMode.requestedSubscription.rawValue) == Data([0x22, 0x02, 0x03, 0x03]))
    }

    @Test("PacketReassemblyEngine enforces maxBufferBytes cap and recovers cleanly from stream desync")
    func testReassemblyEngineBufferCapAndDesyncRecovery() async {
        let logger = DiagnosticLogger(capacity: 50)
        let engine = PacketReassemblyEngine(maxBufferBytes: 32, logger: logger)

        // 1. Corrupt leading bytes: tag 0x00 + impossible frame (len=200 > maxBufferBytes=32) followed by a valid packet
        let validPacket = Packet(tag: 0x5D, payload: Data([0x10, 0x20, 0x30, 0x40, 58, 64]))
        let corruptPrefix = Data([0x00, 0xAA, 200]) // 0x00 skipped, (0xAA, len=200) frameLength=202 > 32 skipped -> 0xAA dropped, then (200, 0x5D) frameLength=95 > 32 -> 200 dropped -> lands on 0x5D!
        let recovered = await engine.ingestChunk(corruptPrefix + validPacket.encode())

        #expect(recovered.count == 1)
        #expect(recovered[0] == validPacket)
        #expect(await engine.desyncDropCount == 3)
        #expect(await engine.metrics().bufferCount <= 32)

        // 2. Flood exceeding maxBufferBytes with incomplete valid-looking headers -> buffer must stay <= maxBufferBytes
        let floodHeader = Data([0x46, 25]) + Data(repeating: 0x00, count: 50) // exceeds cap, drops stale bytes
        _ = await engine.ingestChunk(floodHeader)
        #expect(await engine.metrics().bufferCount <= 32)
        #expect(await engine.desyncDropCount > 3)

        // 3. Subsequent clean packet still parses normally after desync recovery
        let trailingValid = Packet(tag: 0x46, payload: Data([0x01, 0x02, 0x03, 0x04, 0x22, 0x0E]))
        let afterRecovery = await engine.ingestChunk(trailingValid.encode())
        #expect(afterRecovery.contains(trailingValid))

        try? await Task.sleep(nanoseconds: 50_000_000)
        let bleLogs = await logger.entries(subsystem: .ble)
        #expect(bleLogs.contains { $0.level == .warning && $0.message.contains("desync recovery dropped") })
    }
}

