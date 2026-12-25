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

    @Test("Decode Sleep Phase Data Chunk (Tag 0x5A) MSB-first with trailing 0xFF padding count from real Gen 3 fw 2.10.4 capture")
    func testDecodeSleepPhaseDataChunk0x5A() {
        // Real captured final 0x5A chunk (#18): 12 55 55 55 5a aa aa aa ff ff ff ff ff ff
        let prefixed = Data([0xFE, 0xED, 0x12, 0x55, 0x55, 0x55, 0x5A, 0xAA, 0xAA, 0xAA, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        let slice = prefixed[2...]
        #expect(slice.startIndex == 2)

        let (name, payload) = RingEvent.decodeEventBody(tag: 0x5A, body: slice)
        #expect(name == "sleep_phase_data")

        guard case .sleepPhaseDataChunk(let chunk) = payload else {
            Issue.record("Expected .sleepPhaseDataChunk payload")
            return
        }
        #expect(chunk.packetIndex == 18)
        #expect(chunk.stages30s.count == 52)
        #expect(chunk.trailingPaddingSlots == 24)
        // First 14 slots are Light (0x55 x3 + high nibble of 0x5A), next 14 are REM (low nibble of 0x5A + 0xAA x3)
        #expect(Array(chunk.stages30s[0..<14]) == Array(repeating: .light, count: 14))
        #expect(Array(chunk.stages30s[14..<28]) == Array(repeating: .rem, count: 14))
        #expect(Array(chunk.stages30s[28..<52]) == Array(repeating: .awake, count: 24))

        // Mid-stream 0xFF bytes (genuine 2-min awake burst) must NOT be stripped or counted as trailing padding
        let midAwake = Data([0x03, 0x55, 0xFF, 0x55])
        let (_, midPayload) = RingEvent.decodeEventBody(tag: 0x5A, body: midAwake)
        guard case .sleepPhaseDataChunk(let midChunk) = midPayload else {
            Issue.record("Expected .sleepPhaseDataChunk for mid-stream awake")
            return
        }
        #expect(midChunk.packetIndex == 3)
        #expect(midChunk.trailingPaddingSlots == 0)
        #expect(midChunk.stages30s.count == 12)
        #expect(Array(midChunk.stages30s[4..<8]) == Array(repeating: .awake, count: 4))

        // Short (< 2B) payload falls back to .raw
        let shortBody = Data([0x12])
        let (nShort, pShort) = RingEvent.decodeEventBody(tag: 0x5A, body: shortBody)
        #expect(nShort == "sleep_phase_data")
        #expect(pShort == .raw(bytes: shortBody))
    }

    @Test("Decode Bedtime Period (Tag 0x76) from real Gen 3 fw 2.10.4 capture")
    func testDecodeBedtimePeriod0x76() {
        // Real captured 0x76: 80 61 0f 00 40 d9 13 00 -> start=1,008,000 ds, end=1,300,800 ds, dur=29,280s (8h 08m)
        let prefixed = Data([0xAB, 0xCD, 0x80, 0x61, 0x0F, 0x00, 0x40, 0xD9, 0x13, 0x00])
        let slice = prefixed[2...]
        #expect(slice.startIndex == 2)

        let (name, payload) = RingEvent.decodeEventBody(tag: 0x76, body: slice)
        #expect(name == "bedtime_period")
        let expected = BedtimePeriod(startRingDeciseconds: 1_008_000, endRingDeciseconds: 1_300_800)
        #expect(payload == .bedtimePeriod(expected))
        #expect(expected.durationSeconds == 29_280.0)

        // Invalid reversed window (end < start) falls back to .raw
        let reversed = Data([0x40, 0xD9, 0x13, 0x00, 0x80, 0x61, 0x0F, 0x00])
        let (_, revPayload) = RingEvent.decodeEventBody(tag: 0x76, body: reversed)
        #expect(revPayload == .raw(bytes: reversed))

        // Short (< 8B) payload falls back to .raw
        let shortBody = Data([0x80, 0x61, 0x0F, 0x00])
        let (nShort, pShort) = RingEvent.decodeEventBody(tag: 0x76, body: shortBody)
        #expect(nShort == "bedtime_period")
        #expect(pShort == .raw(bytes: shortBody))
    }

    @Test("Legacy 0x4B and 0x4E sleep phase tags remain unchanged on .sleepPhases (LSB-first)")
    func testLegacySleepPhaseTags0x4BAnd0x4ERegression() {
        // 0b11_10_01_00 = 0xE4 -> LSB-first [deep, light, rem, awake]
        let (n4B, p4B) = RingEvent.decodeEventBody(tag: 0x4B, body: Data([0xE4]))
        #expect(n4B == "sleep_phase_info")
        #expect(p4B == .sleepPhases(stages: [.deep, .light, .rem, .awake]))

        let (n4E, p4E) = RingEvent.decodeEventBody(tag: 0x4E, body: Data([0xE4]))
        #expect(n4E == "sleep_phase_details")
        #expect(p4E == .sleepPhases(stages: [.deep, .light, .rem, .awake]))
    }

    @Test("Decode Sleep Summary 4 Contributors (Tag 0x58) and verify DEC-030 Gen 3 firmware parity across all 5 real audit nights")
    func testDecodeSleepSummaryContributors0x58() throws {
        // Real captured 0x58 (Dec 19): 49 60 63 4c 56 47 47 -> [73, 96, 99, 76, 86, 71, 71]
        let prefixed = Data([0xDE, 0xAD, 0x49, 0x60, 0x63, 0x4C, 0x56, 0x47, 0x47])
        let slice = prefixed[2...]
        #expect(slice.startIndex == 2)

        let (name, payload) = RingEvent.decodeEventBody(tag: 0x58, body: slice)
        #expect(name == "sleep_summary_4")
        let decoded = SleepSummaryContributors(rawScores: [73, 96, 99, 76, 86, 71, 71])
        #expect(payload == .sleepSummaryContributors(decoded))
        #expect(decoded.totalSleepScore == 73)
        #expect(decoded.deepSleepScore == 96)
        #expect(decoded.remSleepScore == 99)
        #expect(decoded.efficiencyScore == 76)
        #expect(decoded.latencyScore == 86)
        #expect(decoded.restfulnessScore == 71)
        #expect(decoded.timingScore == 71)

        // All 5 real openring-sleep-audit.txt 0x58 vectors match 0x4C firmwareSleepScore (79, 75, 72, 63, 76)
        let auditNights: [(raw: [UInt8], expectedFirmwareScore: Int)] = [
            ([73, 96, 99, 76, 86, 71, 71], 79), // Dec 19
            ([79, 59, 96, 79, 78, 71, 54], 75), // Dec 20
            ([69, 89, 84, 60, 48, 83, 70], 72), // Dec 21
            ([53, 95, 87, 74, 13, 73, 65], 63), // Dec 22
            ([66, 96, 96, 83, 83, 85, 47], 76)  // Dec 23
        ]
        for night in auditNights {
            let summary = SleepSummaryContributors(rawScores: night.raw)
            let contributors = try #require(summary.toSleepContributors())
            #expect(contributors.totalSleep == Int(night.raw[0]))
            #expect(contributors.deepSleep == Int(night.raw[1]))
            #expect(contributors.remSleep == Int(night.raw[2]))
            #expect(contributors.efficiency == Int(night.raw[3]))
            #expect(contributors.latency == Int(night.raw[4]))
            #expect(contributors.restfulness == Int(night.raw[5]))
            #expect(contributors.timing == Int(night.raw[6]))
            #expect(contributors.compositeScore == night.expectedFirmwareScore)
        }

        // All-zero vector or wrong length returns nil from toSleepContributors()
        #expect(SleepSummaryContributors(rawScores: [0, 0, 0, 0, 0, 0, 0]).toSleepContributors() == nil)
        #expect(SleepSummaryContributors(rawScores: [73, 96, 99]).toSleepContributors() == nil)

        // Short (< 7B) payload falls back cleanly to .raw
        let shortBody = Data([0x49, 0x60, 0x63])
        let (nShort, pShort) = RingEvent.decodeEventBody(tag: 0x58, body: shortBody)
        #expect(nShort == "sleep_summary_4")
        #expect(pShort == .raw(bytes: shortBody))
    }

    @Test("Decode Sleep Summary 1 (Tag 0x49) from real Gen 3 fw 2.10.4 capture")
    func testDecodeSleepSummary1_0x49() {
        // Real captured 0x49: d7 02 ef 00 -> 727 asleep, 239 awake, 966 * 30s = 28,980s (8h 03m)
        let prefixed = Data([0xAA, 0xBB, 0xD7, 0x02, 0xEF, 0x00])
        let slice = prefixed[2...]
        #expect(slice.startIndex == 2)

        let (name, payload) = RingEvent.decodeEventBody(tag: 0x49, body: slice)
        #expect(name == "sleep_summary_1")
        let expected = SleepSummary1(asleepEpochs30s: 727, awakeEpochs30s: 239)
        #expect(payload == .sleepSummary1(expected))
        #expect(expected.totalSeconds == 28_980)
        #expect(abs(expected.efficiencyRatio - (727.0 / 966.0)) < 1e-6)

        let shortBody = Data([0xD7, 0x02])
        let (nShort, pShort) = RingEvent.decodeEventBody(tag: 0x49, body: shortBody)
        #expect(nShort == "sleep_summary_1")
        #expect(pShort == .raw(bytes: shortBody))
    }

    @Test("Decode Sleep Summary 2 (Tag 0x4C) from real Gen 3 fw 2.10.4 capture")
    func testDecodeSleepSummary2_0x4C() {
        // Real captured 0x4C: 70 00 13 01 4a 01 c5 00 c7 01 3c 4f 09 27
        let prefixed = Data([0x11, 0x22, 0x70, 0x00, 0x13, 0x01, 0x4A, 0x01, 0xC5, 0x00, 0xC7, 0x01, 0x3C, 0x4F, 0x09, 0x27])
        let slice = prefixed[2...]
        #expect(slice.startIndex == 2)

        let (name, payload) = RingEvent.decodeEventBody(tag: 0x4C, body: slice)
        #expect(name == "sleep_summary_2")
        let expected = SleepSummary2(
            stageEpochs30s: [112, 275, 330, 197],
            totalBedMinutes: 455,
            lowestHeartRateBpm: 60,
            efficiencyScore: 79,
            flags: 9,
            averageRmssdMs: 39
        )
        #expect(payload == .sleepSummary2(expected))
        #expect(expected.firmwareSleepScore == 79)

        let shortBody = Data([0x70, 0x00, 0x13, 0x01])
        let (nShort, pShort) = RingEvent.decodeEventBody(tag: 0x4C, body: shortBody)
        #expect(nShort == "sleep_summary_2")
        #expect(pShort == .raw(bytes: shortBody))
    }

    @Test("Decode Sleep Summary 3 (Tag 0x4F) from real Gen 3 fw 2.10.4 capture")
    func testDecodeSleepSummary3_0x4F() {
        // Real captured 0x4F: 78 19 14 02 04 02 00 00 95 00 00
        let raw11 = Data([0x78, 0x19, 0x14, 0x02, 0x04, 0x02, 0x00, 0x00, 0x95, 0x00, 0x00])
        let prefixed = Data([0xEE, 0xFF]) + raw11
        let slice = prefixed[2...]
        #expect(slice.startIndex == 2)

        let (name, payload) = RingEvent.decodeEventBody(tag: 0x4F, body: slice)
        #expect(name == "sleep_summary_3")
        let expected = SleepSummary3(rawFields: raw11)
        #expect(payload == .sleepSummary3(expected))
        #expect(expected.byteValues == [0x78, 0x19, 0x14, 0x02, 0x04, 0x02, 0x00, 0x00, 0x95, 0x00, 0x00])

        let shortBody = Data([0x78, 0x19, 0x14])
        let (nShort, pShort) = RingEvent.decodeEventBody(tag: 0x4F, body: shortBody)
        #expect(nShort == "sleep_summary_3")
        #expect(pShort == .raw(bytes: shortBody))
    }

    @Test("Decode Legacy IBI Event (Tag 0x44) filters physiological 300...2000 ms pairs safely")
    func testDecodeRawIBIEvent_0x44() {
        // 4 UInt16 LE pairs: 250 (too low), 850 (valid), 920 (valid), 2400 (too high) + trailing odd byte
        var body = Data([0xFE, 0xED])
        for val: UInt16 in [250, 850, 920, 2400] {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { body.append(contentsOf: $0) }
        }
        body.append(0xAA) // trailing odd byte ignored cleanly
        let slice = body[2...]
        #expect(slice.startIndex == 2)

        let (name, payload) = RingEvent.decodeEventBody(tag: 0x44, body: slice)
        #expect(name == "ibi_event")
        #expect(payload == .rawIBI(RawIBIEvent(ibiValuesMs: [850, 920], rawSampleCount: 4)))

        let shortBody = Data([0x52])
        let (nShort, pShort) = RingEvent.decodeEventBody(tag: 0x44, body: shortBody)
        #expect(nShort == "ibi_event")
        #expect(pShort == .raw(bytes: shortBody))
    }

    @Test("Decode SpO2 Events (Tags 0x6F & 0x70) support real Gen 3 multi-sample layout, legacy single-sample, and fallbacks")
    func testDecodeSpO2Events_0x6FAnd0x70() {
        // 1. Legacy single-sample layout: [spo2Percent (70...100), flags, ...] with non-zero Data slice
        let prefixed = Data([0xCC, 0xDD, 98, 0x01, 0x04])
        let slice = prefixed[2...]
        #expect(slice.startIndex == 2)

        let (n6F, p6F) = RingEvent.decodeEventBody(tag: 0x6F, body: slice)
        #expect(n6F == "spo2_event")
        let expected6F = SpO2Event(spo2Percent: 98, qualityOrFlags: 0x01, rawBody: Data([98, 0x01, 0x04]))
        #expect(p6F == .spo2(expected6F))
        #expect(expected6F.isValid == true)

        // 2. Real Gen 3 multi-sample 0x6F: [headerFlags=0x12, 98, 97, 98, 0xFF pad]
        let multiPrefixed = Data([0xAA, 0xBB, 0x12, 98, 97, 98, 0xFF])
        let multiSlice = multiPrefixed[2...]
        #expect(multiSlice.startIndex == 2)
        let (nMulti, pMulti) = RingEvent.decodeEventBody(tag: 0x6F, body: multiSlice)
        #expect(nMulti == "spo2_event")
        let expectedMulti = SpO2Event(
            spo2Percent: 98,
            spo2Values: [98, 97, 98],
            headerFlags: 0x12,
            rawBody: Data([0x12, 98, 97, 98, 0xFF])
        )
        #expect(pMulti == .spo2(expectedMulti))
        #expect(expectedMulti.isValid == true)

        // 3. Tag 0x70 ("spo2_smoothed")
        let (n70, p70) = RingEvent.decodeEventBody(tag: 0x70, body: Data([96, 0x02]))
        #expect(n70 == "spo2_smoothed")
        #expect(p70 == .spo2(SpO2Event(spo2Percent: 96, qualityOrFlags: 0x02, rawBody: Data([96, 0x02]))))

        // 4. Out-of-range SpO2 (< 70 or > 100) falls back to .raw
        let lowBody = Data([65, 0x01])
        #expect(RingEvent.decodeEventBody(tag: 0x6F, body: lowBody).1 == .raw(bytes: lowBody))
        let highBody = Data([105, 0x01])
        #expect(RingEvent.decodeEventBody(tag: 0x70, body: highBody).1 == .raw(bytes: highBody))

        // 5. Empty or non-SpO2 single byte falls back to .raw
        #expect(RingEvent.decodeEventBody(tag: 0x6F, body: Data()).1 == .raw(bytes: Data()))
        #expect(RingEvent.decodeEventBody(tag: 0x6F, body: Data([0x12])).1 == .raw(bytes: Data([0x12])))
    }

    @Test("Decode Activity Info (Tag 0x50) quiet MET sequence, active (steps, met) pairs, and header skip from real Gen 3 fw 2.10.4 captures")
    func testDecodeActivityInfo0x50() {
        // 1. Real captured quiet 0x50 payload: 1a 0e 0e 10 0d 0e 0d 0e 0e 0e 10 10 10 17 (with non-zero slice)
        let prefixed = Data([0xAA, 0xBB, 0x1A, 0x0E, 0x0E, 0x10, 0x0D, 0x0E, 0x0D, 0x0E, 0x0E, 0x0E, 0x10, 0x10, 0x10, 0x17])
        let slice = prefixed[2...]
        #expect(slice.startIndex == 2)

        let (name, payload) = RingEvent.decodeEventBody(tag: 0x50, body: slice)
        #expect(name == "activity_info")

        guard case .activityInfo(let activity) = payload else {
            Issue.record("Expected .activityInfo payload")
            return
        }
        #expect(activity.rawMetBytes == [0x1A, 0x0E, 0x0E, 0x10, 0x0D, 0x0E, 0x0D, 0x0E, 0x0E, 0x0E, 0x10, 0x10, 0x10, 0x17])
        #expect(activity.samples.count == 14)
        #expect(activity.metValues == [2.6, 1.4, 1.4, 1.6, 1.3, 1.4, 1.3, 1.4, 1.4, 1.4, 1.6, 1.6, 1.6, 2.3])
        #expect(activity.intervalSeconds == 60)
        #expect(activity.totalEstimatedSteps == 0)
        #expect(activity.activeMinutes == 6)
        #expect(activity.samples.allSatisfy { !$0.isActivePair })
        #expect(abs(activity.averageMet - (22.3 / 14.0)) < 1e-6)

        // 2. Real captured Dec 23 walking payload with (steps >= 50, metByte) pairs + trailing burst byte
        let walkBytes: [UInt8] = [12, 13, 12, 12, 12, 13, 74, 12, 209, 50, 83, 19, 143, 37, 76, 26, 100, 35, 53, 26, 70, 26, 208, 79, 72]
        let (walkName, walkPayload) = RingEvent.decodeEventBody(tag: 0x50, body: Data(walkBytes))
        #expect(walkName == "activity_info")
        guard case .activityInfo(let walkActivity) = walkPayload else {
            Issue.record("Expected .activityInfo payload for Dec 23 walking capture")
            return
        }
        #expect(walkActivity.totalEstimatedSteps == 1088)
        #expect(walkActivity.metValues.max() == 7.9)
        #expect(walkActivity.samples.filter(\.isActivePair).count == 10)
        #expect(walkActivity.samples.last == ActivitySample(minuteOffset: 24, metValue: 3.3, steps: 72, isActivePair: true))

        // 3. Mode header skip (< 9): 0x07 skipped cleanly while preserving minuteOffset alignment
        let headerBody = Data([0x07, 0x12, 0x0F, 0x0C, 0x09])
        let (_, headerPayload) = RingEvent.decodeEventBody(tag: 0x50, body: headerBody)
        guard case .activityInfo(let headerActivity) = headerPayload else {
            Issue.record("Expected .activityInfo payload for header skip test")
            return
        }
        #expect(headerActivity.samples.count == 4)
        #expect(headerActivity.samples[0] == ActivitySample(minuteOffset: 1, metValue: 1.8, steps: 0, isActivePair: false))
        #expect(headerActivity.samples[3] == ActivitySample(minuteOffset: 4, metValue: 0.9, steps: 0, isActivePair: false))

        // 4. Empty body falls back to .raw
        let (emptyName, emptyPayload) = RingEvent.decodeEventBody(tag: 0x50, body: Data())
        #expect(emptyName == "activity_info")
        #expect(emptyPayload == .raw(bytes: Data()))
    }

    @Test("Decode Motion Event (Tag 0x47) from real Gen 3 fw 2.10.4 4B/5B/6B captures and short fallback")
    func testDecodeMotionEvent0x47() {
        // 1. 4B idle capture: 42 64 29 ce (with non-zero startIndex slice)
        let idlePrefixed = Data([0xDE, 0xAD, 0x42, 0x64, 0x29, 0xCE])
        let idleSlice = idlePrefixed[2...]
        #expect(idleSlice.startIndex == 2)

        let (idleName, idlePayload) = RingEvent.decodeEventBody(tag: 0x47, body: idleSlice)
        #expect(idleName == "motion_event")
        let expectedIdle = MotionEvent(
            motionState: 2,
            motionSeconds: 2,
            axisX: 100,
            axisY: 41,
            axisZ: -50,
            stepSignal: nil,
            highActivityFlag: false,
            secondarySignal: nil
        )
        #expect(idlePayload == .motionEvent(expectedIdle))
        #expect(expectedIdle.estimatedMet == 1.2)
        #expect(expectedIdle.estimatedSteps == 0)

        // 4B payload with motionSeconds == 9 (< 10 threshold) still yields 0 steps / 1.2 MET
        let briefMotion = MotionEvent(motionState: 2, motionSeconds: 9, axisX: 10, axisY: 10, axisZ: 10)
        #expect(briefMotion.estimatedMet == 1.2)
        #expect(briefMotion.estimatedSteps == 0)

        // 2. 5B light movement capture: 4b 5c 3c d6 01
        let (lightName, lightPayload) = RingEvent.decodeEventBody(tag: 0x47, body: Data([0x4B, 0x5C, 0x3C, 0xD6, 0x01]))
        #expect(lightName == "motion_event")
        guard case .motionEvent(let light) = lightPayload else {
            Issue.record("Expected .motionEvent for 5B light capture")
            return
        }
        #expect(light.motionState == 2)
        #expect(light.motionSeconds == 11)
        #expect(light.axisX == 92)
        #expect(light.axisY == 60)
        #expect(light.axisZ == -42)
        #expect(light.stepSignal == 1)
        #expect(light.highActivityFlag == false)
        #expect(light.secondarySignal == nil)
        #expect(light.estimatedMet == 1.6)
        #expect(light.estimatedSteps == 1)

        // 3. 6B active walking capture: 7b 25 af 00 0e 04
        let (walkName, walkPayload) = RingEvent.decodeEventBody(tag: 0x47, body: Data([0x7B, 0x25, 0xAF, 0x00, 0x0E, 0x04]))
        #expect(walkName == "motion_event")
        guard case .motionEvent(let walk) = walkPayload else {
            Issue.record("Expected .motionEvent for 6B active walking capture")
            return
        }
        #expect(walk.motionState == 3)
        #expect(walk.motionSeconds == 27)
        #expect(walk.axisX == 37)
        #expect(walk.axisY == -81)
        #expect(walk.axisZ == 0)
        #expect(walk.stepSignal == 14)
        #expect(walk.highActivityFlag == false)
        #expect(walk.secondarySignal == 4)
        #expect(walk.estimatedMet == 2.9)
        #expect(walk.estimatedSteps == 14)
        #expect(walk.estimatedSteps <= Int(walk.motionSeconds))

        // 4. High-activity flag (bit 7 of b[4])
        let (_, highPayload) = RingEvent.decodeEventBody(tag: 0x47, body: Data([0x9E, 0x10, 0xF0, 0x05, 0x9E]))
        guard case .motionEvent(let high) = highPayload else {
            Issue.record("Expected .motionEvent for high-activity payload")
            return
        }
        #expect(high.motionSeconds == 30)
        #expect(high.stepSignal == 30)
        #expect(high.highActivityFlag == true)
        #expect(high.estimatedMet == 5.7)
        #expect(high.estimatedSteps == 42)

        // 5. Short (< 4B) payload falls back cleanly to .motion
        let shortBody = Data([0x42, 0x64, 0x29])
        let (shortName, shortPayload) = RingEvent.decodeEventBody(tag: 0x47, body: shortBody)
        #expect(shortName == "motion_event")
        #expect(shortPayload == .motion(intensityValues: [66.0, 100.0, 41.0]))
    }

    @Test("Decode Motion Period (Tag 0x6B) with 12-bit periodCode, 2-bit symbols, slice safety, and short fallback")
    func testDecodeMotionPeriod0x6B() {
        // b[0] = 0x2A -> leadingSymbolCount = (0x2A >> 4) & 0x03 = 2, periodCode high nibble = 0xA
        // b[1] = 0x34 -> periodCode = 0xA34
        // b[2] = 0x1B = 0b00_01_10_11 -> symbols [0, 1, 2, 3]
        // b[3] = 0xE4 = 0b11_10_01_00 -> symbols [3, 2, 1, 0]
        let prefixed = Data([0xFE, 0xED, 0x2A, 0x34, 0x1B, 0xE4])
        let slice = prefixed[2...]
        #expect(slice.startIndex == 2)

        let (name, payload) = RingEvent.decodeEventBody(tag: 0x6B, body: slice)
        #expect(name == "motion_period")
        let expected = MotionPeriod(
            periodCode: 0x0A34,
            leadingSymbolCount: 2,
            motionSymbols: [0, 1, 2, 3, 3, 2, 1, 0],
            rawBody: Data([0x2A, 0x34, 0x1B, 0xE4])
        )
        #expect(payload == .motionPeriod(expected))

        // 2-byte header-only payload decodes cleanly with empty motionSymbols
        let (_, headerOnly) = RingEvent.decodeEventBody(tag: 0x6B, body: Data([0x13, 0x05]))
        #expect(headerOnly == .motionPeriod(MotionPeriod(
            periodCode: 0x0305,
            leadingSymbolCount: 1,
            motionSymbols: [],
            rawBody: Data([0x13, 0x05])
        )))

        // Short (< 2B) payload falls back cleanly to .motion
        let (shortName, shortPayload) = RingEvent.decodeEventBody(tag: 0x6B, body: Data([0x3A]))
        #expect(shortName == "motion_period")
        #expect(shortPayload == .motion(intensityValues: [58.0]))
    }

    @Test("Decode Exercise HR Spectral Trace (Tag 0x73) and ACM Intensity (Tag 0x74) from real Gen 3 fw 2.10.4 captures")
    func testDecodeEhrTrace0x73AndAcmIntensity0x74() {
        // 1. Real captured 0x73 PPG pair:
        //    2b4d5800 16 00 4c4c0c caca04 3a3a03 7b7b01 + 2c4d5800 17 00 989800
        let ppg1Packet = Packet(tag: 0x73, payload: Data([
            0x2B, 0x4D, 0x58, 0x00,
            0x16, 0x00,
            0x4C, 0x4C, 0x0C,
            0xCA, 0xCA, 0x04,
            0x3A, 0x3A, 0x03,
            0x7B, 0x7B, 0x01
        ]))
        let ppg1Event = RingEvent.from(packet: ppg1Packet)
        #expect(ppg1Event.name == "ehr_trace_event")
        #expect(ppg1Event.timestampDeciseconds == 0x00584D2B)
        #expect(ppg1Event.payload == .ehrTrace(EhrTraceEvent(
            sequence: 0x16,
            channel: .ppg,
            peaks: [
                EhrSpectralPeak(bpmStart: 76, bpmEnd: 76, amplitude: 12),
                EhrSpectralPeak(bpmStart: 202, bpmEnd: 202, amplitude: 4),
                EhrSpectralPeak(bpmStart: 58, bpmEnd: 58, amplitude: 3),
                EhrSpectralPeak(bpmStart: 123, bpmEnd: 123, amplitude: 1)
            ]
        )))

        // Non-zero Data slice safety check on pair 2 (17 00 98 98 00)
        let prefixedPpg2 = Data([0xDE, 0xAD, 0x17, 0x00, 0x98, 0x98, 0x00])
        let slicePpg2 = prefixedPpg2[2...]
        #expect(slicePpg2.startIndex == 2)
        let (n2, p2) = RingEvent.decodeEventBody(tag: 0x73, body: slicePpg2)
        #expect(n2 == "ehr_trace_event")
        #expect(p2 == .ehrTrace(EhrTraceEvent(
            sequence: 0x17,
            channel: .ppg,
            peaks: [EhrSpectralPeak(bpmStart: 152, bpmEnd: 152, amplitude: 0)]
        )))

        // 2. Real captured 0x73 ACM channel: a74d5800 1c 01 34343c 546023 43431a 6c8015
        let acmPacket = Packet(tag: 0x73, payload: Data([
            0xA7, 0x4D, 0x58, 0x00,
            0x1C, 0x01,
            0x34, 0x34, 0x3C,
            0x54, 0x60, 0x23,
            0x43, 0x43, 0x1A,
            0x6C, 0x80, 0x15
        ]))
        let acmEvent = RingEvent.from(packet: acmPacket)
        #expect(acmEvent.payload == .ehrTrace(EhrTraceEvent(
            sequence: 0x1C,
            channel: .accelerometer,
            peaks: [
                EhrSpectralPeak(bpmStart: 52, bpmEnd: 52, amplitude: 60),
                EhrSpectralPeak(bpmStart: 84, bpmEnd: 96, amplitude: 35),
                EhrSpectralPeak(bpmStart: 67, bpmEnd: 67, amplitude: 26),
                EhrSpectralPeak(bpmStart: 108, bpmEnd: 128, amplitude: 21)
            ]
        )))
        #expect(EhrSpectralPeak(bpmStart: 84, bpmEnd: 96, amplitude: 35).midpointBpm == 90.0)

        // Short / unknown-channel 0x73 falls back to .raw
        #expect(RingEvent.decodeEventBody(tag: 0x73, body: Data([0x16])).1 == .raw(bytes: Data([0x16])))
        #expect(RingEvent.decodeEventBody(tag: 0x73, body: Data([0x16, 0x05, 0x4C, 0x4C, 0x0C])).1 == .raw(bytes: Data([0x16, 0x05, 0x4C, 0x4C, 0x0C])))

        // 3. Real captured 0x74 ACM intensity: 7c4d5800 0300 0700 1900 1d00 2b00 3b00 3200
        let acmIntPrefixed = Data([0xAA, 0xBB, 0x03, 0x00, 0x07, 0x00, 0x19, 0x00, 0x1D, 0x00, 0x2B, 0x00, 0x3B, 0x00, 0x32, 0x00])
        let acmIntSlice = acmIntPrefixed[2...]
        #expect(acmIntSlice.startIndex == 2)
        let (n74, p74) = RingEvent.decodeEventBody(tag: 0x74, body: acmIntSlice)
        #expect(n74 == "ehr_acm_intensity_event")
        #expect(p74 == .ehrAcmIntensity(EhrAcmIntensityEvent(intensities: [3, 7, 25, 29, 43, 59, 50])))

        // Short (< 2B) 0x74 falls back to .raw
        #expect(RingEvent.decodeEventBody(tag: 0x74, body: Data([0x03])).1 == .raw(bytes: Data([0x03])))
    }

    @Test("v0.9 Decode Gen 3 fw 2.10.4 remaining tags: 0x4A, 0x5C, 0x6C, 0x6D (9B & 13B), 0x43/0x45/0x61, and 0x77")
    func testDecodeV09TagsFromRealGen3Captures() {
        // 1. Tag 0x4A (ppg_amplitude): 10B real capture `71 3e 10 00 0e 00 0e 00 0e 00` with non-zero slice
        let raw4A = Data([0x71, 0x3E, 0x10, 0x00, 0x0E, 0x00, 0x0E, 0x00, 0x0E, 0x00])
        let slice4A = (Data([0xAA, 0xBB]) + raw4A)[2...]
        #expect(slice4A.startIndex == 2)
        let (n4A, p4A) = RingEvent.decodeEventBody(tag: 0x4A, body: slice4A)
        #expect(n4A == "ppg_amplitude")
        #expect(p4A == .ppgAmplitude(PPGAmplitudeEvent(
            headerValue: 0x3E71,
            valuesUInt16: [16, 14, 14, 14],
            rawBody: raw4A
        )))
        #expect(RingEvent.decodeEventBody(tag: 0x4A, body: Data([0x71])).1 == .raw(bytes: Data([0x71])))

        // 2. Tag 0x5C (sleep_session_meta): 4B real capture `28 4b 02 b0`
        let raw5C = Data([0x28, 0x4B, 0x02, 0xB0])
        let slice5C = (Data([0x11, 0x22]) + raw5C)[2...]
        let (n5C, p5C) = RingEvent.decodeEventBody(tag: 0x5C, body: slice5C)
        #expect(n5C == "sleep_session_meta")
        #expect(p5C == .sleepSessionMeta(SleepSessionMetaEvent(rawBytes: [0x28, 0x4B, 0x02, 0xB0], rawBody: raw5C)))
        #expect(RingEvent.decodeEventBody(tag: 0x5C, body: Data()).1 == .raw(bytes: Data()))

        // 3. Tag 0x6C (feature_session_event): 3B (`08 01 00`) & 7B (`03 02 02 00 00 00 00`) real captures
        let raw6CShort = Data([0x08, 0x01, 0x00])
        let (n6C1, p6C1) = RingEvent.decodeEventBody(tag: 0x6C, body: (Data([0xFF]) + raw6CShort)[1...])
        #expect(n6C1 == "feature_session_event")
        #expect(p6C1 == .featureSession(FeatureSessionEvent(featureId: 0x08, modeOrTransition: 0x01, stateOrFlags: 0x00, rawBody: raw6CShort)))

        let raw6CLong = Data([0x03, 0x02, 0x02, 0x00, 0x00, 0x00, 0x00])
        let (n6C2, p6C2) = RingEvent.decodeEventBody(tag: 0x6C, body: raw6CLong)
        #expect(n6C2 == "feature_session_event")
        #expect(p6C2 == .featureSession(FeatureSessionEvent(featureId: 0x03, modeOrTransition: 0x02, stateOrFlags: 0x02, rawBody: raw6CLong)))
        #expect(RingEvent.decodeEventBody(tag: 0x6C, body: Data([0x08, 0x01])).1 == .raw(bytes: Data([0x08, 0x01])))

        // 4. Tag 0x6D (signed_sensor_block): 9B Int16 LE (`00 8a ff b9 ff bc ff b1 ff`) & 13B Int24 LE (`00 c0 ff ff f9 ff ff da ff ff fa ff ff`)
        let raw6D9 = Data([0x00, 0x8A, 0xFF, 0xB9, 0xFF, 0xBC, 0xFF, 0xB1, 0xFF])
        let (n6D9, p6D9) = RingEvent.decodeEventBody(tag: 0x6D, body: (Data([0x01, 0x02]) + raw6D9)[2...])
        #expect(n6D9 == "signed_sensor_block")
        #expect(p6D9 == .signedSensorBlock(SignedSensorBlockEvent(
            headerByte: 0x00,
            int16Values: [-118, -71, -68, -79],
            int24Values: [],
            rawBody: raw6D9
        )))

        let raw6D13 = Data([0x00, 0xC0, 0xFF, 0xFF, 0xF9, 0xFF, 0xFF, 0xDA, 0xFF, 0xFF, 0xFA, 0xFF, 0xFF])
        let (n6D13, p6D13) = RingEvent.decodeEventBody(tag: 0x6D, body: raw6D13)
        #expect(n6D13 == "signed_sensor_block")
        #expect(p6D13 == .signedSensorBlock(SignedSensorBlockEvent(
            headerByte: 0x00,
            int16Values: [],
            int24Values: [-64, -7, -38, -6],
            rawBody: raw6D13
        )))
        #expect(RingEvent.decodeEventBody(tag: 0x6D, body: Data([0x00, 0x01])).1 == .raw(bytes: Data([0x00, 0x01])))

        // 5. Tags 0x43 / 0x45 / 0x61 (debug_log, debug_state, debug_data) with printable ASCII extraction
        let raw43 = Data("hr enable".utf8)
        let (n43, p43) = RingEvent.decodeEventBody(tag: 0x43, body: (Data([0xAA]) + raw43)[1...])
        #expect(n43 == "debug_log")
        #expect(p43 == .debug(RingDebugEvent(tag: 0x43, asciiMessage: "hr enable", rawBody: raw43)))

        let raw45 = Data([0x01, 0x00]) + Data("PPG_cont;25".utf8)
        let (n45, p45) = RingEvent.decodeEventBody(tag: 0x45, body: raw45)
        #expect(n45 == "debug_state")
        #expect(p45 == .debug(RingDebugEvent(tag: 0x45, asciiMessage: "PPG_cont;25", rawBody: raw45)))

        let raw61 = Data("EHR_NOK_MC".utf8)
        let (n61, p61) = RingEvent.decodeEventBody(tag: 0x61, body: raw61)
        #expect(n61 == "debug_data")
        #expect(p61 == .debug(RingDebugEvent(tag: 0x61, asciiMessage: "EHR_NOK_MC", rawBody: raw61)))

        let binary61 = Data([0x00, 0x01, 0x02, 0xFF])
        let (_, p61Bin) = RingEvent.decodeEventBody(tag: 0x61, body: binary61)
        #expect(p61Bin == .debug(RingDebugEvent(tag: 0x61, asciiMessage: nil, rawBody: binary61)))

        // 6. Tag 0x77 (spo2_dc_event): 24-bit LE optical baseline + short fallback
        let raw77 = Data([0x34, 0x12, 0x05, 0x01, 0x02])
        let (n77, p77) = RingEvent.decodeEventBody(tag: 0x77, body: (Data([0xEE]) + raw77)[1...])
        #expect(n77 == "spo2_dc_event")
        #expect(p77 == .spo2DC(SpO2DCEvent(baseValue24Bit: 0x051234, rawBody: raw77)))
        #expect(RingEvent.decodeEventBody(tag: 0x77, body: Data([0x34, 0x12])).1 == .raw(bytes: Data([0x34, 0x12])))
    }
}

