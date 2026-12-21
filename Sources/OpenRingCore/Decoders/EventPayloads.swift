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
public struct SleepSummaryContributors: Sendable, Codable, Equatable {
    public let rawScores: [UInt8]

    public init(rawScores: [UInt8]) {
        self.rawScores = rawScores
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
public struct SpO2Event: Sendable, Codable, Equatable {
    public let spo2Percent: UInt8
    public let qualityOrFlags: UInt8
    public let rawBody: Data

    public init(spo2Percent: UInt8, qualityOrFlags: UInt8, rawBody: Data) {
        self.spo2Percent = spo2Percent
        self.qualityOrFlags = qualityOrFlags
        self.rawBody = rawBody
    }

    public var isValid: Bool {
        (70...100).contains(spo2Percent)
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
    
    /// High-resolution inter-beat intervals in milliseconds (Tags 0x44, 0x60, 0x80).
    case interBeatIntervals(ibiMs: [UInt16], quality: [UInt8])
    
    /// Accelerometer motion intensity (Tags 0x47, 0x6B, and short 0x72 fallback).
    case motion(intensityValues: [Double])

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

