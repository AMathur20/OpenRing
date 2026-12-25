import Foundation

/// Sleep stages classified by the ring firmware.
public enum SleepStage: UInt8, Sendable, Codable, Equatable {
    case deep = 1
    case light = 2
    case rem = 3
    case awake = 4
    case unknown = 0
    
    public init(twoBitCode: UInt8) {
        switch twoBitCode & 0x03 {
        case 0: self = .deep
        case 1: self = .light
        case 2: self = .rem
        case 3: self = .awake
        default: self = .unknown
        }
    }
}

/// A 5-minute HRV telemetry window sample.
public struct HRVSample: Sendable, Codable, Equatable {
    public let averageHeartRateBpm: UInt8
    public let averageRmssdMs: UInt8
    
    public init(averageHeartRateBpm: UInt8, averageRmssdMs: UInt8) {
        self.averageHeartRateBpm = averageHeartRateBpm
        self.averageRmssdMs = averageRmssdMs
    }
}

/// 30-second sleep period physiological telemetry emitted during sleep (Tag 0x6A).
public struct SleepPeriodInfo: Sendable, Codable, Equatable {
    public let averageHeartRateBpm: Double
    public let heartRateTrend: Int8
    public let mzci: UInt8
    public let dzci: UInt8
    public let breathRatePerMin: Double
    public let breathVariability: Double
    public let motionCount: UInt8
    public let sleepState: UInt8
    public let cv: UInt16

    public init(
        averageHeartRateBpm: Double,
        heartRateTrend: Int8,
        mzci: UInt8,
        dzci: UInt8,
        breathRatePerMin: Double,
        breathVariability: Double,
        motionCount: UInt8,
        sleepState: UInt8,
        cv: UInt16
    ) {
        self.averageHeartRateBpm = averageHeartRateBpm
        self.heartRateTrend = heartRateTrend
        self.mzci = mzci
        self.dzci = dzci
        self.breathRatePerMin = breathRatePerMin
        self.breathVariability = breathVariability
        self.motionCount = motionCount
        self.sleepState = sleepState
        self.cv = cv
    }
}

/// 30-second sleep accelerometer statistics (MAD + finger angle) emitted during sleep (Tag 0x72).
public struct SleepAcmPeriod: Sendable, Codable, Equatable {
    public let madTmean: UInt16
    public let madMax: UInt16
    public let madIqr: UInt16
    public let angleTmean: UInt16
    public let angleMax: UInt16
    public let angleIqr: UInt16

    public init(
        madTmean: UInt16,
        madMax: UInt16,
        madIqr: UInt16,
        angleTmean: UInt16,
        angleMax: UInt16,
        angleIqr: UInt16
    ) {
        self.madTmean = madTmean
        self.madMax = madMax
        self.madIqr = madIqr
        self.angleTmean = angleTmean
        self.angleMax = angleMax
        self.angleIqr = angleIqr
    }

    /// Normalized 0.0...1.0 nocturnal motion intensity derived from MAD trimmed mean.
    public var normalizedMotionIntensity: Double {
        min(1.0, max(0.0, Double(madTmean) / 200.0))
    }
}

/// Chunked 30-second hardware sleep phase data emitted after sleep finalization (Tag 0x5A).
public struct SleepPhaseDataChunk: Sendable, Codable, Equatable {
    public let packetIndex: UInt8
    public let stages30s: [SleepStage]
    public let trailingPaddingSlots: Int

    public init(packetIndex: UInt8, stages30s: [SleepStage], trailingPaddingSlots: Int) {
        self.packetIndex = packetIndex
        self.stages30s = stages30s
        self.trailingPaddingSlots = trailingPaddingSlots
    }
}

/// Ring-reported nocturnal sleep start and end boundary window in ring deciseconds (Tag 0x76).
public struct BedtimePeriod: Sendable, Codable, Equatable {
    public let startRingDeciseconds: UInt32
    public let endRingDeciseconds: UInt32

    public init(startRingDeciseconds: UInt32, endRingDeciseconds: UInt32) {
        self.startRingDeciseconds = startRingDeciseconds
        self.endRingDeciseconds = endRingDeciseconds
    }

    public var durationSeconds: Double {
        guard endRingDeciseconds >= startRingDeciseconds else { return 0.0 }
        return Double(endRingDeciseconds - startRingDeciseconds) / 10.0
    }
}

/// 7-byte hardware sleep score contributor vector emitted in `sleep_summary_4` (Tag 0x58).
/// Verified Gen 3 fw 2.10.4 byte order (DEC-030):
/// `[0] Total Sleep (35%), [1] Deep (10%), [2] REM (10%), [3] Efficiency (10%), [4] Latency (10%), [5] Restfulness (15%), [6] Timing (10%)`.
public struct SleepSummaryContributors: Sendable, Codable, Equatable {
    public let rawScores: [UInt8]

    public init(rawScores: [UInt8]) {
        self.rawScores = rawScores
    }

    public var totalSleepScore: Int? { rawScores.count == 7 ? Int(rawScores[0]) : nil }
    public var deepSleepScore: Int? { rawScores.count == 7 ? Int(rawScores[1]) : nil }
    public var remSleepScore: Int? { rawScores.count == 7 ? Int(rawScores[2]) : nil }
    public var efficiencyScore: Int? { rawScores.count == 7 ? Int(rawScores[3]) : nil }
    public var latencyScore: Int? { rawScores.count == 7 ? Int(rawScores[4]) : nil }
    public var restfulnessScore: Int? { rawScores.count == 7 ? Int(rawScores[5]) : nil }
    public var timingScore: Int? { rawScores.count == 7 ? Int(rawScores[6]) : nil }

    /// Converts the 7-byte Gen 3 firmware contributor vector into `SleepContributors` (`DEC-030`).
    /// Returns `nil` when `rawScores.count != 7` or all bytes are zero.
    public func toSleepContributors() -> SleepContributors? {
        guard rawScores.count == 7, rawScores.contains(where: { $0 > 0 }) else { return nil }
        return SleepContributors(
            totalSleep: Int(rawScores[0]),
            efficiency: Int(rawScores[3]),
            deepSleep: Int(rawScores[1]),
            remSleep: Int(rawScores[2]),
            latency: Int(rawScores[4]),
            timing: Int(rawScores[6]),
            restfulness: Int(rawScores[5])
        )
    }
}

/// Hardware sleep summary 1: total asleep and awake 30-second epoch counts (Tag 0x49).
public struct SleepSummary1: Sendable, Codable, Equatable {
    public let asleepEpochs30s: UInt16
    public let awakeEpochs30s: UInt16

    public init(asleepEpochs30s: UInt16, awakeEpochs30s: UInt16) {
        self.asleepEpochs30s = asleepEpochs30s
        self.awakeEpochs30s = awakeEpochs30s
    }

    public var totalSeconds: Int {
        (Int(asleepEpochs30s) + Int(awakeEpochs30s)) * 30
    }

    public var efficiencyRatio: Double {
        let total = Int(asleepEpochs30s) + Int(awakeEpochs30s)
        guard total > 0 else { return 0.0 }
        return Double(asleepEpochs30s) / Double(total)
    }
}

/// Hardware sleep summary 2: stage epoch totals, total bed minutes, lowest HR, efficiency, flags, and average rMSSD (Tag 0x4C).
public struct SleepSummary2: Sendable, Codable, Equatable {
    public let stageEpochs30s: [UInt16]
    public let totalBedMinutes: UInt16
    public let lowestHeartRateBpm: UInt8
    public let efficiencyScore: UInt8
    public let flags: UInt8
    public let averageRmssdMs: UInt8

    public init(
        stageEpochs30s: [UInt16],
        totalBedMinutes: UInt16,
        lowestHeartRateBpm: UInt8,
        efficiencyScore: UInt8,
        flags: UInt8,
        averageRmssdMs: UInt8
    ) {
        self.stageEpochs30s = stageEpochs30s
        self.totalBedMinutes = totalBedMinutes
        self.lowestHeartRateBpm = lowestHeartRateBpm
        self.efficiencyScore = efficiencyScore
        self.flags = flags
        self.averageRmssdMs = averageRmssdMs
    }

    /// Overall firmware-computed Sleep Score (byte 11 of `0x4C`, matching the weighted `0x58` composite per DEC-030).
    public var firmwareSleepScore: UInt8 {
        efficiencyScore
    }
}

/// Hardware sleep summary 3: 11-byte summary payload preserved cleanly without guessing unverified offsets (Tag 0x4F).
public struct SleepSummary3: Sendable, Codable, Equatable {
    public let rawFields: Data

    public init(rawFields: Data) {
        self.rawFields = rawFields
    }

    public var byteValues: [UInt8] {
        Array(rawFields)
    }
}

/// Legacy/raw 16-bit LE inter-beat interval event filtered to physiological `300...2000 ms` range (Tag 0x44).
public struct RawIBIEvent: Sendable, Codable, Equatable {
    public let ibiValuesMs: [UInt16]
    public let rawSampleCount: Int

    public init(ibiValuesMs: [UInt16], rawSampleCount: Int) {
        self.ibiValuesMs = ibiValuesMs
        self.rawSampleCount = rawSampleCount
    }
}

/// Nocturnal blood oxygen saturation (SpO2) event (Tags 0x6F, 0x70).
/// Supports both multi-sample Gen 3 payloads (`[headerFlags][per-second SpO2 bytes...]`)
/// and single-sample legacy payloads (`[spo2Percent][qualityOrFlags]`).
public struct SpO2Event: Sendable, Codable, Equatable {
    public let spo2Percent: UInt8
    public let spo2Values: [UInt8]
    public let headerFlags: UInt8
    public let qualityOrFlags: UInt8
    public let rawBody: Data

    public init(spo2Percent: UInt8, spo2Values: [UInt8], headerFlags: UInt8, rawBody: Data) {
        self.spo2Percent = spo2Percent
        self.spo2Values = spo2Values
        self.headerFlags = headerFlags
        self.qualityOrFlags = headerFlags
        self.rawBody = rawBody
    }

    public init(spo2Percent: UInt8, qualityOrFlags: UInt8, rawBody: Data) {
        self.spo2Percent = spo2Percent
        self.spo2Values = (70...100).contains(spo2Percent) ? [spo2Percent] : []
        self.headerFlags = qualityOrFlags
        self.qualityOrFlags = qualityOrFlags
        self.rawBody = rawBody
    }

    public var isValid: Bool {
        if !spo2Values.isEmpty {
            return spo2Values.allSatisfy { (70...100).contains($0) }
        }
        return (70...100).contains(spo2Percent)
    }
}

/// Structural SpO2 DC optical baseline event (Tag 0x77).
public struct SpO2DCEvent: Sendable, Codable, Equatable {
    public let baseValue24Bit: UInt32
    public let rawBody: Data

    public init(baseValue24Bit: UInt32, rawBody: Data) {
        self.baseValue24Bit = baseValue24Bit
        self.rawBody = rawBody
    }
}

/// Hardware feature lifecycle/session transition event (Tag 0x6C, 3B and 7B Gen 3 payloads).
public struct FeatureSessionEvent: Sendable, Codable, Equatable {
    public let featureId: UInt8
    public let modeOrTransition: UInt8
    public let stateOrFlags: UInt8
    public let rawBody: Data

    public init(featureId: UInt8, modeOrTransition: UInt8, stateOrFlags: UInt8, rawBody: Data) {
        self.featureId = featureId
        self.modeOrTransition = modeOrTransition
        self.stateOrFlags = stateOrFlags
        self.rawBody = rawBody
    }
}

/// Firmware diagnostic/trace log event carrying optional printable ASCII text (Tags 0x43, 0x45, 0x61).
public struct RingDebugEvent: Sendable, Codable, Equatable {
    public let tag: UInt8
    public let asciiMessage: String?
    public let rawBody: Data

    public init(tag: UInt8, asciiMessage: String?, rawBody: Data) {
        self.tag = tag
        self.asciiMessage = asciiMessage
        self.rawBody = rawBody
    }
}

/// Structural nocturnal PPG amplitude block emitted at 30-second sleep cadence (Tag 0x4A).
public struct PPGAmplitudeEvent: Sendable, Codable, Equatable {
    public let headerValue: UInt16
    public let valuesUInt16: [UInt16]
    public let rawBody: Data

    public init(headerValue: UInt16, valuesUInt16: [UInt16], rawBody: Data) {
        self.headerValue = headerValue
        self.valuesUInt16 = valuesUInt16
        self.rawBody = rawBody
    }
}

/// Structural sleep session metadata record preserved losslessly (Tag 0x5C).
public struct SleepSessionMetaEvent: Sendable, Codable, Equatable {
    public let rawBytes: [UInt8]
    public let rawBody: Data

    public init(rawBytes: [UInt8], rawBody: Data) {
        self.rawBytes = rawBytes
        self.rawBody = rawBody
    }
}

/// Structural signed sensor block supporting both 9-byte (`[u8][4 x Int16 LE]`) and 13-byte (`[u8][4 x Int24 LE]`) Gen 3 payloads (Tag 0x6D).
public struct SignedSensorBlockEvent: Sendable, Codable, Equatable {
    public let headerByte: UInt8
    public let int16Values: [Int16]
    public let int24Values: [Int32]
    public let rawBody: Data

    public init(headerByte: UInt8, int16Values: [Int16], int24Values: [Int32], rawBody: Data) {
        self.headerByte = headerByte
        self.int16Values = int16Values
        self.int24Values = int24Values
        self.rawBody = rawBody
    }
}

/// A single decoded minute sample inside a Gen 3 `0x50` (`activity_info`) packet.
public struct ActivitySample: Sendable, Codable, Equatable {
    public let minuteOffset: Int
    public let metValue: Double
    public let steps: Int
    public let isActivePair: Bool

    public init(minuteOffset: Int, metValue: Double, steps: Int, isActivePair: Bool) {
        self.minuteOffset = minuteOffset
        self.metValue = metValue
        self.steps = steps
        self.isActivePair = isActivePair
    }
}

/// Minute-by-minute activity MET and step sequence emitted by the ring (Tag 0x50).
public struct ActivityInfoEvent: Sendable, Codable, Equatable {
    public let rawMetBytes: [UInt8]
    public let samples: [ActivitySample]
    public let metValues: [Double]
    public let intervalSeconds: Int

    public init(rawMetBytes: [UInt8], samples: [ActivitySample], intervalSeconds: Int = 60) {
        self.rawMetBytes = rawMetBytes
        self.samples = samples
        self.metValues = samples.map(\.metValue)
        self.intervalSeconds = intervalSeconds
    }

    public init(rawMetBytes: [UInt8], metValues: [Double], intervalSeconds: Int = 60) {
        self.rawMetBytes = rawMetBytes
        self.samples = metValues.enumerated().map { idx, met in
            ActivitySample(
                minuteOffset: idx,
                metValue: met,
                steps: SignalProcessor.estimateStepsFromMet(met, durationSeconds: intervalSeconds),
                isActivePair: false
            )
        }
        self.metValues = metValues
        self.intervalSeconds = intervalSeconds
    }

    /// Total decoded/estimated steps across all samples in this activity event.
    public var totalEstimatedSteps: Int {
        samples.reduce(0) { $0 + max(0, $1.steps) }
    }

    /// Total active minutes (`metValue >= 1.5`) covered by this event.
    public var activeMinutes: Int {
        guard intervalSeconds > 0 else { return 0 }
        let activeBins = samples.filter { $0.metValue >= 1.5 }.count
        return Int(round(Double(activeBins * intervalSeconds) / 60.0))
    }

    /// Mean MET across valid non-zero samples (`0.0` if empty or all non-wear).
    public var averageMet: Double {
        let valid = samples.map(\.metValue).filter { $0 > 0.0 }
        guard !valid.isEmpty else { return 0.0 }
        return valid.reduce(0.0, +) / Double(valid.count)
    }
}

/// 30-second daytime accelerometer motion event emitted by Gen 3 firmware (Tag 0x47, 4–6 bytes).
public struct MotionEvent: Sendable, Codable, Equatable {
    public let motionState: UInt8
    public let motionSeconds: UInt8
    public let axisX: Int8
    public let axisY: Int8
    public let axisZ: Int8
    public let stepSignal: UInt8?
    public let highActivityFlag: Bool
    public let secondarySignal: UInt8?

    public init(
        motionState: UInt8,
        motionSeconds: UInt8,
        axisX: Int8,
        axisY: Int8,
        axisZ: Int8,
        stepSignal: UInt8? = nil,
        highActivityFlag: Bool = false,
        secondarySignal: UInt8? = nil
    ) {
        self.motionState = motionState
        self.motionSeconds = min(30, motionSeconds)
        self.axisX = axisX
        self.axisY = axisY
        self.axisZ = axisZ
        self.stepSignal = stepSignal
        self.highActivityFlag = highActivityFlag
        self.secondarySignal = secondarySignal
    }

    /// Conservative 30-second window MET estimate used as a fallback before `0x50` activity summaries arrive.
    public var estimatedMet: Double {
        if motionSeconds == 0 || (stepSignal == nil && motionSeconds < 10) {
            return 1.2
        }
        if let signal = stepSignal {
            if signal == 0 && !highActivityFlag {
                return motionSeconds >= 15 ? 1.4 : 1.2
            }
            let activeRatio = Double(motionSeconds) / 30.0
            let rawMet = 1.4 + (Double(signal) * 0.08) + (activeRatio * 0.4) + (highActivityFlag ? 1.5 : 0.0)
            return round(min(8.0, max(1.5, rawMet)) * 10.0) / 10.0
        }
        // 4-byte payload with sustained motion (>= 10s) but no stepSignal byte
        let rawMet = 1.4 + (Double(motionSeconds) / 30.0) * 1.1
        return round(min(2.5, max(1.5, rawMet)) * 10.0) / 10.0
    }

    /// Conservative 30-second window step estimate used as a fallback before `0x50` activity summaries arrive.
    public var estimatedSteps: Int {
        if motionSeconds == 0 || (stepSignal == nil && motionSeconds < 10) {
            return 0
        }
        if let signal = stepSignal {
            if signal == 0 && !highActivityFlag {
                return 0
            }
            let multiplier = highActivityFlag ? 1.4 : 1.0
            let rawSteps = signal > 0 ? Int(round(Double(signal) * multiplier)) : Int(motionSeconds)
            let cap = Int(motionSeconds) * (highActivityFlag ? 2 : 1)
            return max(0, min(cap, rawSteps))
        }
        let fallbackSteps = SignalProcessor.estimateStepsFromMet(estimatedMet, durationSeconds: Int(motionSeconds))
        return max(0, min(Int(motionSeconds), fallbackSteps))
    }
}

/// Compact motion period summary carrying a 12-bit period code and packed 2-bit activity symbols (Tag 0x6B).
public struct MotionPeriod: Sendable, Codable, Equatable {
    public let periodCode: UInt16
    public let leadingSymbolCount: Int
    public let motionSymbols: [UInt8]
    public let rawBody: Data

    public init(periodCode: UInt16, leadingSymbolCount: Int, motionSymbols: [UInt8], rawBody: Data) {
        self.periodCode = periodCode
        self.leadingSymbolCount = leadingSymbolCount
        self.motionSymbols = motionSymbols
        self.rawBody = rawBody
    }
}

/// Single spectral frequency peak inside a Gen 3 Exercise HR trace packet (Tag 0x73).
public struct EhrSpectralPeak: Sendable, Codable, Equatable {
    public let bpmStart: UInt8
    public let bpmEnd: UInt8
    public let amplitude: UInt8

    public init(bpmStart: UInt8, bpmEnd: UInt8, amplitude: UInt8) {
        self.bpmStart = bpmStart
        self.bpmEnd = bpmEnd
        self.amplitude = amplitude
    }

    /// Midpoint frequency of this spectral peak in BPM.
    public var midpointBpm: Double {
        (Double(bpmStart) + Double(bpmEnd)) / 2.0
    }
}

/// Sensor channel carried by a Gen 3 Exercise HR trace packet (Tag 0x73).
public enum EhrTraceChannel: UInt8, Sendable, Codable, Equatable {
    case ppg = 0x00
    case accelerometer = 0x01
}

/// Gen 3 Exercise HR 512-point FFT spectral peak trace (Tag 0x73).
public struct EhrTraceEvent: Sendable, Codable, Equatable {
    public let sequence: UInt8
    public let channel: EhrTraceChannel
    public let peaks: [EhrSpectralPeak]

    public init(sequence: UInt8, channel: EhrTraceChannel, peaks: [EhrSpectralPeak]) {
        self.sequence = sequence
        self.channel = channel
        self.peaks = peaks
    }
}

/// Gen 3 Exercise HR 2-second accelerometer intensity bins (Tag 0x74).
public struct EhrAcmIntensityEvent: Sendable, Codable, Equatable {
    public let intensities: [UInt16]

    public init(intensities: [UInt16]) {
        self.intensities = intensities
    }
}

/// Typed representations of decoded Oura history event payloads.
public enum EventPayload: Sendable, Codable, Equatable {
    /// 5-minute rolling HRV and resting heart rate averages (Tag 0x5D).
    case hrv(samples: [HRVSample])
    
    /// Skin temperature readings in degrees Celsius (Tags 0x46, 0x69, 0x75).
    case temperature(temperaturesCelsius: [Double])
    
    /// On-device sleep stage classifications (Tags 0x4B, 0x4E).
    case sleepPhases(stages: [SleepStage])

    /// Chunked 30-second hardware sleep phase data (Tag 0x5A).
    case sleepPhaseDataChunk(SleepPhaseDataChunk)

    /// Ring-reported bedtime start/end window in ring deciseconds (Tag 0x76).
    case bedtimePeriod(BedtimePeriod)

    /// 7-byte hardware sleep score contributor vector (Tag 0x58).
    case sleepSummaryContributors(SleepSummaryContributors)

    /// Hardware sleep summary 1 (Tag 0x49).
    case sleepSummary1(SleepSummary1)

    /// Hardware sleep summary 2 (Tag 0x4C).
    case sleepSummary2(SleepSummary2)

    /// Hardware sleep summary 3 (Tag 0x4F).
    case sleepSummary3(SleepSummary3)

    /// Legacy/raw 16-bit LE inter-beat intervals (Tag 0x44).
    case rawIBI(RawIBIEvent)

    /// Blood oxygen saturation (SpO2) reading (Tags 0x6F, 0x70).
    case spo2(SpO2Event)

    /// Structural SpO2 DC optical baseline stream (Tag 0x77).
    case spo2DC(SpO2DCEvent)

    /// Hardware feature session/transition record (Tag 0x6C).
    case featureSession(FeatureSessionEvent)

    /// Firmware ASCII diagnostic/trace event (Tags 0x43, 0x45, 0x61).
    case debug(RingDebugEvent)

    /// Structural nocturnal PPG amplitude block (Tag 0x4A).
    case ppgAmplitude(PPGAmplitudeEvent)

    /// Structural sleep session metadata record (Tag 0x5C).
    case sleepSessionMeta(SleepSessionMetaEvent)

    /// Structural signed sensor telemetry block (Tag 0x6D).
    case signedSensorBlock(SignedSensorBlockEvent)
    
    /// High-resolution inter-beat intervals in milliseconds (Tags 0x44, 0x60, 0x80).
    case interBeatIntervals(ibiMs: [UInt16], quality: [UInt8])
    
    /// Accelerometer motion intensity (short 0x47, 0x6B, and 0x72 fallback).
    case motion(intensityValues: [Double])

    /// Minute-by-minute activity MET sequence (Tag 0x50).
    case activityInfo(ActivityInfoEvent)

    /// 30-second daytime accelerometer motion event (Tag 0x47).
    case motionEvent(MotionEvent)

    /// Compact motion period summary with 2-bit activity symbols (Tag 0x6B).
    case motionPeriod(MotionPeriod)

    /// Gen 3 Exercise HR spectral peak trace (Tag 0x73).
    case ehrTrace(EhrTraceEvent)

    /// Gen 3 Exercise HR 2-second accelerometer intensity bins (Tag 0x74).
    case ehrAcmIntensity(EhrAcmIntensityEvent)

    /// 30-second nocturnal sleep period telemetry (Tag 0x6A).
    case sleepPeriodInfo(SleepPeriodInfo)

    /// 30-second nocturnal sleep accelerometer statistics (Tag 0x72).
    case sleepAcmPeriod(SleepAcmPeriod)
    
    /// Wall clock time sync timestamp anchor (Tag 0x42).
    case timeSync(unixSeconds: UInt32)
    
    /// Ring hardware boot record (Tag 0x41).
    case ringStart(reason: UInt32, firmware: String)
    
    /// Unclassified or proprietary event payload preserved raw and lossless.
    case raw(bytes: Data)
}

