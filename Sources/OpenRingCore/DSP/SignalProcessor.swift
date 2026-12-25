import Foundation
import Accelerate

/// Qualitative activity intensity zone derived from Metabolic Equivalent of Task (MET) (`v0.7` / DEC-022).
public enum ActivityIntensityZone: String, Codable, Sendable, Equatable {
    case inactive
    case low
    case medium
    case high
}

/// Five-zone workout heart rate intensity classification (% of Max HR, `v0.8`).
public enum HeartRateZone: Int, CaseIterable, Codable, Sendable, Equatable {
    case zone1 = 1
    case zone2 = 2
    case zone3 = 3
    case zone4 = 4
    case zone5 = 5

    public var displayName: String {
        switch self {
        case .zone1: return "Warm-Up"
        case .zone2: return "Fat Burn"
        case .zone3: return "Aerobic"
        case .zone4: return "Threshold"
        case .zone5: return "Peak"
        }
    }

    public var shortLabel: String {
        "Z\(rawValue)"
    }

    public var percentRangeLabel: String {
        switch self {
        case .zone1: return "50–59%"
        case .zone2: return "60–69%"
        case .zone3: return "70–79%"
        case .zone4: return "80–89%"
        case .zone5: return "90–100%"
        }
    }

    public func bpmRange(maxHeartRate: Int) -> ClosedRange<Int> {
        let m = max(100, maxHeartRate)
        let z1Lo = Int(floor(Double(m) * 0.50))
        let z2Lo = Int(ceil(Double(m) * 0.60))
        let z3Lo = Int(ceil(Double(m) * 0.70))
        let z4Lo = Int(ceil(Double(m) * 0.80))
        let z5Lo = Int(ceil(Double(m) * 0.90))
        switch self {
        case .zone1: return z1Lo...max(z1Lo, z2Lo - 1)
        case .zone2: return z2Lo...max(z2Lo, z3Lo - 1)
        case .zone3: return z3Lo...max(z3Lo, z4Lo - 1)
        case .zone4: return z4Lo...max(z4Lo, z5Lo - 1)
        case .zone5: return z5Lo...m
        }
    }
}

/// Accumulated duration spent in each of the 5 heart rate zones (`v0.8`).
public struct HRZoneDistribution: Sendable, Codable, Equatable {
    public let zone1Seconds: Int
    public let zone2Seconds: Int
    public let zone3Seconds: Int
    public let zone4Seconds: Int
    public let zone5Seconds: Int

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

    public func seconds(for zone: HeartRateZone) -> Int {
        switch zone {
        case .zone1: return zone1Seconds
        case .zone2: return zone2Seconds
        case .zone3: return zone3Seconds
        case .zone4: return zone4Seconds
        case .zone5: return zone5Seconds
        }
    }

    public func fraction(for zone: HeartRateZone) -> Double {
        let total = totalSeconds
        guard total > 0 else { return 0.0 }
        return Double(seconds(for: zone)) / Double(total)
    }
}

/// Non-diagnostic overnight breathing regularity tier derived from nocturnal SpO2 stability (`v0.9`, `DEC-005`).
public enum BreathingRegularityTier: String, CaseIterable, Codable, Sendable, Equatable {
    case optimal
    case good
    case fair
    case variationsNoted

    public var displayName: String {
        switch self {
        case .optimal: return "Optimal"
        case .good: return "Good"
        case .fair: return "Fair"
        case .variationsNoted: return "Variations Noted"
        }
    }
}

/// Overnight blood oxygen saturation (SpO2) wellness summary (`v0.9`, `DEC-005` non-diagnostic).
public struct OvernightSpO2Summary: Sendable, Codable, Equatable {
    public let averageSpO2: Double
    public let lowestSpO2: Double
    public let highestSpO2: Double
    public let sampleCount: Int
    public let transientDipRatePerHour: Double
    public let regularityTier: BreathingRegularityTier

    public init(
        averageSpO2: Double,
        lowestSpO2: Double,
        highestSpO2: Double,
        sampleCount: Int,
        transientDipRatePerHour: Double,
        regularityTier: BreathingRegularityTier
    ) {
        self.averageSpO2 = averageSpO2
        self.lowestSpO2 = lowestSpO2
        self.highestSpO2 = highestSpO2
        self.sampleCount = sampleCount
        self.transientDipRatePerHour = transientDipRatePerHour
        self.regularityTier = regularityTier
    }
}

/// Non-diagnostic daytime autonomic arousal/recovery state (`v0.9`, `DEC-005`).
public enum DaytimeStressState: String, CaseIterable, Codable, Sendable, Equatable {
    case restored
    case relaxed
    case engaged
    case stressed

    public var displayName: String {
        switch self {
        case .restored: return "Restored"
        case .relaxed: return "Relaxed"
        case .engaged: return "Engaged"
        case .stressed: return "Stressed"
        }
    }

    public var levelValue: Int {
        switch self {
        case .restored: return 1
        case .relaxed: return 2
        case .engaged: return 3
        case .stressed: return 4
        }
    }
}

/// Single 15-minute stillness-gated daytime autonomic stress bucket (`v0.9`).
public struct DaytimeStressBucket: Sendable, Codable, Equatable, Identifiable {
    public var id: Int64 { bucketStartMs }
    public let bucketStartMs: Int64
    public let state: DaytimeStressState
    public let stressIndex: Double
    public let averageHeartRate: Double
    public let averageRmssd: Double
    public let temperatureDeltaC: Double?
    public let sampleCount: Int

    public init(
        bucketStartMs: Int64,
        state: DaytimeStressState,
        stressIndex: Double,
        averageHeartRate: Double,
        averageRmssd: Double,
        temperatureDeltaC: Double?,
        sampleCount: Int
    ) {
        self.bucketStartMs = bucketStartMs
        self.state = state
        self.stressIndex = min(100.0, max(0.0, stressIndex))
        self.averageHeartRate = averageHeartRate
        self.averageRmssd = averageRmssd
        self.temperatureDeltaC = temperatureDeltaC
        self.sampleCount = sampleCount
    }
}

/// Daily aggregated stillness-gated daytime autonomic stress summary (`v0.9`, `DEC-005` non-diagnostic).
public struct DaytimeStressSummary: Sendable, Codable, Equatable {
    public let dateString: String
    public let restoredMinutes: Int
    public let relaxedMinutes: Int
    public let engagedMinutes: Int
    public let stressedMinutes: Int
    public let dominantState: DaytimeStressState?
    public let latestState: DaytimeStressState?
    public let averageStressIndex: Double?
    public let validBucketCount: Int
    public let buckets: [DaytimeStressBucket]

    public var totalTrackedMinutes: Int {
        restoredMinutes + relaxedMinutes + engagedMinutes + stressedMinutes
    }

    public init(
        dateString: String,
        restoredMinutes: Int = 0,
        relaxedMinutes: Int = 0,
        engagedMinutes: Int = 0,
        stressedMinutes: Int = 0,
        dominantState: DaytimeStressState? = nil,
        latestState: DaytimeStressState? = nil,
        averageStressIndex: Double? = nil,
        validBucketCount: Int = 0,
        buckets: [DaytimeStressBucket] = []
    ) {
        self.dateString = dateString
        self.restoredMinutes = max(0, restoredMinutes)
        self.relaxedMinutes = max(0, relaxedMinutes)
        self.engagedMinutes = max(0, engagedMinutes)
        self.stressedMinutes = max(0, stressedMinutes)
        self.dominantState = dominantState
        self.latestState = latestState
        self.averageStressIndex = averageStressIndex
        self.validBucketCount = max(0, validBucketCount)
        self.buckets = buckets
    }
}

/// Motion-compensated spectral tracker for Gen 3 `0x73` (`ehr_trace_event`) PPG & ACM FFT peaks (`v0.8`).
public struct EhrSpectralTracker: Sendable {
    private struct AcmPeakEntry: Sendable {
        let timestampSeconds: Double
        let bpm: Double
        let amplitude: UInt8
    }

    public private(set) var lastTrackedBpm: Double? = nil
    public private(set) var lastTrackedTimestampSeconds: Double? = nil
    private var recentAcmPeaks: [AcmPeakEntry] = []

    public init() {}

    public mutating func reset() {
        lastTrackedBpm = nil
        lastTrackedTimestampSeconds = nil
        recentAcmPeaks.removeAll()
    }

    /// Ingests a decoded `0x73` (`EhrTraceEvent`) packet at `timestampSeconds`.
    /// - `.accelerometer`: caches dominant cadence peaks (`±12s`) for motion-artifact cancellation and returns `nil`.
    /// - `.ppg`: scores physiological `40...210 bpm` peaks with ACM cadence penalty (`×0.25`) and continuity weighting,
    ///   returning `(bpm, confidence)` when a valid peak is found.
    public mutating func ingest(_ event: EhrTraceEvent, timestampSeconds: Double) -> (bpm: Int, confidence: Double)? {
        // Prune stale ACM entries outside ±12s
        recentAcmPeaks.removeAll { abs($0.timestampSeconds - timestampSeconds) > 12.0 }

        switch event.channel {
        case .accelerometer:
            let nonZero = event.peaks.filter { $0.amplitude > 0 }
            guard let maxAmp = nonZero.map(\.amplitude).max() else { return nil }
            let threshold = max(UInt8(20), maxAmp / 2)
            let dominant = nonZero
                .filter { $0.amplitude >= threshold }
                .sorted { $0.amplitude > $1.amplitude }
                .prefix(2)
            for peak in dominant {
                recentAcmPeaks.append(AcmPeakEntry(
                    timestampSeconds: timestampSeconds,
                    bpm: peak.midpointBpm,
                    amplitude: peak.amplitude
                ))
            }
            return nil

        case .ppg:
            let activeAcm = recentAcmPeaks.filter { abs($0.timestampSeconds - timestampSeconds) <= 12.0 }
            // Ignore weak noise peaks (< 3 spectral power) and non-physiological BPMs
            let candidates = event.peaks.filter { peak in
                peak.amplitude >= 3 && (40.0...210.0).contains(peak.midpointBpm)
            }
            guard !candidates.isEmpty else { return nil }

            let hasFreshPrev: Bool
            let dtFromPrev: Double
            if let prevTs = lastTrackedTimestampSeconds, lastTrackedBpm != nil {
                dtFromPrev = max(1.0, timestampSeconds - prevTs)
                hasFreshPrev = dtFromPrev <= 60.0
            } else {
                dtFromPrev = 0.0
                hasFreshPrev = false
            }

            let hasPlausibleColdStart = candidates.contains { (45.0...155.0).contains($0.midpointBpm) }

            var scored: [(peak: EhrSpectralPeak, score: Double)] = []
            scored.reserveCapacity(candidates.count)

            for peak in candidates {
                let bpm = peak.midpointBpm
                var score = Double(peak.amplitude)

                // Penalize peaks coinciding with accelerometer cadence fundamental, 2x harmonic, or 0.5x sub-harmonic
                let matchesMotion = activeAcm.contains { acm in
                    abs(bpm - acm.bpm) <= 6.0
                        || abs(bpm - (2.0 * acm.bpm)) <= 8.0
                        || abs(bpm - (0.5 * acm.bpm)) <= 5.0
                }
                if matchesMotion {
                    score *= 0.25
                }

                // Continuity weighting toward lastTrackedBpm & strict rejection of 2x/3x harmonic spikes
                if hasFreshPrev, let prev = lastTrackedBpm {
                    let delta = abs(bpm - prev)
                    let maxPlausibleDelta = min(45.0, max(22.0, dtFromPrev * 3.0))
                    let isHarmonicJump = abs(bpm - (2.0 * prev)) <= 14.0
                        || abs(bpm - (3.0 * prev)) <= 16.0
                        || (bpm >= 165.0 && prev < 120.0)
                    if delta <= 15.0 {
                        score *= 1.50
                    } else if isHarmonicJump {
                        score *= 0.10
                    } else if delta <= maxPlausibleDelta {
                        score *= 0.85
                    } else if delta <= 40.0 {
                        score *= 0.30
                    } else {
                        score *= 0.12
                    }
                } else if hasPlausibleColdStart {
                    // Cold-start physiological prior: workouts rarely begin at >165 bpm in the first 6s window
                    if bpm > 180.0 {
                        score *= 0.08
                    } else if bpm > 160.0 {
                        score *= 0.18
                    }
                }

                scored.append((peak, score))
            }

            scored.sort { $0.score > $1.score }
            guard let best = scored.first else { return nil }

            // Hard physiological spike suppressor: reject sudden >40 bpm jumps on weak/moderate single-window peaks
            if hasFreshPrev, let prev = lastTrackedBpm {
                let jump = abs(best.peak.midpointBpm - prev)
                let maxInstantJump = min(50.0, max(28.0, dtFromPrev * 3.5))
                if jump > maxInstantJump && best.peak.amplitude < 14 {
                    return nil
                }
            }

            let secondScore = scored.count > 1 ? scored[1].score : 0.0
            let separation = best.score / max(1.0, best.score + secondScore)
            let ampFactor = min(1.0, Double(best.peak.amplitude) / 8.0)
            let confidence = round(min(1.0, max(0.15, separation * ampFactor)) * 100.0) / 100.0

            lastTrackedBpm = best.peak.midpointBpm
            lastTrackedTimestampSeconds = timestampSeconds
            return (bpm: Int(round(best.peak.midpointBpm)), confidence: confidence)
        }
    }
}

/// Qualitative score tier shared across Sleep and Readiness (v0.3.2 / DEC-024).
public enum ScoreTier: String, Sendable, Codable, Equatable {
    case optimal
    case good
    case fair
    case payAttention

    public init(score: Int) {
        switch score {
        case 85...: self = .optimal
        case 70...84: self = .good
        case 60...69: self = .fair
        default: self = .payAttention
        }
    }

    public var label: String {
        switch self {
        case .optimal: return "Optimal"
        case .good: return "Good"
        case .fair: return "Fair"
        case .payAttention: return "Pay Attention"
        }
    }
}

/// Seven independently scored (0...100) Sleep Score v2 contributors (v0.3.2 / DEC-024).
public struct SleepContributors: Sendable, Codable, Equatable {
    public let totalSleep: Int
    public let efficiency: Int
    public let deepSleep: Int
    public let remSleep: Int
    public let latency: Int
    public let timing: Int
    public let restfulness: Int

    public init(
        totalSleep: Int,
        efficiency: Int,
        deepSleep: Int,
        remSleep: Int,
        latency: Int,
        timing: Int,
        restfulness: Int
    ) {
        self.totalSleep = min(100, max(0, totalSleep))
        self.efficiency = min(100, max(0, efficiency))
        self.deepSleep = min(100, max(0, deepSleep))
        self.remSleep = min(100, max(0, remSleep))
        self.latency = min(100, max(0, latency))
        self.timing = min(100, max(0, timing))
        self.restfulness = min(100, max(0, restfulness))
    }

    /// Weighted composite Sleep Score calibrated to Gen 3 firmware weights (DEC-030):
    /// Total (35%) + Deep (10%) + REM (10%) + Efficiency (10%) + Latency (10%) + Restfulness (15%) + Timing (10%).
    public var compositeScore: Int {
        let weighted = (0.35 * Double(totalSleep)) +
                       (0.10 * Double(deepSleep)) +
                       (0.10 * Double(remSleep)) +
                       (0.10 * Double(efficiency)) +
                       (0.10 * Double(latency)) +
                       (0.15 * Double(restfulness)) +
                       (0.10 * Double(timing))
        return min(100, max(0, Int(round(weighted))))
    }

    public var tier: ScoreTier {
        ScoreTier(score: compositeScore)
    }
}

/// Three-pillar Readiness Score v2 contributors (v0.3.2 / DEC-024).
public struct ReadinessContributors: Sendable, Codable, Equatable {
    public let rhrScore: Int
    public let hrvBalanceScore: Int
    public let recoveryIndexScore: Int
    public let recoveryIndexHours: Double?
    public let previousNightSleepScore: Int
    public let sleepBalanceScore: Int
    public let temperatureScore: Int
    public let respiratoryRateScore: Int?

    public init(
        rhrScore: Int,
        hrvBalanceScore: Int,
        recoveryIndexScore: Int,
        recoveryIndexHours: Double?,
        previousNightSleepScore: Int,
        sleepBalanceScore: Int,
        temperatureScore: Int,
        respiratoryRateScore: Int? = nil
    ) {
        self.rhrScore = min(100, max(0, rhrScore))
        self.hrvBalanceScore = min(100, max(0, hrvBalanceScore))
        self.recoveryIndexScore = min(100, max(0, recoveryIndexScore))
        self.recoveryIndexHours = recoveryIndexHours
        self.previousNightSleepScore = min(100, max(0, previousNightSleepScore))
        self.sleepBalanceScore = min(100, max(0, sleepBalanceScore))
        self.temperatureScore = min(100, max(0, temperatureScore))
        self.respiratoryRateScore = respiratoryRateScore.map { min(100, max(0, $0)) }
    }

    /// Three-pillar composite Readiness Score v2 (0...100):
    /// Recovery (45%) + Sleep (35%) + Body Balance (20%).
    public var compositeScore: Int {
        let recoveryPillar = (0.40 * Double(hrvBalanceScore)) +
                             (0.35 * Double(rhrScore)) +
                             (0.25 * Double(recoveryIndexScore))
        let sleepPillar = (0.65 * Double(previousNightSleepScore)) +
                          (0.35 * Double(sleepBalanceScore))
        let bodyBalancePillar: Double
        if let resp = respiratoryRateScore {
            bodyBalancePillar = (0.65 * Double(temperatureScore)) + (0.35 * Double(resp))
        } else {
            bodyBalancePillar = Double(temperatureScore)
        }
        let composite = (0.45 * recoveryPillar) +
                        (0.35 * sleepPillar) +
                        (0.20 * bodyBalancePillar)
        return min(100, max(0, Int(round(composite))))
    }

    public var tier: ScoreTier {
        ScoreTier(score: compositeScore)
    }
}

/// Deterministic Digital Signal Processing (DSP) and physiological scoring algorithms.
public enum SignalProcessor {
    
    // MARK: - HRV (rMSSD) Calculation
    
    /// Computes Root Mean Square of Successive Differences (rMSSD) in milliseconds from an IBI series.
    /// Applies physiological artifact filtering: rejecting beats < 350ms or > 1800ms, and inter-beat jumps > 300ms.
    /// Successive differences are computed strictly across originally adjacent valid beats so dropped outliers
    /// never create artificial beat-to-beat differences.
    public static func computeRmssd(ibiSeries: [Double]) -> Double? {
        guard ibiSeries.count >= 2 else { return nil }

        let validRange: ClosedRange<Double> = 350.0...1800.0

        // Step 1: Compute successive differences strictly across originally adjacent valid beats
        var diffSquared: [Double] = []
        diffSquared.reserveCapacity(ibiSeries.count - 1)
        for i in 0..<(ibiSeries.count - 1) {
            let current = ibiSeries[i]
            let next = ibiSeries[i + 1]
            guard validRange.contains(current), validRange.contains(next) else {
                continue
            }
            let diff = next - current
            if abs(diff) <= 300.0 {
                diffSquared.append(diff * diff)
            }
        }

        guard !diffSquared.isEmpty else { return nil }

        // Step 2: Mean of squared differences via Accelerate vDSP
        var meanSquare: Double = 0.0
        vDSP_meanvD(diffSquared, 1, &meanSquare, vDSP_Length(diffSquared.count))

        return sqrt(meanSquare)
    }
    
    // MARK: - Exponential Moving Average (14-Day Baseline)
    
    /// Computes or updates an Exponential Moving Average (EMA) baseline over an N-day window.
    /// alpha = 2.0 / (windowDays + 1.0)
    public static func updateExponentialMovingAverage(currentBaseline: Double?, newDailyValue: Double, windowDays: Double = 14.0) -> Double {
        guard let baseline = currentBaseline else {
            return newDailyValue
        }
        let alpha = 2.0 / (windowDays + 1.0)
        return (newDailyValue * alpha) + (baseline * (1.0 - alpha))
    }
    
    // MARK: - Readiness Score Formula
    
    /// Computes the daily Readiness Index (0 - 100) using the multi-factor penalty model against 14-day rolling baselines:
    /// S_readiness = 100 - (0.35 * Delta_RHR + 0.35 * Delta_HRV + 0.15 * Delta_Temp + 0.15 * (100 - Sleep_Efficiency))
    public static func computeReadinessScore(
        nightlyRhr: Double,
        baselineRhr: Double,
        nightlyHrv: Double,
        baselineHrv: Double,
        temperatureDeviationCelsius: Double,
        sleepEfficiencyPercent: Double
    ) -> Int {
        // Delta RHR penalty: percentage elevation above baseline
        let deltaRhr = max(0.0, ((nightlyRhr - baselineRhr) / max(1.0, baselineRhr)) * 100.0)
        
        // Delta HRV penalty: percentage suppression below baseline
        let deltaHrv = max(0.0, ((baselineHrv - nightlyHrv) / max(1.0, baselineHrv)) * 100.0)
        
        // Temperature penalty: starts when deviation exceeds +0.50 C, scaling by 10 points per 0.10 C
        let deltaTemp = max(0.0, ((temperatureDeviationCelsius - 0.50) / 0.10) * 10.0)
        
        // Sleep efficiency deficit penalty
        let clampedEfficiency = min(100.0, max(0.0, sleepEfficiencyPercent))
        let sleepDeficit = 100.0 - clampedEfficiency
        
        let totalPenalty = (0.35 * deltaRhr) +
                           (0.35 * deltaHrv) +
                           (0.15 * deltaTemp) +
                           (0.15 * sleepDeficit)
        
        let rawScore = 100.0 - totalPenalty
        let clampedScore = min(100.0, max(0.0, rawScore))
        return Int(round(clampedScore))
    }
    
    // MARK: - Sleep Score Formula
    
    /// Computes the nightly Sleep Score (0 - 100) using polysomnography and sleep hygiene standards (DEC-016):
    /// S_sleep = P_duration (35 pts) + P_efficiency (30 pts) + P_deep (20 pts) + P_rem (15 pts)
    public static func computeSleepScore(
        durationSeconds: Int,
        efficiencyRatio: Double,
        deepSleepSeconds: Int,
        remSleepSeconds: Int
    ) -> Int {
        // 1. Duration Points (0 - 35): Target 7 - 9 hours (25,200 - 32,400 seconds)
        let durationHours = Double(durationSeconds) / 3600.0
        let pDuration = min(35.0, max(0.0, (durationHours / 7.0) * 35.0))
        
        // 2. Efficiency Points (0 - 30): Target >= 85% (0.85)
        let clampedEfficiency = min(1.0, max(0.0, efficiencyRatio))
        let pEfficiency: Double
        if clampedEfficiency >= 0.85 {
            pEfficiency = 30.0
        } else {
            pEfficiency = (clampedEfficiency / 0.85) * 30.0
        }
        
        // 3. Deep Sleep Points (0 - 20): Target >= 90 minutes (5,400 seconds)
        let deepMinutes = Double(deepSleepSeconds) / 60.0
        let pDeep = min(20.0, max(0.0, (deepMinutes / 90.0) * 20.0))
        
        // 4. REM Sleep Points (0 - 15): Target >= 90 minutes (5,400 seconds)
        let remMinutes = Double(remSleepSeconds) / 60.0
        let pRem = min(15.0, max(0.0, (remMinutes / 90.0) * 15.0))
        
        let total = pDuration + pEfficiency + pDeep + pRem
        return Int(round(min(100.0, max(0.0, total))))
    }

    // MARK: - v0.3.2 / DEC-024 Scoring & Dual-Window Baseline Helpers

    /// Updates a slow 60-day Exponential Moving Average baseline (`alpha = 2 / 61`).
    public static func updateEMA60d(current: Double, previous: Double?) -> Double {
        guard let previous else { return current }
        let alpha = 2.0 / 61.0
        return (current * alpha) + (previous * (1.0 - alpha))
    }

    /// Computes sleep onset latency in minutes from bedtime start to the first asleep stage (`.deep`, `.light`, `.rem`).
    /// Returns `nil` if `stages` is empty, `epochSeconds <= 0`, or no asleep epoch is present.
    public static func computeSleepLatencyMinutes(
        stages: [SleepStage],
        epochSeconds: Double = 300.0
    ) -> Double? {
        guard !stages.isEmpty, epochSeconds > 0 else { return nil }
        guard let firstAsleepIndex = stages.firstIndex(where: { $0 == .deep || $0 == .light || $0 == .rem }) else {
            return nil
        }
        return (Double(firstAsleepIndex) * epochSeconds) / 60.0
    }

    /// Computes nocturnal asleep -> awake transition rate per hour of total sleep.
    public static func computeWakeTransitionsPerHour(
        stages: [SleepStage],
        totalSleepSeconds: Double
    ) -> Double {
        guard stages.count >= 2, totalSleepSeconds > 0 else { return 0.0 }
        var transitions = 0
        for i in 0..<(stages.count - 1) {
            let prev = stages[i]
            let next = stages[i + 1]
            let prevAsleep = (prev == .deep || prev == .light || prev == .rem)
            if prevAsleep && next == .awake {
                transitions += 1
            }
        }
        let sleepHours = totalSleepSeconds / 3600.0
        return Double(transitions) / sleepHours
    }

    /// Computes the local clock midpoint hour in `[0.0, 24.0)` for a sleep window `[startMs, endMs]`.
    public static func computeLocalMidpointHours(
        startMs: Int64,
        endMs: Int64,
        timeZone: TimeZone = .current
    ) -> Double {
        let midMs = startMs + (endMs - startMs) / 2
        let midDate = Date(timeIntervalSince1970: Double(midMs) / 1000.0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.hour, .minute, .second], from: midDate)
        let hour = Double(comps.hour ?? 0)
        let minute = Double(comps.minute ?? 0)
        let second = Double(comps.second ?? 0)
        return hour + (minute / 60.0) + (second / 3600.0)
    }

    /// Computes Recovery Index hours remaining after the lowest smoothed nocturnal heart rate inside `[sleepStartMs, sleepEndMs]`.
    public static func computeRecoveryIndexHours(
        nocturnalHeartRates: [(timestampMs: Int64, bpm: Double)],
        sleepStartMs: Int64,
        sleepEndMs: Int64
    ) -> Double? {
        guard sleepEndMs > sleepStartMs else { return nil }
        let inWindow = nocturnalHeartRates
            .filter { $0.timestampMs >= sleepStartMs && $0.timestampMs <= sleepEndMs && $0.bpm > 0 }
            .sorted { $0.timestampMs < $1.timestampMs }
        guard !inWindow.isEmpty else { return nil }

        var minSmoothed = Double.infinity
        var minTsMs = inWindow[0].timestampMs
        for i in 0..<inWindow.count {
            let lower = max(0, i - 1)
            let upper = min(inWindow.count - 1, i + 1)
            var sum = 0.0
            for j in lower...upper {
                sum += inWindow[j].bpm
            }
            let smoothed = sum / Double(upper - lower + 1)
            if smoothed < minSmoothed {
                minSmoothed = smoothed
                minTsMs = inWindow[i].timestampMs
            }
        }
        return max(0.0, Double(sleepEndMs - minTsMs) / 3_600_000.0)
    }

    /// Computes all 7 Sleep Score contributors (0...100 each) calibrated against Gen 3 firmware (DEC-030).
    public static func computeSleepContributors(
        totalSleepSeconds: Int,
        efficiencyRatio: Double,
        deepSleepSeconds: Int,
        remSleepSeconds: Int,
        latencyMinutes: Double? = nil,
        midpointLocalHours: Double? = nil,
        wakeTransitionsPerHour: Double = 0.0,
        highMotionBurstRatio: Double = 0.0
    ) -> SleepContributors {
        // 1. Total Sleep (w=0.35): <=110m -> 0; 110..<510m -> (m - 110) / 4; 510...600m -> 100; >600m taper down to 80 at >=720m
        let sleepMin = max(0.0, Double(totalSleepSeconds) / 60.0)
        let totalSleepScore: Double
        if sleepMin <= 110.0 {
            totalSleepScore = 0.0
        } else if sleepMin < 510.0 {
            totalSleepScore = (sleepMin - 110.0) / 4.0
        } else if sleepMin <= 600.0 {
            totalSleepScore = 100.0
        } else {
            totalSleepScore = max(80.0, 100.0 - 20.0 * ((sleepMin - 600.0) / 120.0))
        }

        // 2. Efficiency (w=0.10): 50% -> 0, 94%+ -> 100
        let efficiencyScore = 100.0 * min(1.0, max(0.0, (efficiencyRatio - 0.50) / 0.44))

        // 3. Deep Sleep (w=0.10): 80m+ -> 100
        let deepMin = max(0.0, Double(deepSleepSeconds) / 60.0)
        let deepScore = 100.0 * min(1.0, max(0.0, deepMin / 80.0))

        // 4. REM Sleep (w=0.10): 110m+ -> 100
        let remMin = max(0.0, Double(remSleepSeconds) / 60.0)
        let remScore = 100.0 * min(1.0, max(0.0, remMin / 110.0))

        // 5. Latency (w=0.10): U-curve — <10m: 20@0m->100@10m; 10...20m: 100; >20m: 100@20m->0@>=75m; 75 neutral if nil
        let latencyScore: Double
        if let rawLatency = latencyMinutes {
            let l = max(0.0, rawLatency)
            if l < 10.0 {
                latencyScore = 20.0 + 80.0 * (l / 10.0)
            } else if l <= 20.0 {
                latencyScore = 100.0
            } else {
                latencyScore = max(0.0, 100.0 * (1.0 - (l - 20.0) / 55.0))
            }
        } else {
            latencyScore = 75.0
        }

        // 6. Timing (w=0.10): 100 for local midpoint in [0.0, 2.25] (12:00 AM–2:15 AM), -22 pts/hr circular distance outside; 75 neutral if nil
        let timingScore: Double
        if let rawMidpoint = midpointLocalHours {
            var m = rawMidpoint.truncatingRemainder(dividingBy: 24.0)
            if m < 0 { m += 24.0 }
            if m <= 2.25 {
                timingScore = 100.0
            } else {
                let circularDistance = min(m - 2.25, 24.0 - m)
                timingScore = max(0.0, 100.0 - (22.0 * circularDistance))
            }
        } else {
            timingScore = 75.0
        }

        // 7. Restfulness (w=0.15): 100 - 7.5 * max(0, wakes/hr - 0.5) - 35 * max(0, motionBurstRatio - 0.05)
        let excessWakes = max(0.0, wakeTransitionsPerHour - 0.5)
        let excessMotion = max(0.0, highMotionBurstRatio - 0.05)
        let restfulnessScore = min(100.0, max(0.0, 100.0 - (7.5 * excessWakes) - (35.0 * excessMotion)))

        return SleepContributors(
            totalSleep: Int(round(totalSleepScore)),
            efficiency: Int(round(efficiencyScore)),
            deepSleep: Int(round(deepScore)),
            remSleep: Int(round(remScore)),
            latency: Int(round(latencyScore)),
            timing: Int(round(timingScore)),
            restfulness: Int(round(restfulnessScore))
        )
    }

    /// Computes three-pillar Readiness Score v2 contributors (0...100 each) per DEC-024.
    public static func computeReadinessContributors(
        nightlyRhr: Double,
        rhrBaseline: Double,
        nightlyHrv: Double,
        hrvBaseline14d: Double,
        hrvBaseline60d: Double,
        recoveryIndexHours: Double? = nil,
        previousNightSleepScore: Int,
        sleepDurationBaseline14dMinutes: Double,
        sleepDurationBaseline60dMinutes: Double,
        temperatureDeviationCelsius: Double,
        nightlyRespiratoryRate: Double? = nil,
        respiratoryRateBaseline: Double? = nil
    ) -> ReadinessContributors {
        // 1. RHR with ±2.5 bpm deadband & -10 bpm outlier guard
        let rhrDelta = nightlyRhr - rhrBaseline
        let rhrScore: Double
        if abs(rhrDelta) <= 2.5 {
            rhrScore = 100.0
        } else if rhrDelta > 2.5 {
            rhrScore = max(0.0, 100.0 - 12.0 * (rhrDelta - 2.5))
        } else if rhrDelta < -10.0 {
            rhrScore = max(0.0, 100.0 - 5.0 * (-10.0 - rhrDelta))
        } else {
            rhrScore = 100.0
        }

        // 2. HRV Balance: 60% acute (nightly vs 14d) + 40% trend (14d vs 60d)
        let acuteHrvScore: Double
        if nightlyHrv >= hrvBaseline14d {
            acuteHrvScore = 100.0
        } else {
            acuteHrvScore = max(0.0, 100.0 * (nightlyHrv / max(1.0, hrvBaseline14d)))
        }
        let trendHrvScore: Double
        if hrvBaseline14d >= hrvBaseline60d {
            trendHrvScore = 100.0
        } else {
            trendHrvScore = max(0.0, 100.0 * (hrvBaseline14d / max(1.0, hrvBaseline60d)))
        }
        let hrvBalanceScore = min(100.0, max(0.0, (0.60 * acuteHrvScore) + (0.40 * trendHrvScore)))

        // 3. Recovery Index (6-Hour Rule): >= 6.0h -> 100; linear decay 6.0h -> 40 at <= 0.5h; 85 neutral if nil
        let recoveryIndexScore: Double
        if let hours = recoveryIndexHours {
            if hours >= 6.0 {
                recoveryIndexScore = 100.0
            } else if hours <= 0.5 {
                recoveryIndexScore = 40.0
            } else {
                recoveryIndexScore = 40.0 + 60.0 * ((hours - 0.5) / 5.5)
            }
        } else {
            recoveryIndexScore = 85.0
        }

        // 4. Sleep Balance: 14d sleep duration vs max(60d, 420m)
        let sleepTargetMin = max(sleepDurationBaseline60dMinutes, 420.0)
        let sleepBalanceScore = min(100.0, max(0.0, 100.0 * (sleepDurationBaseline14dMinutes / sleepTargetMin)))

        // 5. Two-sided Temperature: |delta| <= 0.50 -> 100; -10 pts per 0.10 C beyond ±0.50 C
        let tempExcess = max(0.0, abs(temperatureDeviationCelsius) - 0.50)
        let tempScore = max(0.0, 100.0 - (tempExcess / 0.10) * 10.0)

        // 6. Optional Respiratory Rate: |delta| <= 1.0 brpm -> 100; -15 pts/brpm beyond ±1.0 brpm
        let respScore: Int?
        if let resp = nightlyRespiratoryRate, let base = respiratoryRateBaseline, resp > 0, base > 0 {
            let respExcess = max(0.0, abs(resp - base) - 1.0)
            respScore = Int(round(max(0.0, 100.0 - (15.0 * respExcess))))
        } else {
            respScore = nil
        }

        return ReadinessContributors(
            rhrScore: Int(round(rhrScore)),
            hrvBalanceScore: Int(round(hrvBalanceScore)),
            recoveryIndexScore: Int(round(recoveryIndexScore)),
            recoveryIndexHours: recoveryIndexHours,
            previousNightSleepScore: previousNightSleepScore,
            sleepBalanceScore: Int(round(sleepBalanceScore)),
            temperatureScore: Int(round(tempScore)),
            respiratoryRateScore: respScore
        )
    }
    
    // MARK: - Sleep Stage Heuristic Fallback
    
    /// Open heuristic fallback classifier for gaps in hardware hypnogram reports (DEC-011).
    public static func classifySleepStageHeuristic(
        heartRateBpm: Double,
        baselineRhr: Double,
        motionIntensity: Double
    ) -> SleepStage {
        if motionIntensity > 0.30 {
            return .awake
        } else if heartRateBpm <= baselineRhr * 0.95 && motionIntensity < 0.05 {
            return .deep
        } else if heartRateBpm > baselineRhr * 1.05 && motionIntensity < 0.15 {
            return .rem
        } else {
            return .light
        }
    }
    
    /// Reconstructs or estimates sleep stages from a sequence of biometric samples when hardware hypnograms are unavailable (DEC-011).
    public static func classifySleepStagesHeuristic(
        samples: [(heartRateBpm: Double, motionIntensity: Double)],
        baselineRhr: Double
    ) -> [SleepStage] {
        return samples.map { sample in
            classifySleepStageHeuristic(
                heartRateBpm: sample.heartRateBpm,
                baselineRhr: baselineRhr,
                motionIntensity: sample.motionIntensity
            )
        }
    }

    // MARK: - v0.6 Percentile + Ultradian Nocturnal Staging & Stillness Gating

    /// Input epoch for multi-signal nocturnal heuristic sleep staging (5-minute bin).
    public struct NocturnalStagingEpoch: Sendable, Equatable {
        public let heartRateBpm: Double
        public let rmssdMs: Double
        public let motionIntensity: Double

        public init(heartRateBpm: Double, rmssdMs: Double = 0.0, motionIntensity: Double) {
            self.heartRateBpm = heartRateBpm
            self.rmssdMs = rmssdMs
            self.motionIntensity = motionIntensity
        }
    }

    /// Computes linear-interpolated percentile `p` in `[0.0, 1.0]` on a non-empty sorted ascending array.
    private static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        if sorted.count == 1 { return sorted[0] }
        let clampedP = min(1.0, max(0.0, p))
        let index = clampedP * Double(sorted.count - 1)
        let lower = Int(floor(index))
        let upper = Int(ceil(index))
        if lower == upper { return sorted[lower] }
        let weight = index - Double(lower)
        return sorted[lower] * (1.0 - weight) + sorted[upper] * weight
    }

    /// Percentile-adaptive, ultradian-weighted, and temporally smoothed nocturnal sleep stage classifier (`v0.6`).
    ///
    /// Aligns morning Raw Sensors heuristic staging more closely with Oura Gen 3 `0x5A` hardware hypnograms
    /// (and `open_oura` / `ecore` nocturnal sleep architecture) by replacing fixed `±5%` HR bands with
    /// within-night HR percentiles, circadian Deep/REM timing bias, optional HRV confirmation, and
    /// 3-epoch interior smoothing while preserving genuine high-motion Awake bursts and sleep onset latency.
    public static func classifyNocturnalSleepStages(epochs: [NocturnalStagingEpoch]) -> [SleepStage] {
        let count = epochs.count
        guard count > 0 else { return [] }

        let calmHrs = epochs
            .filter { $0.motionIntensity <= 0.30 && $0.heartRateBpm > 0 }
            .map(\.heartRateBpm)
            .sorted()
        let fallbackHrs = epochs.map(\.heartRateBpm).filter { $0 > 0 }.sorted()
        let hrDistribution = !calmHrs.isEmpty ? calmHrs : fallbackHrs

        guard !hrDistribution.isEmpty else {
            return epochs.map { $0.motionIntensity > 0.30 ? .awake : .light }
        }

        let p18 = percentile(hrDistribution, p: 0.18)
        let p25 = percentile(hrDistribution, p: 0.25)
        let p28 = percentile(hrDistribution, p: 0.28)
        let p50 = percentile(hrDistribution, p: 0.50)
        let p70 = percentile(hrDistribution, p: 0.70)
        let p78 = percentile(hrDistribution, p: 0.78)
        let p92 = percentile(hrDistribution, p: 0.92)
        let hrSpread = max(0.0, p92 - p18)

        let calmHrvValues = epochs
            .filter { $0.motionIntensity <= 0.30 && $0.rmssdMs > 0 }
            .map(\.rmssdMs)
            .sorted()
        let medianHrv: Double? = calmHrvValues.isEmpty ? nil : percentile(calmHrvValues, p: 0.50)

        var rawStages: [SleepStage] = []
        rawStages.reserveCapacity(count)

        for i in 0..<count {
            let epoch = epochs[i]
            let progress = count > 1 ? Double(i) / Double(count - 1) : 0.5
            let hr = epoch.heartRateBpm > 0 ? epoch.heartRateBpm : p50

            // 1. High motion or sharp motion+HR spike -> Awake
            if epoch.motionIntensity > 0.30 || (epoch.motionIntensity > 0.18 && hr >= p92 + 4.0) {
                rawStages.append(.awake)
                continue
            }

            // 2. Deep sleep: calm stillness (< 0.08) + strictly below median HR (lower nocturnal quartile),
            //    weighted toward first 60% of night so central median band stays Light sleep.
            if epoch.motionIntensity < 0.08 && hrSpread >= 1.0 {
                let hrvSupportsDeep: Bool
                if let medHrv = medianHrv, epoch.rmssdMs > 0 {
                    hrvSupportsDeep = epoch.rmssdMs >= medHrv * 1.05
                } else {
                    hrvSupportsDeep = false
                }

                let quantileCeiling: Double
                if progress <= 0.58 {
                    quantileCeiling = hrvSupportsDeep ? p28 : p25
                } else {
                    quantileCeiling = p18
                }
                let deepCeiling = min(quantileCeiling, p50 - 0.5)

                if hr <= deepCeiling {
                    rawStages.append(.deep)
                    continue
                }
            }

            // 3. REM sleep: calm stillness (< 0.15) after initial ~60m onset (progress >= 0.14) + strictly above median HR
            if epoch.motionIntensity < 0.15 && progress >= 0.14 && hrSpread >= 1.0 {
                let quantileFloor = progress >= 0.45 ? p70 : p78
                let remFloor = max(quantileFloor, p50 + 0.5)
                let prevHr = i > 0 && epochs[i - 1].heartRateBpm > 0 ? epochs[i - 1].heartRateBpm : hr
                let localRise = hr - prevHr
                let hrvSupportsRem: Bool
                if let medHrv = medianHrv, epoch.rmssdMs > 0 {
                    hrvSupportsRem = epoch.rmssdMs <= medHrv * 1.05
                } else {
                    hrvSupportsRem = true
                }

                if hr >= remFloor || (progress >= 0.45 && localRise >= 2.5 && hr >= p50 + 0.5 && hrvSupportsRem) {
                    rawStages.append(.rem)
                    continue
                }
            }

            rawStages.append(.light)
        }

        // 4. Single-pass 3-epoch interior temporal smoothing (eliminates 1-epoch flip-flops while preserving
        //    leading onset latency and genuine high-motion Awake bursts)
        guard count >= 3 else { return rawStages }
        var smoothed = rawStages
        let firstAsleepIdx = rawStages.firstIndex(where: { $0 != .awake }) ?? 0

        for i in 1..<(count - 1) {
            if i < firstAsleepIdx { continue }
            if epochs[i].motionIntensity > 0.30 { continue }
            let prev = rawStages[i - 1]
            let curr = rawStages[i]
            let next = rawStages[i + 1]
            if prev == next && curr != prev && prev != .awake {
                smoothed[i] = prev
            }
        }

        return smoothed
    }

    /// Computes stillness-gated nocturnal HR (minimum & average) and mean rMSSD (`v0.6`),
    /// excluding high-motion awake spikes (`motionIntensity > 0.30`) whenever calm samples exist
    /// so morning Raw Sensors and afternoon Ring Burst windows yield tightly aligned vitals.
    public static func aggregateNocturnalVitals(
        samples: [(heartRateBpm: Double, rmssdMs: Double, motionIntensity: Double)]
    ) -> (lowestHr: Int?, averageHr: Double?, averageRmssd: Double?) {
        let calm = samples.filter { $0.motionIntensity <= 0.30 }
        let hrSource = calm.map(\.heartRateBpm).filter { $0 > 0 }
        let validHr = !hrSource.isEmpty ? hrSource : samples.map(\.heartRateBpm).filter { $0 > 0 }

        let rmssdSource = calm.map(\.rmssdMs).filter { $0 > 0 }
        let validRmssd = !rmssdSource.isEmpty ? rmssdSource : samples.map(\.rmssdMs).filter { $0 > 0 }

        let lowestHr = validHr.min().map { Int($0) }
        let avgHr = validHr.isEmpty ? nil : validHr.reduce(0.0, +) / Double(validHr.count)
        let avgRmssd = validRmssd.isEmpty ? nil : validRmssd.reduce(0.0, +) / Double(validRmssd.count)
        return (lowestHr, avgHr, avgRmssd)
    }

    // MARK: - v0.7 / DEC-022 Piecewise MET & Activity DSP

    /// Decodes a Gen 3 activity MET byte using the piecewise firmware encoding:
    /// - `0` -> `0.0` (non-wear / no sample)
    /// - `1..<128` -> `byte * 0.1` (`0.1...12.7 MET`)
    /// - `128...255` -> `12.8 + (byte - 128) * 0.2` (`12.8...38.2 MET`)
    public static func decodeMetByte(_ byte: UInt8) -> Double {
        if byte == 0 {
            return 0.0
        } else if byte < 128 {
            return round(Double(byte) * 0.1 * 10.0) / 10.0
        } else {
            return round((12.8 + Double(byte - 128) * 0.2) * 10.0) / 10.0
        }
    }

    /// Classifies a Metabolic Equivalent of Task (MET) value into a qualitative activity intensity zone.
    public static func classifyActivityZone(met: Double) -> ActivityIntensityZone {
        if met < 1.5 {
            return .inactive
        } else if met < 3.0 {
            return .low
        } else if met < 6.0 {
            return .medium
        } else {
            return .high
        }
    }

    /// Estimates step count for a duration window from MET intensity.
    /// Returns `0` below `1.5 MET` (sitting/rest) to prevent phantom desk steps.
    public static func estimateStepsFromMet(_ met: Double, durationSeconds: Int = 60) -> Int {
        guard durationSeconds > 0, met >= 1.5 else { return 0 }
        let stepsPerMinute: Double
        if met < 3.0 {
            stepsPerMinute = ((met - 1.5) / 1.5) * 90.0
        } else if met < 6.0 {
            stepsPerMinute = 90.0 + ((met - 3.0) / 3.0) * 45.0
        } else {
            stepsPerMinute = min(190.0, 135.0 + (met - 6.0) * 11.0)
        }
        return Int(round(stepsPerMinute * (Double(durationSeconds) / 60.0)))
    }

    /// Estimates walking/running distance in meters from step count and stride length (default `0.762 m` / 30 in).
    public static func estimateDistanceMeters(steps: Int, strideMeters: Double = 0.762) -> Double {
        max(0.0, Double(max(0, steps)) * strideMeters)
    }

    /// Estimates active energy expenditure (above 1.0 MET resting baseline) in kcal using the ACSM MET equation.
    public static func estimateActiveCalories(
        met: Double,
        durationSeconds: Int = 60,
        bodyWeightKg: Double = 70.0
    ) -> Double {
        guard durationSeconds > 0, met >= 1.5, bodyWeightKg > 0 else { return 0.0 }
        let kcal = (((met - 1.0) * 3.5 * bodyWeightKg) / 200.0) * (Double(durationSeconds) / 60.0)
        return round(kcal * 100.0) / 100.0
    }

    // MARK: - v0.8 Workout Heart Rate Zones & Expenditure DSP

    /// Estimates maximum heart rate from age using the Tanaka equation (`208 - 0.7 * age`, age clamped `13...100`).
    public static func defaultMaxHeartRate(ageYears: Int) -> Int {
        let clampedAge = min(100, max(13, ageYears))
        return Int(round(208.0 - 0.7 * Double(clampedAge)))
    }

    /// Classifies an instantaneous BPM reading into one of 5 heart rate zones (`<60%`, `60-69%`, `70-79%`, `80-89%`, `>=90%`).
    public static func classifyHeartRateZone(bpm: Int, maxHeartRate: Int) -> HeartRateZone {
        let safeMax = max(100, maxHeartRate)
        let pct = Double(max(0, bpm)) / Double(safeMax)
        if pct < 0.60 {
            return .zone1
        } else if pct < 0.70 {
            return .zone2
        } else if pct < 0.80 {
            return .zone3
        } else if pct < 0.90 {
            return .zone4
        } else {
            return .zone5
        }
    }

    /// Accumulates time spent in each heart rate zone from timestamped BPM samples,
    /// clamping inter-sample gaps at `maxGapSeconds` so BLE dropouts or pauses never inflate zones.
    public static func accumulateHRZones(
        samples: [(timestampMs: Int64, bpm: Int)],
        maxHeartRate: Int,
        maxGapSeconds: Double = 30.0
    ) -> HRZoneDistribution {
        let valid = samples.filter { $0.bpm > 0 }.sorted { $0.timestampMs < $1.timestampMs }
        guard valid.count >= 2 else { return HRZoneDistribution() }

        let cap = max(0.0, maxGapSeconds)
        var z1 = 0.0, z2 = 0.0, z3 = 0.0, z4 = 0.0, z5 = 0.0

        for i in 0..<(valid.count - 1) {
            let dtSec = Double(valid[i + 1].timestampMs - valid[i].timestampMs) / 1000.0
            guard dtSec > 0 else { continue }
            let credited = min(cap, dtSec)
            switch classifyHeartRateZone(bpm: valid[i].bpm, maxHeartRate: maxHeartRate) {
            case .zone1: z1 += credited
            case .zone2: z2 += credited
            case .zone3: z3 += credited
            case .zone4: z4 += credited
            case .zone5: z5 += credited
            }
        }

        return HRZoneDistribution(
            zone1Seconds: Int(round(z1)),
            zone2Seconds: Int(round(z2)),
            zone3Seconds: Int(round(z3)),
            zone4Seconds: Int(round(z4)),
            zone5Seconds: Int(round(z5))
        )
    }

    /// Estimates workout active calories (kcal) by mapping Karvonen Heart Rate Reserve (`%HRR`) into MET
    /// and feeding into `estimateActiveCalories(...)` (falling back to `activityFallbackMet` when HR is unavailable).
    public static func estimateWorkoutActiveCalories(
        averageBpm: Double,
        durationSeconds: Int,
        restingHeartRate: Double = 60.0,
        maxHeartRate: Int = 190,
        bodyWeightKg: Double = 70.0,
        activityFallbackMet: Double = 4.0
    ) -> Double {
        guard durationSeconds > 0, bodyWeightKg > 0 else { return 0.0 }
        let safeMax = Double(max(100, maxHeartRate))
        let resolvedMet: Double
        if averageBpm >= 40.0 {
            let safeRhr = min(safeMax - 20.0, max(35.0, restingHeartRate))
            let reserve = max(20.0, safeMax - safeRhr)
            let pctHrr = min(1.0, max(0.0, (averageBpm - safeRhr) / reserve))
            // Map 0...100% HRR to 1.0...10.5 MET (preserving active >= 1.5 MET gate)
            resolvedMet = 1.0 + (pctHrr * 9.5)
        } else {
            resolvedMet = max(1.5, activityFallbackMet)
        }
        return estimateActiveCalories(
            met: resolvedMet,
            durationSeconds: durationSeconds,
            bodyWeightKg: bodyWeightKg
        )
    }

    // MARK: - v0.9 Overnight SpO2 & Daytime Autonomic Stress DSP (DEC-005 Non-Diagnostic)

    /// Summarizes overnight blood oxygen saturation (SpO2) readings and transient dip regularity.
    /// Requires at least 5 physiological samples (`70...100%`) to avoid noisy single-reading estimates.
    public static func computeSpO2Summary(
        samples: [(timestampMs: Int64, spo2Percent: Double)],
        sleepDurationHours: Double
    ) -> OvernightSpO2Summary? {
        let valid = samples
            .filter { (70.0...100.0).contains($0.spo2Percent) }
            .sorted { $0.timestampMs < $1.timestampMs }
        guard valid.count >= 5 else { return nil }

        let values = valid.map(\.spo2Percent)
        let avg = round((values.reduce(0.0, +) / Double(values.count)) * 10.0) / 10.0
        let lowest = round((values.min() ?? avg) * 10.0) / 10.0
        let highest = round((values.max() ?? avg) * 10.0) / 10.0
        let globalMedian = percentile(values.sorted(), p: 0.50)

        // Count distinct transient >= 3% dips below trailing 10-minute baseline with hysteresis recovery
        let baselineWindowMs: Int64 = 600_000
        var dipCount = 0
        var inDip = false
        for i in 0..<valid.count {
            let current = valid[i]
            var windowVals: [Double] = []
            var j = i - 1
            while j >= 0 && (current.timestampMs - valid[j].timestampMs) <= baselineWindowMs {
                windowVals.append(valid[j].spo2Percent)
                j -= 1
            }
            let baseline = windowVals.count >= 3 ? percentile(windowVals.sorted(), p: 0.50) : globalMedian
            let drop = baseline - current.spo2Percent
            if !inDip && drop >= 3.0 {
                dipCount += 1
                inDip = true
            } else if inDip && drop <= 1.5 {
                inDip = false
            }
        }

        let hours = max(1.0, sleepDurationHours)
        let dipRate = round((Double(dipCount) / hours) * 100.0) / 100.0
        let tier: BreathingRegularityTier
        if dipRate < 1.0 {
            tier = .optimal
        } else if dipRate < 3.0 {
            tier = .good
        } else if dipRate < 5.0 {
            tier = .fair
        } else {
            tier = .variationsNoted
        }

        return OvernightSpO2Summary(
            averageSpO2: avg,
            lowestSpO2: lowest,
            highestSpO2: highest,
            sampleCount: valid.count,
            transientDipRatePerHour: dipRate,
            regularityTier: tier
        )
    }

    /// Computes stillness-gated 15-minute daytime autonomic stress buckets relative to personal rolling baselines.
    /// Excludes sleep windows, active workouts, active movement minutes (`MET >= 2.0`), and high-motion samples (`> 0.25`).
    public static func computeDaytimeStress(
        dateString: String,
        samples: [(timestampMs: Int64, heartRateBpm: Double, rmssdMs: Double, motionIntensity: Double)],
        temperatureSamples: [(timestampMs: Int64, celsius: Double)],
        excludedWindowsMs: [(startMs: Int64, endMs: Int64)],
        activeMetTimestampsMs: Set<Int64>,
        restingHeartRateBaseline: Double,
        hrvBaseline: Double,
        temperatureBaseline: Double?
    ) -> DaytimeStressSummary {
        let bucketDurationMs: Int64 = 900_000 // 15 minutes
        let minuteMs: Int64 = 60_000

        func floorDiv(_ value: Int64, by divisor: Int64) -> Int64 {
            let q = value / divisor
            let r = value % divisor
            return (r < 0) ? (q - 1) : q
        }

        // 1. Filter to calm, stillness-gated daytime samples outside sleep, workouts, and active MET minutes
        var groupedSamples: [Int64: [(hr: Double, rmssd: Double)]] = [:]
        for sample in samples {
            guard sample.heartRateBpm >= 35.0, sample.heartRateBpm <= 200.0, sample.rmssdMs > 0.0 else { continue }
            guard sample.motionIntensity <= 0.25 else { continue }
            let inExcluded = excludedWindowsMs.contains { sample.timestampMs >= $0.startMs && sample.timestampMs <= $0.endMs }
            if inExcluded { continue }
            let alignedMinute = floorDiv(sample.timestampMs, by: minuteMs) * minuteMs
            if activeMetTimestampsMs.contains(alignedMinute) { continue }

            let bucketStart = floorDiv(sample.timestampMs, by: bucketDurationMs) * bucketDurationMs
            groupedSamples[bucketStart, default: []].append((sample.heartRateBpm, sample.rmssdMs))
        }

        guard !groupedSamples.isEmpty else {
            return DaytimeStressSummary(dateString: dateString)
        }

        // 2. Group valid daytime skin temperature readings into matching 15-minute buckets
        var groupedTemps: [Int64: [Double]] = [:]
        for temp in temperatureSamples {
            guard temp.celsius >= 25.0, temp.celsius <= 45.0 else { continue }
            let bucketStart = floorDiv(temp.timestampMs, by: bucketDurationMs) * bucketDurationMs
            groupedTemps[bucketStart, default: []].append(temp.celsius)
        }

        // 3. Score raw composite stress index (0...100) per calm bucket
        let daytimeHrBaseline = max(45.0, restingHeartRateBaseline + 8.0)
        let safeHrvBaseline = max(15.0, hrvBaseline)

        struct RawBucket {
            let bucketStartMs: Int64
            let rawIndex: Double
            let avgHr: Double
            let avgRmssd: Double
            let tempDeltaC: Double?
            let sampleCount: Int
        }

        let sortedStarts = groupedSamples.keys.sorted()
        var rawBuckets: [RawBucket] = []
        rawBuckets.reserveCapacity(sortedStarts.count)

        for bucketStart in sortedStarts {
            guard let items = groupedSamples[bucketStart], !items.isEmpty else { continue }
            let hrs = items.map(\.hr).sorted()
            let rmssds = items.map(\.rmssd).sorted()
            let medHr = percentile(hrs, p: 0.50)
            let medRmssd = percentile(rmssds, p: 0.50)

            let tempDelta: Double?
            if let baseTemp = temperatureBaseline, let temps = groupedTemps[bucketStart], !temps.isEmpty {
                let medTemp = percentile(temps.sorted(), p: 0.50)
                tempDelta = round((medTemp - baseTemp) * 100.0) / 100.0
            } else {
                tempDelta = nil
            }

            let hrComp = min(1.5, max(-1.0, (medHr - daytimeHrBaseline) / max(8.0, 0.20 * daytimeHrBaseline)))
            let hrvComp = min(1.5, max(-1.0, (safeHrvBaseline - medRmssd) / max(10.0, 0.40 * safeHrvBaseline)))
            let tempComp = tempDelta.map { min(1.0, max(-0.5, -$0 / 0.80)) } ?? 0.0

            let rawScore = min(100.0, max(0.0, 50.0 + 40.0 * ((0.45 * hrComp) + (0.45 * hrvComp) + (0.10 * tempComp))))
            rawBuckets.append(RawBucket(
                bucketStartMs: bucketStart,
                rawIndex: rawScore,
                avgHr: round(medHr * 10.0) / 10.0,
                avgRmssd: round(medRmssd * 10.0) / 10.0,
                tempDeltaC: tempDelta,
                sampleCount: items.count
            ))
        }

        // 4. Apply 3-bucket [0.2, 0.6, 0.2] smoothing strictly across contiguous 15-minute calm buckets
        var buckets: [DaytimeStressBucket] = []
        buckets.reserveCapacity(rawBuckets.count)
        var restoredMin = 0, relaxedMin = 0, engagedMin = 0, stressedMin = 0
        var indexSum = 0.0

        for i in 0..<rawBuckets.count {
            let curr = rawBuckets[i]
            var weighted = 0.6 * curr.rawIndex
            var totalWeight = 0.6
            if i > 0, (curr.bucketStartMs - rawBuckets[i - 1].bucketStartMs) == bucketDurationMs {
                weighted += 0.2 * rawBuckets[i - 1].rawIndex
                totalWeight += 0.2
            }
            if i + 1 < rawBuckets.count, (rawBuckets[i + 1].bucketStartMs - curr.bucketStartMs) == bucketDurationMs {
                weighted += 0.2 * rawBuckets[i + 1].rawIndex
                totalWeight += 0.2
            }
            let smoothed = round(min(100.0, max(0.0, weighted / totalWeight)) * 10.0) / 10.0

            let state: DaytimeStressState
            if smoothed < 30.0 {
                state = .restored
                restoredMin += 15
            } else if smoothed < 50.0 {
                state = .relaxed
                relaxedMin += 15
            } else if smoothed < 72.0 {
                state = .engaged
                engagedMin += 15
            } else {
                state = .stressed
                stressedMin += 15
            }

            indexSum += smoothed
            buckets.append(DaytimeStressBucket(
                bucketStartMs: curr.bucketStartMs,
                state: state,
                stressIndex: smoothed,
                averageHeartRate: curr.avgHr,
                averageRmssd: curr.avgRmssd,
                temperatureDeltaC: curr.tempDeltaC,
                sampleCount: curr.sampleCount
            ))
        }

        let counts: [(DaytimeStressState, Int)] = [
            (.restored, restoredMin),
            (.relaxed, relaxedMin),
            (.engaged, engagedMin),
            (.stressed, stressedMin)
        ]
        let dominant = counts.max(by: { $0.1 < $1.1 }).flatMap { $0.1 > 0 ? $0.0 : nil }
        let avgIndex = round((indexSum / Double(buckets.count)) * 10.0) / 10.0

        return DaytimeStressSummary(
            dateString: dateString,
            restoredMinutes: restoredMin,
            relaxedMinutes: relaxedMin,
            engagedMinutes: engagedMin,
            stressedMinutes: stressedMin,
            dominantState: dominant,
            latestState: buckets.last?.state,
            averageStressIndex: avgIndex,
            validBucketCount: buckets.count,
            buckets: buckets
        )
    }
}

