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

    @Test("Decode Sleep Period Info (Tag 0x6A) from real Gen 3 fw 2.10.4 captures")
    func testDecodeSleepPeriodInfo0x6A() {
        let s1 = Data([0x97, 0x7F, 0x3D, 0x2A, 0x76, 0x21, 0x1B, 0x01, 0x71, 0x3E])
        let (n1, p1) = RingEvent.decodeEventBody(tag: 0x6A, body: s1)
        #expect(n1 == "sleep_period_info")
        #expect(p1 == .sleepPeriodInfo(SleepPeriodInfo(
            averageHeartRateBpm: 75.5,
            heartRateTrend: 127,
            mzci: 61,
            dzci: 42,
            breathRatePerMin: 14.75,
            breathVariability: 4.125,
            motionCount: 27,
            sleepState: 1,
            cv: 0x3E71
        )))

        let s2 = Data([0x85, 0x08, 0x59, 0x35, 0x75, 0x22, 0x0E, 0x01, 0x03, 0x46])
        let (_, p2) = RingEvent.decodeEventBody(tag: 0x6A, body: s2)
        #expect(p2 == .sleepPeriodInfo(SleepPeriodInfo(
            averageHeartRateBpm: 66.5,
            heartRateTrend: 8,
            mzci: 89,
            dzci: 53,
            breathRatePerMin: 14.625,
            breathVariability: 4.25,
            motionCount: 14,
            sleepState: 1,
            cv: 0x4603
        )))

        // Slice safety test (non-zero startIndex) with sample 3 (heartRateTrend 0xD7 = -41)
        let prefixed = Data([0xAA, 0xBB, 0x7F, 0xD7, 0x46, 0x21, 0x6A, 0x0F, 0x00, 0x01, 0xC4, 0x4B])
        let s3Slice = prefixed[2...]
        #expect(s3Slice.startIndex == 2)
        let (_, p3) = RingEvent.decodeEventBody(tag: 0x6A, body: s3Slice)
        #expect(p3 == .sleepPeriodInfo(SleepPeriodInfo(
            averageHeartRateBpm: 63.5,
            heartRateTrend: -41,
            mzci: 70,
            dzci: 33,
            breathRatePerMin: 13.25,
            breathVariability: 1.875,
            motionCount: 0,
            sleepState: 1,
            cv: 0x4BC4
        )))

        // Short payload falls back to .raw
        let shortBody = Data([0x97, 0x7F, 0x3D])
        let (nShort, pShort) = RingEvent.decodeEventBody(tag: 0x6A, body: shortBody)
        #expect(nShort == "sleep_period_info")
        #expect(pShort == .raw(bytes: shortBody))
    }

    @Test("Decode Sleep ACM Period (Tag 0x72) from real Gen 3 fw 2.10.4 captures")
    func testDecodeSleepAcmPeriod0x72() {
        let s1 = Data([0xC1, 0x00, 0xE8, 0x01, 0xD8, 0x01, 0x2E, 0x00, 0x5C, 0x00, 0x2B, 0x00])
        let (n1, p1) = RingEvent.decodeEventBody(tag: 0x72, body: s1)
        #expect(n1 == "sleep_acm_period")
        let expected1 = SleepAcmPeriod(
            madTmean: 193, madMax: 488, madIqr: 472,
            angleTmean: 46, angleMax: 92, angleIqr: 43
        )
        #expect(p1 == .sleepAcmPeriod(expected1))
        #expect(abs(expected1.normalizedMotionIntensity - 0.965) < 1e-6)

        let s2 = Data([0x07, 0x00, 0x0C, 0x00, 0x06, 0x00, 0x1C, 0x00, 0x20, 0x00, 0x03, 0x00])
        let (_, p2) = RingEvent.decodeEventBody(tag: 0x72, body: s2)
        let expected2 = SleepAcmPeriod(
            madTmean: 7, madMax: 12, madIqr: 6,
            angleTmean: 28, angleMax: 32, angleIqr: 3
        )
        #expect(p2 == .sleepAcmPeriod(expected2))
        #expect(abs(expected2.normalizedMotionIntensity - 0.035) < 1e-6)

        // Slice safety test with sample 3 (non-zero startIndex)
        let prefixed = Data([0xFF, 0xEE, 0x04, 0x00, 0x06, 0x00, 0x02, 0x00, 0x1B, 0x00, 0x20, 0x00, 0x03, 0x00])
        let s3Slice = prefixed[2...]
        #expect(s3Slice.startIndex == 2)
        let (_, p3) = RingEvent.decodeEventBody(tag: 0x72, body: s3Slice)
        let expected3 = SleepAcmPeriod(
            madTmean: 4, madMax: 6, madIqr: 2,
            angleTmean: 27, angleMax: 32, angleIqr: 3
        )
        #expect(p3 == .sleepAcmPeriod(expected3))
        #expect(abs(expected3.normalizedMotionIntensity - 0.020) < 1e-6)

        // Short (< 12B) payload falls back cleanly to .motion
        let shortBody = Data([10, 20, 30])
        let (nShort, pShort) = RingEvent.decodeEventBody(tag: 0x72, body: shortBody)
        #expect(nShort == "sleep_acm_period")
        #expect(pShort == .motion(intensityValues: [10.0, 20.0, 30.0]))
    }

    @Test("Decode Nocturnal IBI and Amplitude (Tag 0x60) from real Gen 3 fw 2.10.4 captures")
    func testDecodeIbiAndAmplitude0x60() {
        let s1 = Data([0x5E, 0x61, 0x67, 0x6C, 0x69, 0x5F, 0xB9, 0xC4, 0xD5, 0xC7, 0xA8, 0xB1, 0x0C, 0x74])
        let (n1, p1) = RingEvent.decodeEventBody(tag: 0x60, body: s1)
        #expect(n1 == "ibi_and_amplitude")
        #expect(p1 == .interBeatIntervals(
            ibiMs: [752, 782, 824, 864, 846, 762],
            quality: [3, 3, 3, 3, 3, 3]
        ))

        let s2 = Data([0x61, 0x61, 0x64, 0x65, 0x63, 0x60, 0xA6, 0xBB, 0xB5, 0x9B, 0x97, 0x7C, 0x12, 0x14])
        let (_, p2) = RingEvent.decodeEventBody(tag: 0x60, body: s2)
        #expect(p2 == .interBeatIntervals(
            ibiMs: [780, 776, 802, 808, 794, 768],
            quality: [3, 3, 3, 3, 3, 3]
        ))

        // Slice safety test with sample 3 (non-zero startIndex)
        let prefixed = Data([0xDE, 0xAD, 0x62, 0x63, 0x64, 0x65, 0x68, 0x65, 0xAE, 0xBB, 0xB8, 0xAC, 0xA6, 0xA6, 0xA3, 0x64])
        let s3Slice = prefixed[2...]
        #expect(s3Slice.startIndex == 2)
        let (_, p3) = RingEvent.decodeEventBody(tag: 0x60, body: s3Slice)
        #expect(p3 == .interBeatIntervals(
            ibiMs: [790, 792, 804, 812, 836, 810],
            quality: [3, 3, 3, 3, 3, 3]
        ))

        // Short (< 14B) payload falls back to .raw
        let shortBody = Data([0x5E, 0x61, 0x67])
        let (nShort, pShort) = RingEvent.decodeEventBody(tag: 0x60, body: shortBody)
        #expect(nShort == "ibi_and_amplitude")
        #expect(pShort == .raw(bytes: shortBody))
    }
}

