import Testing
import Foundation
@testable import OpenRingCore

@Suite("History Event Decoder Tests")
struct EventDecoderTests {
    
    @Test("Decode HRV Event (Tag 0x5D)")
    func testDecodeHrv() {
        // [Timestamp: 4 bytes] + [HR: 54, RMSSD: 62], [HR: 52, RMSSD: 68]
        var payload = Data([0x80, 0x1A, 0x06, 0x00]) // timestamp: 400000 deciseconds
        payload.append(contentsOf: [54, 62, 52, 68])
        
        let packet = Packet(tag: 0x5D, payload: payload)
        let event = RingEvent.from(packet: packet)
        
        #expect(event.tag == 0x5D)
        #expect(event.name == "hrv_event")
        #expect(event.timestampDeciseconds == 400000)
        
        if case .hrv(let samples) = event.payload {
            #expect(samples.count == 2)
            #expect(samples[0].averageHeartRateBpm == 54)
            #expect(samples[0].averageRmssdMs == 62)
            #expect(samples[1].averageHeartRateBpm == 52)
            #expect(samples[1].averageRmssdMs == 68)
        } else {
            Issue.record("Expected .hrv payload")
        }
    }
    
    @Test("Decode Temperature Event (Tag 0x46)")
    func testDecodeTemperature() {
        // [Timestamp: 4 bytes] + 2 samples: 3350 centi-C (33.50 C), 3412 centi-C (34.12 C)
        var payload = Data([0x00, 0x00, 0x00, 0x00])
        var t1: Int16 = 3350
        var t2: Int16 = 3412
        withUnsafeBytes(of: &t1) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &t2) { payload.append(contentsOf: $0) }
        
        let packet = Packet(tag: 0x46, payload: payload)
        let event = RingEvent.from(packet: packet)
        
        #expect(event.name == "temp_event")
        if case .temperature(let temps) = event.payload {
            #expect(temps.count == 2)
            #expect(temps[0] == 33.5)
            #expect(temps[1] == 34.12)
        } else {
            Issue.record("Expected .temperature payload")
        }
    }
    
    @Test("Decode Sleep Phase Hypnogram (Tag 0x4B)")
    func testDecodeSleepPhases() {
        // Byte with stages: [Deep (0), Light (1), REM (2), Awake (3)] -> 0b11_10_01_00 = 0xE4
        let payload = Data([0x00, 0x00, 0x00, 0x00, 0xE4])
        let packet = Packet(tag: 0x4B, payload: payload)
        let event = RingEvent.from(packet: packet)
        
        #expect(event.name == "sleep_phase_info")
        if case .sleepPhases(let stages) = event.payload {
            #expect(stages.count == 4)
            #expect(stages[0] == .deep)
            #expect(stages[1] == .light)
            #expect(stages[2] == .rem)
            #expect(stages[3] == .awake)
        } else {
            Issue.record("Expected .sleepPhases payload")
        }
    }

    @Test("Decode Ring Start (Tag 0x41) safely handles non-zero startIndex Data slice")
    func testDecodeRingStartWithNonZeroStartIndexSlice() {
        // 2-byte prefix followed by [u32 LE reason=1][u8 unknown=0][fw 2.10.4]
        let raw = Data([0xFF, 0xEE, 0x01, 0x00, 0x00, 0x00, 0x00, 2, 10, 4])
        let slice = raw[2...]
        #expect(slice.startIndex == 2)

        let (name, payload) = RingEvent.decodeEventBody(tag: 0x41, body: slice)
        #expect(name == "ring_start")
        #expect(payload == .ringStart(reason: 1, firmware: "2.10.4"))
    }

    @Test("Decode Green IBI + Quality (Tag 0x80) from real Gen 3 captured payload")
    func testDecodeGreenIBI0x80() {
        // Real captured Gen 3 0x80 body: 7 pairs -> IBIs [854, 829, 871, 879, 916, 877, 890], quality [1...]
        let body = Data([0x6A, 0x0E, 0x67, 0x0D, 0x6C, 0x0F, 0x6D, 0x0F, 0x72, 0x0C, 0x6D, 0x0D, 0x6F, 0x0A])
        let (name, payload) = RingEvent.decodeEventBody(tag: 0x80, body: body)
        #expect(name == "green_ibi_quality")
        #expect(payload == .interBeatIntervals(
            ibiMs: [854, 829, 871, 879, 916, 877, 890],
            quality: [1, 1, 1, 1, 1, 1, 1]
        ))
    }

    @Test("Odd-length payloads for 0x46, 0x5D, and 0x80 decode all complete pairs instead of dropping packet")
    func testOddLengthPayloadsDecodeCompletePairs() {
        // 0x46 Temperature: 2 valid Int16 LE pairs (33.50 C, 34.12 C) + 1 trailing odd byte
        var tempBody = Data()
        var t1: Int16 = 3350
        var t2: Int16 = 3412
        withUnsafeBytes(of: &t1) { tempBody.append(contentsOf: $0) }
        withUnsafeBytes(of: &t2) { tempBody.append(contentsOf: $0) }
        tempBody.append(0xFF)
        let (_, tempPayload) = RingEvent.decodeEventBody(tag: 0x46, body: tempBody)
        #expect(tempPayload == .temperature(temperaturesCelsius: [33.5, 34.12]))

        // 0x5D HRV: 2 valid pairs + 1 trailing odd byte
        let hrvBody = Data([54, 62, 52, 68, 0x99])
        let (_, hrvPayload) = RingEvent.decodeEventBody(tag: 0x5D, body: hrvBody)
        #expect(hrvPayload == .hrv(samples: [
            HRVSample(averageHeartRateBpm: 54, averageRmssdMs: 62),
            HRVSample(averageHeartRateBpm: 52, averageRmssdMs: 68)
        ]))

        // 0x80 Green IBI: 2 valid pairs + 1 trailing odd byte
        let ibiBody = Data([0x6A, 0x0E, 0x67, 0x0D, 0xAA])
        let (_, ibiPayload) = RingEvent.decodeEventBody(tag: 0x80, body: ibiBody)
        #expect(ibiPayload == .interBeatIntervals(ibiMs: [854, 829], quality: [1, 1]))
    }
}

