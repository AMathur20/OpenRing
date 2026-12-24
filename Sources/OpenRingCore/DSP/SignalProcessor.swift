import Foundation
import Accelerate

/// Qualitative activity intensity zone derived from Metabolic Equivalent of Task (MET) (`v0.7` / DEC-022).
public enum ActivityIntensityZone: String, Codable, Sendable, Equatable {
    case inactive
    case low
    case medium
    case high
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

    /// Weighted composite Sleep Score v2 (0...100).
    public var compositeScore: Int {
        let weighted = (0.30 * Double(totalSleep)) +
                       (0.15 * Double(efficiency)) +
                       (0.15 * Double(deepSleep)) +
                       (0.15 * Double(remSleep)) +
                       (0.08 * Double(latency)) +
                       (0.07 * Double(timing)) +
                       (0.10 * Double(restfulness))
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

    /// Computes all 7 Sleep Score v2 contributors (0...100 each) per DEC-024.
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
        // 1. Total Sleep (w=0.30): 100 for 420...540m (taper above 600m down to 80 at >=720m), linear 0->420m
        let sleepMin = max(0.0, Double(totalSleepSeconds) / 60.0)
        let totalSleepScore: Double
        if sleepMin < 420.0 {
            totalSleepScore = 100.0 * (sleepMin / 420.0)
        } else if sleepMin <= 600.0 {
            totalSleepScore = 100.0
        } else {
            totalSleepScore = max(80.0, 100.0 - 20.0 * ((sleepMin - 600.0) / 120.0))
        }

        // 2. Efficiency (w=0.15): 100 * clamp(efficiencyRatio / 0.85, 0, 1)
        let efficiencyScore = 100.0 * min(1.0, max(0.0, efficiencyRatio / 0.85))

        // 3. Deep Sleep (w=0.15): 60% ratio (clamp(deepPct / 0.13, 0, 1)) + 40% floor (clamp(deepMin / 60, 0, 1))
        let deepMin = max(0.0, Double(deepSleepSeconds) / 60.0)
        let deepPct = totalSleepSeconds > 0 ? max(0.0, Double(deepSleepSeconds) / Double(totalSleepSeconds)) : 0.0
        let deepRatioPart = min(1.0, max(0.0, deepPct / 0.13))
        let deepFloorPart = min(1.0, max(0.0, deepMin / 60.0))
        let deepScore = 100.0 * ((0.60 * deepRatioPart) + (0.40 * deepFloorPart))

        // 4. REM Sleep (w=0.15): 100 * clamp(remPct / 0.20, 0, 1)
        let remPct = totalSleepSeconds > 0 ? max(0.0, Double(remSleepSeconds) / Double(totalSleepSeconds)) : 0.0
        let remScore = 100.0 * min(1.0, max(0.0, remPct / 0.20))

        // 5. Latency (w=0.08): U-curve — 100 for 10...20m; <10m: 60@0m->100@10m; >20m: 100@20m->0@>=90m; 85 neutral if nil
        let latencyScore: Double
        if let rawLatency = latencyMinutes {
            let l = max(0.0, rawLatency)
            if l < 10.0 {
                latencyScore = 60.0 + 40.0 * (l / 10.0)
            } else if l <= 20.0 {
                latencyScore = 100.0
            } else {
                latencyScore = max(0.0, 100.0 * (1.0 - (l - 20.0) / 70.0))
            }
        } else {
            latencyScore = 85.0
        }

        // 6. Timing (w=0.07): 100 for local midpoint in [0.0, 3.0], -15 pts/hr circular distance outside; 85 neutral if nil
        let timingScore: Double
        if let rawMidpoint = midpointLocalHours {
            var m = rawMidpoint.truncatingRemainder(dividingBy: 24.0)
            if m < 0 { m += 24.0 }
            if m <= 3.0 {
                timingScore = 100.0
            } else {
                let circularDistance = min(m - 3.0, 24.0 - m)
                timingScore = max(0.0, 100.0 - (15.0 * circularDistance))
            }
        } else {
            timingScore = 85.0
        }

        // 7. Restfulness (w=0.10): 100 - 12 * max(0, wakes/hr - 0.5) - 10 * max(0, motionBurstRatio)
        let excessWakes = max(0.0, wakeTransitionsPerHour - 0.5)
        let motionPenalty = max(0.0, highMotionBurstRatio) * 10.0
        let restfulnessScore = min(100.0, max(0.0, 100.0 - (12.0 * excessWakes) - motionPenalty))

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
}

