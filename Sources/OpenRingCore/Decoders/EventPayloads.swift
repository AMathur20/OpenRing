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

/// Typed representations of decoded Oura history event payloads.
public enum EventPayload: Sendable, Codable, Equatable {
    /// 5-minute rolling HRV and resting heart rate averages (Tag 0x5D).
    case hrv(samples: [HRVSample])
    
    /// Skin temperature readings in degrees Celsius (Tags 0x46, 0x69, 0x75).
    case temperature(temperaturesCelsius: [Double])
    
    /// On-device sleep stage classifications (Tags 0x4B, 0x4E, 0x5A).
    case sleepPhases(stages: [SleepStage])
    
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

