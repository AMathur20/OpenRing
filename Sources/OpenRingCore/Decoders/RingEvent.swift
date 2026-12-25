import Foundation

/// A single decoded history event from the Oura Ring circular flash buffer.
public struct RingEvent: Sendable, Equatable {
    public let tag: UInt8
    public let name: String
    /// Timestamp reported by the ring (in deciseconds, i.e., 1/10th of a second since ring epoch).
    public let timestampDeciseconds: UInt32
    /// Raw un-modified event body payload (excluding the 4-byte timestamp header).
    public let rawBody: Data
    /// Structured payload decode, or nil if using raw representation.
    public let payload: EventPayload
    
    public init(tag: UInt8, name: String, timestampDeciseconds: UInt32, rawBody: Data, payload: EventPayload) {
        self.tag = tag
        self.name = name
        self.timestampDeciseconds = timestampDeciseconds
        self.rawBody = rawBody
        self.payload = payload
    }
    
    /// Raw uptime offset computed naively from `timestampDeciseconds` relative to Unix epoch (1970).
    /// Oura ring timestamps are deciseconds since ring boot/epoch, not Unix epoch; prefer
    /// `anchoredTimestampMs(anchorRingDeciseconds:anchorUnixSeconds:)` with a `0x42` time-sync anchor.
    @available(*, deprecated, message: "Ring timestamps are deciseconds since ring epoch, not Unix epoch. Use anchoredTimestampMs(anchorRingDeciseconds:anchorUnixSeconds:) with a 0x42 time_sync anchor.")
    public var timestampDate: Date {
        // Ring deciseconds are 100ms units
        let seconds = Double(timestampDeciseconds) / 10.0
        return Date(timeIntervalSince1970: seconds)
    }

    /// Anchors this event's ring decisecond timestamp to Unix epoch milliseconds using a `0x42` time-sync anchor pair.
    public func anchoredTimestampMs(anchorRingDeciseconds: UInt32, anchorUnixSeconds: UInt32) -> Int64 {
        return Int64(anchorUnixSeconds) * 1000 + (Int64(self.timestampDeciseconds) - Int64(anchorRingDeciseconds)) * 100
    }
    
    /// Constructs and decodes a RingEvent from a raw protocol Packet.
    public static func from(packet: Packet) -> RingEvent {
        let tag = packet.tag
        let p = packet.payload
        
        let timestamp: UInt32
        let body: Data
        if p.count >= 4 {
            timestamp = p.withUnsafeBytes { ptr in
                ptr.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian
            }
            body = p.subdata(in: 4..<p.count)
        } else {
            timestamp = 0
            body = p
        }
        
        let (name, payload) = decodeEventBody(tag: tag, body: body)
        return RingEvent(
            tag: tag,
            name: name,
            timestampDeciseconds: timestamp,
            rawBody: body,
            payload: payload
        )
    }
    
    /// Dispatches decoding for known Oura history event tags.
    public static func decodeEventBody(tag: UInt8, body: Data) -> (String, EventPayload) {
        switch tag {
        case 0x41:
            // Boot event: [u32 reason][u8 unknown][fw a.b.c][bootloader a.b.c][api a.b.c]
            let reason: UInt32 = body.count >= 4 ? body.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian } : 0
            var fwString = "unknown"
            if body.count >= 8 {
                let base = body.startIndex
                fwString = "\(body[base + 5]).\(body[base + 6]).\(body[base + 7])"
            }
            return ("ring_start", .ringStart(reason: reason, firmware: fwString))
            
        case 0x42:
            // Time sync: u32 LE Unix timestamp
            let unix = body.count >= 4 ? body.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian } : 0
            return ("time_sync", .timeSync(unixSeconds: unix))

        case 0x43, 0x45, 0x61:
            // Firmware diagnostic/trace events carrying printable ASCII runs (>= 3 chars)
            let name = (tag == 0x43 ? "debug_log" : (tag == 0x45 ? "debug_state" : "debug_data"))
            guard !body.isEmpty else {
                return (name, .raw(bytes: body))
            }
            let b = Array(body)
            let ascii = extractPrintableASCII(from: b, minLength: 3)
            return (name, .debug(RingDebugEvent(tag: tag, asciiMessage: ascii, rawBody: Data(b))))
            
        case 0x44:
            // Legacy/raw IBI event: UInt16 LE pairs filtered to physiological 300...2000 ms
            guard body.count >= 2 else {
                return ("ibi_event", .raw(bytes: body))
            }
            let b = Array(body)
            let pairCount = b.count / 2
            var validIBIs: [UInt16] = []
            validIBIs.reserveCapacity(pairCount)
            for i in 0..<pairCount {
                let value = UInt16(b[i * 2]) | (UInt16(b[i * 2 + 1]) << 8)
                if (300...2000).contains(value) {
                    validIBIs.append(value)
                }
            }
            return ("ibi_event", .rawIBI(RawIBIEvent(ibiValuesMs: validIBIs, rawSampleCount: pairCount)))

        case 0x49:
            // Sleep summary 1 (4 bytes): [u16 LE asleepEpochs30s][u16 LE awakeEpochs30s]
            guard body.count >= 4 else {
                return ("sleep_summary_1", .raw(bytes: body))
            }
            let b = Array(body)
            let asleep = UInt16(b[0]) | (UInt16(b[1]) << 8)
            let awake = UInt16(b[2]) | (UInt16(b[3]) << 8)
            return ("sleep_summary_1", .sleepSummary1(SleepSummary1(
                asleepEpochs30s: asleep,
                awakeEpochs30s: awake
            )))

        case 0x4A:
            // Structural nocturnal PPG amplitude block (>= 2B; real Gen 3 fw 2.10.4 is 10B: [u16 LE header][4 x u16 LE])
            guard body.count >= 2 else {
                return ("ppg_amplitude", .raw(bytes: body))
            }
            let b = Array(body)
            let header = UInt16(b[0]) | (UInt16(b[1]) << 8)
            let remainingPairs = (b.count - 2) / 2
            var values: [UInt16] = []
            values.reserveCapacity(remainingPairs)
            for i in 0..<remainingPairs {
                let offset = 2 + (i * 2)
                values.append(UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8))
            }
            return ("ppg_amplitude", .ppgAmplitude(PPGAmplitudeEvent(
                headerValue: header,
                valuesUInt16: values,
                rawBody: Data(b)
            )))

        case 0x4C:
            // Sleep summary 2 (14 bytes): 4x u16 LE stageEpochs30s, u16 LE totalBedMinutes, 4x u8 [lowestHR, eff, flags, rmssd]
            guard body.count >= 14 else {
                return ("sleep_summary_2", .raw(bytes: body))
            }
            let b = Array(body)
            let stages: [UInt16] = [
                UInt16(b[0]) | (UInt16(b[1]) << 8),
                UInt16(b[2]) | (UInt16(b[3]) << 8),
                UInt16(b[4]) | (UInt16(b[5]) << 8),
                UInt16(b[6]) | (UInt16(b[7]) << 8)
            ]
            let totalBedMinutes = UInt16(b[8]) | (UInt16(b[9]) << 8)
            return ("sleep_summary_2", .sleepSummary2(SleepSummary2(
                stageEpochs30s: stages,
                totalBedMinutes: totalBedMinutes,
                lowestHeartRateBpm: b[10],
                efficiencyScore: b[11],
                flags: b[12],
                averageRmssdMs: b[13]
            )))

        case 0x4F:
            // Sleep summary 3 (11 bytes): preserve raw 11-byte field block without guessing unverified offsets
            guard body.count >= 11 else {
                return ("sleep_summary_3", .raw(bytes: body))
            }
            let fields = Data(body.prefix(11))
            return ("sleep_summary_3", .sleepSummary3(SleepSummary3(rawFields: fields)))

        case 0x46, 0x69, 0x75:
            // Temperatures: series of i16 LE centi-Celsius (decodes all complete 2-byte pairs)
            var temps: [Double] = []
            if body.count >= 2 {
                body.withUnsafeBytes { ptr in
                    let count = body.count / 2
                    for i in 0..<count {
                        let raw = ptr.loadUnaligned(fromByteOffset: i * 2, as: Int16.self).littleEndian
                        let celsius = Double(raw) / 100.0
                        if celsius >= -40.0 && celsius <= 85.0 {
                            temps.append(round(celsius * 100.0) / 100.0)
                        }
                    }
                }
            }
            let name = (tag == 0x46 ? "temp_event" : (tag == 0x69 ? "temp_period" : "sleep_temp"))
            return (name, .temperature(temperaturesCelsius: temps))
            
        case 0x5D:
            // HRV: pairs of (u8 avg_hr, u8 avg_rmssd) per 5-minute interval (decodes all complete 2-byte pairs)
            var samples: [HRVSample] = []
            if body.count >= 2 {
                var i = body.startIndex
                while i + 1 < body.endIndex {
                    let hr = body[i]
                    let rmssd = body[i + 1]
                    samples.append(HRVSample(averageHeartRateBpm: hr, averageRmssdMs: rmssd))
                    i += 2
                }
            }
            return ("hrv_event", .hrv(samples: samples))
            
        case 0x4B, 0x4E:
            // Legacy/Mock sleep stages: 2-bit hypnogram codes, 4 stages per byte (LSB-first)
            var stages: [SleepStage] = []
            for byte in body {
                stages.append(SleepStage(twoBitCode: (byte >> 0) & 0x03))
                stages.append(SleepStage(twoBitCode: (byte >> 2) & 0x03))
                stages.append(SleepStage(twoBitCode: (byte >> 4) & 0x03))
                stages.append(SleepStage(twoBitCode: (byte >> 6) & 0x03))
            }
            let name = (tag == 0x4B ? "sleep_phase_info" : "sleep_phase_details")
            return (name, .sleepPhases(stages: stages))

        case 0x58:
            // Sleep summary 4 (7 bytes): 7x UInt8 0..100 hardware sleep score contributor vector
            guard body.count >= 7 else {
                return ("sleep_summary_4", .raw(bytes: body))
            }
            let scores = Array(body.prefix(7))
            return ("sleep_summary_4", .sleepSummaryContributors(SleepSummaryContributors(rawScores: scores)))

        case 0x5A:
            // Gen 3 sleep phase data chunk: [u8 packetIndex][1..13B of 30s 2-bit stages, MSB-first]
            guard body.count >= 2 else {
                return ("sleep_phase_data", .raw(bytes: body))
            }
            let b = Array(body)
            let packetIndex = b[0]
            let stageBytes = b.dropFirst()
            var stages: [SleepStage] = []
            stages.reserveCapacity(stageBytes.count * 4)
            for byte in stageBytes {
                stages.append(SleepStage(twoBitCode: (byte >> 6) & 0x03))
                stages.append(SleepStage(twoBitCode: (byte >> 4) & 0x03))
                stages.append(SleepStage(twoBitCode: (byte >> 2) & 0x03))
                stages.append(SleepStage(twoBitCode: byte & 0x03))
            }
            var trailingFFBytes = 0
            for byte in stageBytes.reversed() {
                if byte == 0xFF {
                    trailingFFBytes += 1
                } else {
                    break
                }
            }
            return ("sleep_phase_data", .sleepPhaseDataChunk(SleepPhaseDataChunk(
                packetIndex: packetIndex,
                stages30s: stages,
                trailingPaddingSlots: trailingFFBytes * 4
            )))

        case 0x5C:
            // Structural sleep session metadata record (>= 1B; real Gen 3 fw 2.10.4 is 4B)
            guard !body.isEmpty else {
                return ("sleep_session_meta", .raw(bytes: body))
            }
            let b = Array(body)
            return ("sleep_session_meta", .sleepSessionMeta(SleepSessionMetaEvent(
                rawBytes: b,
                rawBody: Data(b)
            )))

        case 0x6C:
            // Feature session / transition event (>= 3B; real Gen 3 fw 2.10.4 emits 3B and 7B records)
            guard body.count >= 3 else {
                return ("feature_session_event", .raw(bytes: body))
            }
            let b = Array(body)
            return ("feature_session_event", .featureSession(FeatureSessionEvent(
                featureId: b[0],
                modeOrTransition: b[1],
                stateOrFlags: b[2],
                rawBody: Data(b)
            )))

        case 0x6D:
            // Structural signed sensor block: 13B = [u8 header][4 x Int24 LE], 9B (or other odd >= 3B) = [u8 header][N x Int16 LE]
            guard body.count >= 3 else {
                return ("signed_sensor_block", .raw(bytes: body))
            }
            let b = Array(body)
            let header = b[0]
            var int16Values: [Int16] = []
            var int24Values: [Int32] = []
            if b.count == 13 || ((b.count - 1) >= 3 && (b.count - 1) % 3 == 0 && (b.count - 1) % 2 != 0) {
                let count = (b.count - 1) / 3
                int24Values.reserveCapacity(count)
                for i in 0..<count {
                    let offset = 1 + (i * 3)
                    let raw24 = UInt32(b[offset]) | (UInt32(b[offset + 1]) << 8) | (UInt32(b[offset + 2]) << 16)
                    let signed24 = (raw24 & 0x0080_0000) != 0
                        ? Int32(bitPattern: raw24 | 0xFF00_0000)
                        : Int32(raw24)
                    int24Values.append(signed24)
                }
            } else {
                let count = (b.count - 1) / 2
                int16Values.reserveCapacity(count)
                for i in 0..<count {
                    let offset = 1 + (i * 2)
                    let raw16 = UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
                    int16Values.append(Int16(bitPattern: raw16))
                }
            }
            return ("signed_sensor_block", .signedSensorBlock(SignedSensorBlockEvent(
                headerByte: header,
                int16Values: int16Values,
                int24Values: int24Values,
                rawBody: Data(b)
            )))

        case 0x6F, 0x70:
            // SpO2 event: supports real Gen 3 multi-sample layout ([headerFlags][1s SpO2 bytes..., 0xFF pad])
            // AND single-sample legacy layout ([spo2Percent (70...100)][qualityOrFlags]).
            let name = (tag == 0x6F ? "spo2_event" : "spo2_smoothed")
            guard !body.isEmpty else {
                return (name, .raw(bytes: body))
            }
            let b = Array(body)
            if b.count >= 2 {
                // Trim trailing 0xFF padding bytes from multi-sample tail
                var tailEnd = b.count
                while tailEnd > 1 && b[tailEnd - 1] == 0xFF {
                    tailEnd -= 1
                }
                let validTail = b[1..<tailEnd].filter { (70...100).contains($0) }
                if !validTail.isEmpty {
                    let sorted = validTail.sorted()
                    let medianVal: UInt8
                    let mid = sorted.count / 2
                    if sorted.count % 2 == 1 {
                        medianVal = sorted[mid]
                    } else {
                        medianVal = UInt8((Int(sorted[mid - 1]) + Int(sorted[mid]) + 1) / 2)
                    }
                    return (name, .spo2(SpO2Event(
                        spo2Percent: medianVal,
                        spo2Values: Array(validTail),
                        headerFlags: b[0],
                        rawBody: Data(b)
                    )))
                }
                if (70...100).contains(b[0]) {
                    return (name, .spo2(SpO2Event(
                        spo2Percent: b[0],
                        spo2Values: [b[0]],
                        headerFlags: b[1],
                        rawBody: Data(b)
                    )))
                }
                return (name, .raw(bytes: body))
            } else {
                guard (70...100).contains(b[0]) else {
                    return (name, .raw(bytes: body))
                }
                return (name, .spo2(SpO2Event(
                    spo2Percent: b[0],
                    spo2Values: [b[0]],
                    headerFlags: 0,
                    rawBody: Data(b)
                )))
            }

        case 0x77:
            // Structural SpO2 DC optical baseline stream (>= 3B: 24-bit LE base value + compressed deltas)
            guard body.count >= 3 else {
                return ("spo2_dc_event", .raw(bytes: body))
            }
            let b = Array(body)
            let base24 = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16)
            return ("spo2_dc_event", .spo2DC(SpO2DCEvent(
                baseValue24Bit: base24,
                rawBody: Data(b)
            )))

        case 0x76:
            // Bedtime period window (8 bytes): [u32 LE startRingDeciseconds][u32 LE endRingDeciseconds]
            guard body.count >= 8 else {
                return ("bedtime_period", .raw(bytes: body))
            }
            let b = Array(body)
            let start = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
            let end = UInt32(b[4]) | (UInt32(b[5]) << 8) | (UInt32(b[6]) << 16) | (UInt32(b[7]) << 24)
            guard end >= start else {
                return ("bedtime_period", .raw(bytes: body))
            }
            return ("bedtime_period", .bedtimePeriod(BedtimePeriod(
                startRingDeciseconds: start,
                endRingDeciseconds: end
            )))
            
        case 0x60:
            // Nocturnal IBI and amplitude (14 bytes: 6x IBI high bytes, 6x amplitude bytes, 12-bit IBI LSBs + 4-bit shift)
            guard body.count >= 14 else {
                return ("ibi_and_amplitude", .raw(bytes: body))
            }
            let b = Array(body)
            let ampShift = min(Int(b[13] & 0x0F), 12)
            let extra12 = UInt16(b[12]) | (UInt16(b[13] >> 4) << 8)
            var ibis: [UInt16] = []
            var qualities: [UInt8] = []
            ibis.reserveCapacity(6)
            qualities.reserveCapacity(6)
            for i in 0..<6 {
                let lsb2 = (extra12 >> (2 * i)) & 0x03
                let ibi = ((UInt16(b[i]) << 2) | lsb2) * 2
                let amp = UInt32(b[6 + i]) << ampShift
                let quality: UInt8
                if amp == 0 {
                    quality = 0
                } else if amp < 500 {
                    quality = 1
                } else if amp < 1500 {
                    quality = 2
                } else {
                    quality = 3
                }
                ibis.append(ibi)
                qualities.append(quality)
            }
            return ("ibi_and_amplitude", .interBeatIntervals(ibiMs: ibis, quality: qualities))

        case 0x6A:
            // Sleep period info (10 bytes): [hr*2][trend][mzci][dzci][breath*8][breathVar*8][motion][state][cv u16 LE]
            guard body.count >= 10 else {
                return ("sleep_period_info", .raw(bytes: body))
            }
            let b = Array(body)
            let info = SleepPeriodInfo(
                averageHeartRateBpm: Double(b[0]) / 2.0,
                heartRateTrend: Int8(bitPattern: b[1]),
                mzci: b[2],
                dzci: b[3],
                breathRatePerMin: Double(b[4]) / 8.0,
                breathVariability: Double(b[5]) / 8.0,
                motionCount: b[6],
                sleepState: b[7],
                cv: UInt16(b[8]) | (UInt16(b[9]) << 8)
            )
            return ("sleep_period_info", .sleepPeriodInfo(info))

        case 0x72:
            // Sleep ACM period (12 bytes): 6x UInt16 LE [madTmean, madMax, madIqr, angleTmean, angleMax, angleIqr]
            guard body.count >= 12 else {
                return ("sleep_acm_period", .motion(intensityValues: body.map { Double($0) }))
            }
            let b = Array(body)
            let acm = SleepAcmPeriod(
                madTmean: UInt16(b[0]) | (UInt16(b[1]) << 8),
                madMax: UInt16(b[2]) | (UInt16(b[3]) << 8),
                madIqr: UInt16(b[4]) | (UInt16(b[5]) << 8),
                angleTmean: UInt16(b[6]) | (UInt16(b[7]) << 8),
                angleMax: UInt16(b[8]) | (UInt16(b[9]) << 8),
                angleIqr: UInt16(b[10]) | (UInt16(b[11]) << 8)
            )
            return ("sleep_acm_period", .sleepAcmPeriod(acm))

        case 0x73:
            // Exercise HR spectral trace (>= 2 bytes): [seq:1B][channel:1B][N x 3B (bpmStart, bpmEnd, amplitude)]
            guard body.count >= 2 else {
                return ("ehr_trace_event", .raw(bytes: body))
            }
            let b = Array(body)
            let seq = b[0]
            guard let channel = EhrTraceChannel(rawValue: b[1]) else {
                return ("ehr_trace_event", .raw(bytes: body))
            }
            let peakCount = (b.count - 2) / 3
            var peaks: [EhrSpectralPeak] = []
            peaks.reserveCapacity(peakCount)
            for i in 0..<peakCount {
                let offset = 2 + (i * 3)
                peaks.append(EhrSpectralPeak(
                    bpmStart: b[offset],
                    bpmEnd: b[offset + 1],
                    amplitude: b[offset + 2]
                ))
            }
            return ("ehr_trace_event", .ehrTrace(EhrTraceEvent(
                sequence: seq,
                channel: channel,
                peaks: peaks
            )))

        case 0x74:
            // Exercise HR 2-second ACM intensity bins (>= 2 bytes): N x UInt16 LE
            guard body.count >= 2 else {
                return ("ehr_acm_intensity_event", .raw(bytes: body))
            }
            let b = Array(body)
            let count = b.count / 2
            var intensities: [UInt16] = []
            intensities.reserveCapacity(count)
            for i in 0..<count {
                let value = UInt16(b[i * 2]) | (UInt16(b[i * 2 + 1]) << 8)
                intensities.append(value)
            }
            return ("ehr_acm_intensity_event", .ehrAcmIntensity(EhrAcmIntensityEvent(intensities: intensities)))

        case 0x80:
            // Green IBI + quality: pairs of bytes (ibi_ms = (b1 & 7) | (b0 << 3), q = (b1 >> 3) & 3)
            var ibis: [UInt16] = []
            var qualities: [UInt8] = []
            if body.count >= 2 {
                var i = body.startIndex
                while i + 1 < body.endIndex {
                    let b0 = body[i]
                    let b1 = body[i + 1]
                    let ibi = (UInt16(b1 & 0x07)) | (UInt16(b0) << 3)
                    let q = (b1 >> 3) & 0x03
                    ibis.append(ibi)
                    qualities.append(q)
                    i += 2
                }
            }
            return ("green_ibi_quality", .interBeatIntervals(ibiMs: ibis, quality: qualities))
            
        case 0x50:
            // Activity info: Gen 3 fw 2.10.4 packs 2-byte active pairs (steps >= 50, metByte),
            // single quiet MET bytes (9...49 -> 0.9...4.9 MET, 0 steps), and skips < 9 non-wear/mode headers.
            guard !body.isEmpty else {
                return ("activity_info", .raw(bytes: body))
            }
            let rawBytes = Array(body)
            var samples: [ActivitySample] = []
            samples.reserveCapacity(rawBytes.count)
            var i = 0
            while i < rawBytes.count {
                let b = rawBytes[i]
                if b >= 50 {
                    if i + 1 < rawBytes.count {
                        let met = min(18.0, SignalProcessor.decodeMetByte(rawBytes[i + 1]))
                        samples.append(ActivitySample(
                            minuteOffset: i,
                            metValue: met,
                            steps: Int(b),
                            isActivePair: true
                        ))
                        i += 2
                    } else {
                        let met = round(min(5.0, max(2.0, 1.5 + Double(b) / 40.0)) * 10.0) / 10.0
                        samples.append(ActivitySample(
                            minuteOffset: i,
                            metValue: met,
                            steps: Int(b),
                            isActivePair: true
                        ))
                        i += 1
                    }
                } else if b >= 9 {
                    let met = SignalProcessor.decodeMetByte(b)
                    samples.append(ActivitySample(
                        minuteOffset: i,
                        metValue: met,
                        steps: 0,
                        isActivePair: false
                    ))
                    i += 1
                } else {
                    i += 1
                }
            }
            return ("activity_info", .activityInfo(ActivityInfoEvent(
                rawMetBytes: rawBytes,
                samples: samples
            )))

        case 0x47:
            // 30-second motion event (4..6 bytes): [u8 state|sec][i8 x][i8 y][i8 z][opt u8 stepSignal|flags][opt u8 secondary]
            guard body.count >= 4 else {
                return ("motion_event", .motion(intensityValues: body.map { Double($0) }))
            }
            let b = Array(body)
            let motionState = b[0] >> 5
            let motionSeconds = min(30, b[0] & 0x1F)
            let axisX = Int8(bitPattern: b[1])
            let axisY = Int8(bitPattern: b[2])
            let axisZ = Int8(bitPattern: b[3])
            let stepSignal: UInt8? = b.count >= 5 ? (b[4] & 0x3F) : nil
            let highActivityFlag = b.count >= 5 ? ((b[4] & 0x80) != 0) : false
            let secondarySignal: UInt8? = b.count >= 6 ? (b[5] & 0x3F) : nil
            return ("motion_event", .motionEvent(MotionEvent(
                motionState: motionState,
                motionSeconds: motionSeconds,
                axisX: axisX,
                axisY: axisY,
                axisZ: axisZ,
                stepSignal: stepSignal,
                highActivityFlag: highActivityFlag,
                secondarySignal: secondarySignal
            )))

        case 0x6B:
            // Motion period (>= 2 bytes): 12-bit periodCode + leadingSymbolCount + packed 2-bit motion symbols
            guard body.count >= 2 else {
                return ("motion_period", .motion(intensityValues: body.map { Double($0) }))
            }
            let b = Array(body)
            let periodCode = (UInt16(b[0] & 0x0F) << 8) | UInt16(b[1])
            let leadingSymbolCount = Int((b[0] >> 4) & 0x03)
            var symbols: [UInt8] = []
            if b.count > 2 {
                let symbolBytes = b.dropFirst(2)
                symbols.reserveCapacity(symbolBytes.count * 4)
                for byte in symbolBytes {
                    symbols.append((byte >> 6) & 0x03)
                    symbols.append((byte >> 4) & 0x03)
                    symbols.append((byte >> 2) & 0x03)
                    symbols.append(byte & 0x03)
                }
            }
            return ("motion_period", .motionPeriod(MotionPeriod(
                periodCode: periodCode,
                leadingSymbolCount: leadingSymbolCount,
                motionSymbols: symbols,
                rawBody: Data(b)
            )))
            
        default:
            return ("unknown_0x\(String(format: "%02X", tag))", .raw(bytes: body))
        }
    }

    private static func extractPrintableASCII(from bytes: [UInt8], minLength: Int) -> String? {
        var runs: [String] = []
        var current: [UInt8] = []
        for byte in bytes {
            if byte >= 0x20 && byte <= 0x7E {
                current.append(byte)
            } else {
                if current.count >= minLength, let text = String(bytes: current, encoding: .ascii) {
                    runs.append(text)
                }
                current.removeAll(keepingCapacity: true)
            }
        }
        if current.count >= minLength, let text = String(bytes: current, encoding: .ascii) {
            runs.append(text)
        }
        return runs.isEmpty ? nil : runs.joined(separator: " | ")
    }
}

