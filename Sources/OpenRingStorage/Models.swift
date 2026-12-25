import Foundation
import OpenRingCore

/// Lossless raw immutable packet record stored in `raw_ingestion_log`.
public struct RawIngestionRecord: Codable, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "raw_ingestion_log"

    public let id: Int64
    public let receivedTimestampMs: Int64 // Unix Epoch ms
    public let packetType: UInt8
    public let sequenceId: Int
    public let framePayload: Data
    public let hexPayload: String
    /// Original ring clock timestamp in deciseconds (persisted in `v3_storage_hardening` for lossless deduplication).
    public let ringTimestampDecisec: Int64?

    /// Backwards-compatible alias for `receivedTimestampMs`.
    public var receivedTimestamp: Int64 { receivedTimestampMs }

    /// Inspector-oriented initializer accepting `UInt8` packet tag and preformatted hex preview.
    public init(
        id: Int64 = 0,
        receivedTimestampMs: Int64,
        packetType: UInt8,
        sequenceId: Int,
        hexPayload: String,
        framePayload: Data = Data(),
        ringTimestampDecisec: Int64? = nil
    ) {
        self.id = id
        self.receivedTimestampMs = receivedTimestampMs
        self.packetType = packetType
        self.sequenceId = sequenceId
        self.framePayload = framePayload
        self.hexPayload = hexPayload
        self.ringTimestampDecisec = ringTimestampDecisec
    }

    /// Backwards-compatible initializer accepting `Int` packetType and binary `Data` payload.
    public init(
        id: Int64? = nil,
        receivedTimestamp: Int64,
        packetType: Int,
        sequenceId: Int,
        framePayload: Data,
        ringTimestampDecisec: Int64? = nil
    ) {
        self.id = id ?? 0
        self.receivedTimestampMs = receivedTimestamp
        self.packetType = UInt8(clamping: packetType)
        self.sequenceId = sequenceId
        self.framePayload = framePayload
        self.hexPayload = Self.formatHexPreview(framePayload, maxBytes: 32)
        self.ringTimestampDecisec = ringTimestampDecisec
    }

    /// Formats up to `maxBytes` of raw payload bytes as a space-separated lowercase hex preview.
    public static func formatHexPreview(_ data: Data, maxBytes: Int = 32) -> String {
        guard !data.isEmpty else { return "" }
        let slice = data.prefix(maxBytes)
        let hex = slice.map { String(format: "%02x", $0) }.joined(separator: " ")
        if data.count > maxBytes {
            return "\(hex) … (\(data.count)B)"
        }
        return hex
    }
}

/// Aggregated per-tag statistics for raw packets persisted in `raw_ingestion_log`.
public struct RawTagSummary: Sendable, Identifiable, Equatable {
    public var id: UInt8 { tag }
    public let tag: UInt8
    public let tagName: String
    public let count: Int
    public let isRecognized: Bool
    public let latestHexPreview: String
    public let latestReceivedMs: Int64

    public init(
        tag: UInt8,
        tagName: String,
        count: Int,
        isRecognized: Bool,
        latestHexPreview: String,
        latestReceivedMs: Int64
    ) {
        self.tag = tag
        self.tagName = tagName
        self.count = count
        self.isRecognized = isRecognized
        self.latestHexPreview = latestHexPreview
        self.latestReceivedMs = latestReceivedMs
    }

    /// Maps an Oura history event tag to its human-readable name and whether `RingEvent` decodes it structurally.
    public static func tagMetadata(for tag: UInt8) -> (name: String, isRecognized: Bool) {
        switch tag {
        // Recognized structured decoders in RingEvent.decodeEventBody
        case 0x41: return ("ring_start", true)
        case 0x42: return ("time_sync", true)
        case 0x44: return ("ibi_event", true)
        case 0x46: return ("temp_event", true)
        case 0x69: return ("temp_period", true)
        case 0x75: return ("sleep_temp", true)
        case 0x49: return ("sleep_summary_1", true)
        case 0x4B: return ("sleep_phase_info", true)
        case 0x4C: return ("sleep_summary_2", true)
        case 0x4E: return ("sleep_phase_details", true)
        case 0x4F: return ("sleep_summary_3", true)
        case 0x58: return ("sleep_summary_4", true)
        case 0x5A: return ("sleep_phase_data", true)
        case 0x47: return ("motion_event", true)
        case 0x50: return ("activity_info", true)
        case 0x6B: return ("motion_period", true)
        case 0x72: return ("sleep_acm_period", true)
        case 0x5D: return ("hrv_event", true)
        case 0x60: return ("ibi_and_amplitude", true)
        case 0x6A: return ("sleep_period_info", true)
        case 0x6F: return ("spo2_event", true)
        case 0x70: return ("spo2_smoothed", true)
        case 0x73: return ("ehr_trace_event", true)
        case 0x74: return ("ehr_acm_intensity_event", true)
        case 0x76: return ("bedtime_period", true)
        case 0x77: return ("spo2_dc_event", true)
        case 0x80: return ("green_ibi_quality", true)

        // Newly decoded Gen 3 structural & diagnostic tags (v0.9)
        case 0x43: return ("debug_log", true)
        case 0x45: return ("debug_state", true)
        case 0x4A: return ("ppg_amplitude", true)
        case 0x5C: return ("sleep_session_meta", true)
        case 0x61: return ("debug_data", true)
        case 0x6C: return ("feature_session_event", true)
        case 0x6D: return ("signed_sensor_block", true)

        // Known Oura Gen 3 tags currently captured as `.raw`
        case 0x5B: return ("ble_connection (raw)", false)
        case 0x67: return ("raw_ppg_summary (raw)", false)
        case 0x68: return ("raw_ppg_data (raw)", false)
        case 0x7E: return ("real_steps_features_1 (raw)", false)
        case 0x7F: return ("real_steps_features_2 (raw)", false)
        default:
            return ("unknown_0x\(String(format: "%02X", tag))", false)
        }
    }
}

/// Notification emitted by `SyncCoordinator` when a sync batch or live stream burst finishes persisting & evaluating.
public struct SyncCompletionEvent: Sendable, Equatable {
    public let completedAt: Date
    public let eventsProcessed: Int
    public let evaluationDate: String?

    public init(
        completedAt: Date = Date(),
        eventsProcessed: Int,
        evaluationDate: String? = nil
    ) {
        self.completedAt = completedAt
        self.eventsProcessed = eventsProcessed
        self.evaluationDate = evaluationDate
    }
}

/// 5-minute interval biometric sample stored in `biometric_samples`.
public struct BiometricSampleRecord: Codable, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "biometric_samples"

    public var id: Int64 { timestamp }
    public let timestamp: Int64 // Unix Epoch ms
    public let heartRateBpm: Double
    public let rmssdMs: Double
    public let motionIntensity: Double
    public let ppgSignalQuality: Double
    /// Telemetry origin tag (e.g. `"hrv_0x5D"`, `"ibi_0x80"`, `"period_0x6A"`) persisted in `v8_sleep_firmware_calibration`.
    public let source: String?

    public init(
        timestamp: Int64,
        heartRateBpm: Double,
        rmssdMs: Double,
        motionIntensity: Double,
        ppgSignalQuality: Double,
        source: String? = nil
    ) {
        self.timestamp = timestamp
        self.heartRateBpm = heartRateBpm
        self.rmssdMs = rmssdMs
        self.motionIntensity = motionIntensity
        self.ppgSignalQuality = ppgSignalQuality
        self.source = source
    }
}

/// Nocturnal skin temperature sample stored in `temperature_telemetry`.
public struct TemperatureTelemetryRecord: Codable, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "temperature_telemetry"

    public var id: Int64 { timestamp }
    public let timestamp: Int64 // Unix Epoch ms
    public let rawCelsius: Double
    public let baselineOffsetCelsius: Double

    public init(timestamp: Int64, rawCelsius: Double, baselineOffsetCelsius: Double) {
        self.timestamp = timestamp
        self.rawCelsius = rawCelsius
        self.baselineOffsetCelsius = baselineOffsetCelsius
    }
}

/// Overnight blood oxygen saturation sample persisted in `spo2_samples` (`v10_spo2_and_stress`).
public struct SpO2SampleRecord: Codable, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "spo2_samples"

    public var id: Int64 { timestamp }
    public let timestamp: Int64 // Unix Epoch ms
    public let spo2Percent: Double
    public let qualityOrFlags: Int
    public let tag: Int

    public init(
        timestamp: Int64,
        spo2Percent: Double,
        qualityOrFlags: Int = 0,
        tag: Int = 0x6F
    ) {
        self.timestamp = timestamp
        self.spo2Percent = spo2Percent
        self.qualityOrFlags = qualityOrFlags
        self.tag = tag
    }
}

/// Classified sleep episode record stored in `sleep_episodes`.
public struct SleepEpisodeRecord: Codable, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "sleep_episodes"

    public var id: String { sessionId }
    public let sessionId: String
    public let startTime: Int64
    public let endTime: Int64
    public let durationSeconds: Int
    public let efficiencyRatio: Double
    public let deepSleepSeconds: Int
    public let remSleepSeconds: Int
    public let lightSleepSeconds: Int
    public let awakeSeconds: Int
    public let lowestHeartRate: Int
    public let averageHeartRate: Double
    public let averageRmssd: Double
    public let temperatureDeviation: Double
    /// Chronological 5-minute hardware sleep stages decoded from `0x4B`/`0x4E`/`0x5A` packets, if available.
    public let sleepStages: [SleepStage]?
    /// Nocturnal respiratory rate in breaths/min aggregated from Gen 3 `0x6A` (`sleep_period_info`) telemetry (`v5_respiratory_rate`).
    public let averageRespiratoryRate: Double?
    /// Overall firmware Sleep Score from Gen 3 `0x4C` (`SleepSummary2.firmwareSleepScore`, `1...100`, `v8_sleep_firmware_calibration`).
    public let firmwareSleepScore: Int?
    /// Hardware 7-factor Sleep Contributors decoded from Gen 3 `0x58` (`SleepSummaryContributors`, `v8_sleep_firmware_calibration`).
    public let firmwareContributors: SleepContributors?
    /// Raw 30-second `0x5A` wake transitions/hour captured prior to 5-minute hypnogram downsampling (`v8_sleep_firmware_calibration`).
    public let rawWakeTransitionsPerHour: Double?
    /// Raw 30-second `0x5A` sleep onset latency in minutes captured prior to 5-minute downsampling (`v8_sleep_firmware_calibration`).
    public let rawLatencyMinutes: Double?
    /// Raw 30-second `0x72`/`0x6A` nocturnal high-motion burst ratio (`> 0.30`) in `[startTime, endTime]` (`v8_sleep_firmware_calibration`).
    public let rawHighMotionBurstRatio: Double?
    /// Overnight mean blood oxygen saturation (`%`) aggregated from `0x6F`/`0x70` samples (`v10_spo2_and_stress`).
    public let averageSpO2: Double?
    /// Overnight minimum blood oxygen saturation (`%`) aggregated from `0x6F`/`0x70` samples (`v10_spo2_and_stress`).
    public let lowestSpO2: Double?
    /// Number of valid overnight SpO2 samples aggregated for this sleep episode (`v10_spo2_and_stress`).
    public let spo2SampleCount: Int?
    /// Non-diagnostic overnight breathing regularity wellness tier (`v10_spo2_and_stress`, `DEC-005`).
    public let breathingRegularityTier: BreathingRegularityTier?

    public init(
        sessionId: String,
        startTime: Int64,
        endTime: Int64,
        durationSeconds: Int,
        efficiencyRatio: Double,
        deepSleepSeconds: Int,
        remSleepSeconds: Int,
        lightSleepSeconds: Int,
        awakeSeconds: Int,
        lowestHeartRate: Int,
        averageHeartRate: Double,
        averageRmssd: Double,
        temperatureDeviation: Double,
        sleepStages: [SleepStage]? = nil,
        averageRespiratoryRate: Double? = nil,
        firmwareSleepScore: Int? = nil,
        firmwareContributors: SleepContributors? = nil,
        rawWakeTransitionsPerHour: Double? = nil,
        rawLatencyMinutes: Double? = nil,
        rawHighMotionBurstRatio: Double? = nil,
        averageSpO2: Double? = nil,
        lowestSpO2: Double? = nil,
        spo2SampleCount: Int? = nil,
        breathingRegularityTier: BreathingRegularityTier? = nil
    ) {
        self.sessionId = sessionId
        self.startTime = startTime
        self.endTime = endTime
        self.durationSeconds = durationSeconds
        self.efficiencyRatio = efficiencyRatio
        self.deepSleepSeconds = deepSleepSeconds
        self.remSleepSeconds = remSleepSeconds
        self.lightSleepSeconds = lightSleepSeconds
        self.awakeSeconds = awakeSeconds
        self.lowestHeartRate = lowestHeartRate
        self.averageHeartRate = averageHeartRate
        self.averageRmssd = averageRmssd
        self.temperatureDeviation = temperatureDeviation
        self.sleepStages = sleepStages
        self.averageRespiratoryRate = averageRespiratoryRate
        self.firmwareSleepScore = firmwareSleepScore
        self.firmwareContributors = firmwareContributors
        self.rawWakeTransitionsPerHour = rawWakeTransitionsPerHour
        self.rawLatencyMinutes = rawLatencyMinutes
        self.rawHighMotionBurstRatio = rawHighMotionBurstRatio
        self.averageSpO2 = averageSpO2
        self.lowestSpO2 = lowestSpO2
        self.spo2SampleCount = spo2SampleCount
        self.breathingRegularityTier = breathingRegularityTier
    }
}

/// Daily computed readiness and sleep score aggregate stored in `daily_evaluations`.
public struct DailyEvaluationRecord: Codable, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "daily_evaluations"

    public var id: String { evaluationDate }
    public let evaluationDate: String // 'YYYY-MM-DD'
    public let readinessScore: Int
    public let sleepScore: Int
    public let rhrBaseline: Double
    public let hrvBaseline: Double
    /// Rolling 14-day nocturnal skin temperature baseline in °C (persisted in `v2_testable_columns`).
    public let temperatureBaseline: Double?
    /// Slow 60-day resting heart rate EMA baseline in bpm (persisted in `v4_dec024_scoring_v2`).
    public let rhrBaseline60d: Double?
    /// Slow 60-day HRV rMSSD EMA baseline in ms (persisted in `v4_dec024_scoring_v2`).
    public let hrvBaseline60d: Double?
    /// Rolling 14-day total sleep duration EMA baseline in minutes (persisted in `v4_dec024_scoring_v2`).
    public let sleepDurationBaseline14d: Double?
    /// Slow 60-day total sleep duration EMA baseline in minutes (persisted in `v4_dec024_scoring_v2`).
    public let sleepDurationBaseline60d: Double?
    /// Hours remaining after the lowest smoothed nocturnal heart rate (6-Hour Recovery Index, `v4_dec024_scoring_v2`).
    public let recoveryIndexHours: Double?
    /// Full 7-factor DEC-024 Sleep Score v2 contributor breakdown (persisted as JSON in `v4_dec024_scoring_v2`).
    public let sleepContributors: SleepContributors?
    /// Full 3-pillar DEC-024 Readiness Score v2 contributor breakdown (persisted as JSON in `v4_dec024_scoring_v2`).
    public let readinessContributors: ReadinessContributors?
    /// Nightly nocturnal respiratory rate in breaths/min (`v5_respiratory_rate`).
    public let nocturnalRespiratoryRate: Double?
    /// Rolling 14-day nocturnal respiratory rate EMA baseline in breaths/min (`v5_respiratory_rate`).
    public let respiratoryRateBaseline: Double?
    public let aiSynthesisMarkdown: String?
    public let aiModelTag: String?
    /// Unix epoch ms when `aiSynthesisMarkdown` was generated (`v6_ai_synthesis_metadata`).
    public let aiSynthesisGeneratedAt: Int64?
    /// Overnight sleep data source active when `aiSynthesisMarkdown` was generated (`"raw_sensors"` or `"ring_burst"`, `v6_ai_synthesis_metadata`).
    public let aiSynthesisSource: String?
    /// Overnight average blood oxygen saturation (`%`) mirrored for trend queries (`v10_spo2_and_stress`).
    public let overnightSpO2Average: Double?
    /// Non-diagnostic overnight breathing regularity wellness tier mirrored for trend queries (`v10_spo2_and_stress`).
    public let breathingRegularityTier: BreathingRegularityTier?
    public let generatedAt: Int64

    public init(
        evaluationDate: String,
        readinessScore: Int,
        sleepScore: Int,
        rhrBaseline: Double,
        hrvBaseline: Double,
        temperatureBaseline: Double? = nil,
        rhrBaseline60d: Double? = nil,
        hrvBaseline60d: Double? = nil,
        sleepDurationBaseline14d: Double? = nil,
        sleepDurationBaseline60d: Double? = nil,
        recoveryIndexHours: Double? = nil,
        sleepContributors: SleepContributors? = nil,
        readinessContributors: ReadinessContributors? = nil,
        nocturnalRespiratoryRate: Double? = nil,
        respiratoryRateBaseline: Double? = nil,
        aiSynthesisMarkdown: String? = nil,
        aiModelTag: String? = nil,
        aiSynthesisGeneratedAt: Int64? = nil,
        aiSynthesisSource: String? = nil,
        overnightSpO2Average: Double? = nil,
        breathingRegularityTier: BreathingRegularityTier? = nil,
        generatedAt: Int64
    ) {
        self.evaluationDate = evaluationDate
        self.readinessScore = readinessScore
        self.sleepScore = sleepScore
        self.rhrBaseline = rhrBaseline
        self.hrvBaseline = hrvBaseline
        self.temperatureBaseline = temperatureBaseline
        self.rhrBaseline60d = rhrBaseline60d
        self.hrvBaseline60d = hrvBaseline60d
        self.sleepDurationBaseline14d = sleepDurationBaseline14d
        self.sleepDurationBaseline60d = sleepDurationBaseline60d
        self.recoveryIndexHours = recoveryIndexHours
        self.sleepContributors = sleepContributors
        self.readinessContributors = readinessContributors
        self.nocturnalRespiratoryRate = nocturnalRespiratoryRate
        self.respiratoryRateBaseline = respiratoryRateBaseline
        self.aiSynthesisMarkdown = aiSynthesisMarkdown
        self.aiModelTag = aiModelTag
        self.aiSynthesisGeneratedAt = aiSynthesisGeneratedAt
        self.aiSynthesisSource = aiSynthesisSource
        self.overnightSpO2Average = overnightSpO2Average
        self.breathingRegularityTier = breathingRegularityTier
        self.generatedAt = generatedAt
    }
}

/// Aggregated daytime biometric and skin-temperature summary for a local calendar date,
/// excluding timestamps that fall within any overlapping sleep episodes.
public struct DaytimeBiometricsSummary: Sendable, Equatable {
    public let dateString: String
    public let sampleCount: Int
    public let latestHeartRateBpm: Double?
    public let averageHeartRateBpm: Double?
    public let minHeartRateBpm: Double?
    public let maxHeartRateBpm: Double?
    public let averageRmssdMs: Double?
    public let latestTemperatureCelsius: Double?
    public let temperatureSampleCount: Int
    public let latestSampleTimestampMs: Int64?
    public let samples: [BiometricSampleRecord]

    public init(
        dateString: String,
        sampleCount: Int,
        latestHeartRateBpm: Double?,
        averageHeartRateBpm: Double?,
        minHeartRateBpm: Double?,
        maxHeartRateBpm: Double?,
        averageRmssdMs: Double?,
        latestTemperatureCelsius: Double?,
        temperatureSampleCount: Int,
        latestSampleTimestampMs: Int64?,
        samples: [BiometricSampleRecord]
    ) {
        self.dateString = dateString
        self.sampleCount = sampleCount
        self.latestHeartRateBpm = latestHeartRateBpm
        self.averageHeartRateBpm = averageHeartRateBpm
        self.minHeartRateBpm = minHeartRateBpm
        self.maxHeartRateBpm = maxHeartRateBpm
        self.averageRmssdMs = averageRmssdMs
        self.latestTemperatureCelsius = latestTemperatureCelsius
        self.temperatureSampleCount = temperatureSampleCount
        self.latestSampleTimestampMs = latestSampleTimestampMs
        self.samples = samples
    }
}

/// 1-minute aligned daytime/activity MET & estimated step interval stored in `activity_intervals` (`v7_activity_steps`).
public struct ActivityIntervalRecord: Codable, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "activity_intervals"

    public var id: Int64 { timestampMs }
    public let timestampMs: Int64
    public let metValue: Double
    public let estimatedSteps: Int
    public let activeSeconds: Int
    public let activeCalories: Double
    /// Telemetry source tag (`"activity_0x50"` preferred over `"motion_0x47"` fallback).
    public let source: String

    public init(
        timestampMs: Int64,
        metValue: Double,
        estimatedSteps: Int,
        activeSeconds: Int,
        activeCalories: Double,
        source: String
    ) {
        self.timestampMs = timestampMs
        self.metValue = metValue
        self.estimatedSteps = estimatedSteps
        self.activeSeconds = activeSeconds
        self.activeCalories = activeCalories
        self.source = source
    }
}

/// Aggregated daily steps, distance, active calories, intensity zones, and 24-hour breakdown for a local calendar date.
public struct DailyActivitySummary: Sendable, Codable, Equatable, Identifiable {
    public var id: String { dateString }
    public let dateString: String // 'YYYY-MM-DD'
    public let totalSteps: Int
    public let stepGoal: Int
    public let estimatedDistanceMeters: Double
    public let activeCalories: Double
    public let lowActivityMinutes: Int
    public let mediumActivityMinutes: Int
    public let highActivityMinutes: Int
    public let totalActiveMinutes: Int
    public let peakMet: Double
    public let intervalCount: Int
    /// 24-element hourly step totals (`0...23`) in the requested local `TimeZone`.
    public let hourlySteps: [Int]
    /// `true` when at least one `0x50` (`activity_0x50`) MET interval contributed to this date's totals.
    public let usesActivityMetPackets: Bool

    /// Fractional progress (`0.0...1.0`) toward `stepGoal`.
    public var goalProgress: Double {
        stepGoal > 0 ? min(1.0, max(0.0, Double(totalSteps) / Double(stepGoal))) : 0.0
    }

    public init(
        dateString: String,
        totalSteps: Int,
        stepGoal: Int,
        estimatedDistanceMeters: Double,
        activeCalories: Double,
        lowActivityMinutes: Int,
        mediumActivityMinutes: Int,
        highActivityMinutes: Int,
        totalActiveMinutes: Int,
        peakMet: Double,
        intervalCount: Int,
        hourlySteps: [Int],
        usesActivityMetPackets: Bool
    ) {
        self.dateString = dateString
        self.totalSteps = totalSteps
        self.stepGoal = stepGoal
        self.estimatedDistanceMeters = estimatedDistanceMeters
        self.activeCalories = activeCalories
        self.lowActivityMinutes = lowActivityMinutes
        self.mediumActivityMinutes = mediumActivityMinutes
        self.highActivityMinutes = highActivityMinutes
        self.totalActiveMinutes = totalActiveMinutes
        self.peakMet = peakMet
        self.intervalCount = intervalCount
        self.hourlySteps = hourlySteps
        self.usesActivityMetPackets = usesActivityMetPackets
    }
}

/// Summary returned by `SyncCoordinator.reprocessStoredRawPackets(recomputeEvaluations:)`.
public struct RawReprocessSummary: Sendable, Equatable {
    public let rawPacketsScanned: Int
    public let biometricSamplesUpdated: Int
    public let temperatureSamplesUpdated: Int
    public let sleepEpisodesSynthesized: Int
    public let dailyEvaluationsUpdated: Int
    public let activityIntervalsUpdated: Int

    public init(
        rawPacketsScanned: Int,
        biometricSamplesUpdated: Int,
        temperatureSamplesUpdated: Int,
        sleepEpisodesSynthesized: Int,
        dailyEvaluationsUpdated: Int,
        activityIntervalsUpdated: Int = 0
    ) {
        self.rawPacketsScanned = rawPacketsScanned
        self.biometricSamplesUpdated = biometricSamplesUpdated
        self.temperatureSamplesUpdated = temperatureSamplesUpdated
        self.sleepEpisodesSynthesized = sleepEpisodesSynthesized
        self.dailyEvaluationsUpdated = dailyEvaluationsUpdated
        self.activityIntervalsUpdated = activityIntervalsUpdated
    }
}

// MARK: - v0.8 Workout Tracking Models (v9_workout_sessions)

/// Supported workout activity types for live Gen 3 `0x22` Exercise HR tracking (`v9_workout_sessions`).
public enum WorkoutActivityType: String, CaseIterable, Codable, Sendable, Identifiable {
    case running
    case walking
    case cycling
    case hiit
    case yoga
    case hiking
    case rowing
    case other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .running: return "Running"
        case .walking: return "Walking"
        case .cycling: return "Cycling"
        case .hiit: return "HIIT"
        case .yoga: return "Yoga"
        case .hiking: return "Hiking"
        case .rowing: return "Rowing"
        case .other: return "Other"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .running: return "figure.run"
        case .walking: return "figure.walk"
        case .cycling: return "figure.outdoor.cycle"
        case .hiit: return "flame.fill"
        case .yoga: return "figure.mind.and.body"
        case .hiking: return "figure.hiking"
        case .rowing: return "figure.rower"
        case .other: return "figure.mixed.cardio"
        }
    }

    /// Fallback metabolic equivalent (MET) used for calorie estimation when HR samples are sparse.
    public var fallbackMet: Double {
        switch self {
        case .running: return 8.0
        case .walking: return 3.5
        case .cycling: return 7.0
        case .hiit: return 8.5
        case .yoga: return 2.8
        case .hiking: return 6.0
        case .rowing: return 7.0
        case .other: return 4.5
        }
    }
}

/// Lifecycle state of a persisted workout session, enabling crash-safe recovery on app relaunch.
public enum WorkoutSessionStatus: String, Codable, Sendable, Equatable {
    case active
    case paused
    case completed
}

/// Persisted pause window within a workout session for deterministic active/paused duration math.
public struct WorkoutPauseInterval: Codable, Sendable, Equatable {
    public let pausedAtMs: Int64
    public let resumedAtMs: Int64?

    public init(pausedAtMs: Int64, resumedAtMs: Int64? = nil) {
        self.pausedAtMs = pausedAtMs
        self.resumedAtMs = resumedAtMs
    }
}

/// Accumulated seconds spent in Heart Rate Zones 1 through 5 during a workout session.
public struct HRZoneBreakdown: Codable, Sendable, Equatable {
    public let zone1Seconds: Int
    public let zone2Seconds: Int
    public let zone3Seconds: Int
    public let zone4Seconds: Int
    public let zone5Seconds: Int

    public static let zero = HRZoneBreakdown()

    public init(
        zone1Seconds: Int = 0,
        zone2Seconds: Int = 0,
        zone3Seconds: Int = 0,
        zone4Seconds: Int = 0,
        zone5Seconds: Int = 0
    ) {
        self.zone1Seconds = max(0, zone1Seconds)
        self.zone2Seconds = max(0, zone2Seconds)
        self.zone3Seconds = max(0, zone3Seconds)
        self.zone4Seconds = max(0, zone4Seconds)
        self.zone5Seconds = max(0, zone5Seconds)
    }

    public var totalSeconds: Int {
        zone1Seconds + zone2Seconds + zone3Seconds + zone4Seconds + zone5Seconds
    }

    public func seconds(forZone zone: Int) -> Int {
        switch zone {
        case 1: return zone1Seconds
        case 2: return zone2Seconds
        case 3: return zone3Seconds
        case 4: return zone4Seconds
        case 5: return zone5Seconds
        default: return 0
        }
    }

    public func fraction(forZone zone: Int) -> Double {
        let total = totalSeconds
        guard total > 0 else { return 0.0 }
        return Double(seconds(forZone: zone)) / Double(total)
    }

    /// Returns the HR zone (`1...5`) with the largest accumulated duration, or `nil` when empty.
    public var dominantZone: Int? {
        guard totalSeconds > 0 else { return nil }
        let pairs = [(1, zone1Seconds), (2, zone2Seconds), (3, zone3Seconds), (4, zone4Seconds), (5, zone5Seconds)]
        return pairs.max { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            return lhs.0 < rhs.0
        }?.0
    }
}

/// Individual live heart rate sample captured during an active workout (`workout_hr_samples`).
public struct WorkoutHRSampleRecord: Codable, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "workout_hr_samples"

    public var id: String { "\(sessionId)_\(timestampMs)" }
    public let sessionId: String
    public let timestampMs: Int64
    public let heartRateBpm: Double
    public let ibiMs: Int?
    public let signalQuality: Double
    public let hrZone: Int

    public init(
        sessionId: String,
        timestampMs: Int64,
        heartRateBpm: Double,
        ibiMs: Int? = nil,
        signalQuality: Double = 1.0,
        hrZone: Int = 1
    ) {
        self.sessionId = sessionId
        self.timestampMs = timestampMs
        self.heartRateBpm = heartRateBpm
        self.ibiMs = ibiMs
        self.signalQuality = signalQuality
        self.hrZone = hrZone
    }
}

/// Persisted workout session summary stored in `workout_sessions` (`v9_workout_sessions`).
public struct WorkoutSessionRecord: Codable, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "workout_sessions"

    public var id: String { sessionId }
    public let sessionId: String
    public let activityType: WorkoutActivityType
    public let status: WorkoutSessionStatus
    public let startTime: Int64
    public let endTime: Int64?
    public let activeDurationSeconds: Int
    public let pausedDurationSeconds: Int
    public let pauseIntervals: [WorkoutPauseInterval]
    public let maxHrUsed: Int
    public let averageHeartRate: Double
    public let maxHeartRate: Int
    public let minHeartRate: Int
    public let sampleCount: Int
    public let zoneBreakdown: HRZoneBreakdown
    public let estimatedCalories: Double
    /// Telemetry origin tag (`"live_0x22"` or `"mock_0x22"`).
    public let source: String
    public let notes: String?
    public let lastCheckpointedAt: Int64

    public init(
        sessionId: String,
        activityType: WorkoutActivityType,
        status: WorkoutSessionStatus,
        startTime: Int64,
        endTime: Int64? = nil,
        activeDurationSeconds: Int = 0,
        pausedDurationSeconds: Int = 0,
        pauseIntervals: [WorkoutPauseInterval] = [],
        maxHrUsed: Int = 190,
        averageHeartRate: Double = 0.0,
        maxHeartRate: Int = 0,
        minHeartRate: Int = 0,
        sampleCount: Int = 0,
        zoneBreakdown: HRZoneBreakdown = .zero,
        estimatedCalories: Double = 0.0,
        source: String = "live_0x22",
        notes: String? = nil,
        lastCheckpointedAt: Int64? = nil
    ) {
        self.sessionId = sessionId
        self.activityType = activityType
        self.status = status
        self.startTime = startTime
        self.endTime = endTime
        self.activeDurationSeconds = max(0, activeDurationSeconds)
        self.pausedDurationSeconds = max(0, pausedDurationSeconds)
        self.pauseIntervals = pauseIntervals
        self.maxHrUsed = maxHrUsed
        self.averageHeartRate = averageHeartRate
        self.maxHeartRate = maxHeartRate
        self.minHeartRate = minHeartRate
        self.sampleCount = max(0, sampleCount)
        self.zoneBreakdown = zoneBreakdown
        self.estimatedCalories = max(0.0, estimatedCalories)
        self.source = source
        self.notes = notes
        self.lastCheckpointedAt = lastCheckpointedAt ?? endTime ?? startTime
    }
}

/// Lossless JSON export bundle combining a `WorkoutSessionRecord` with its full chronological HR sample series.
public struct WorkoutExportBundle: Codable, Sendable, Equatable {
    public let session: WorkoutSessionRecord
    public let samples: [WorkoutHRSampleRecord]

    public init(session: WorkoutSessionRecord, samples: [WorkoutHRSampleRecord]) {
        self.session = session
        self.samples = samples
    }
}
