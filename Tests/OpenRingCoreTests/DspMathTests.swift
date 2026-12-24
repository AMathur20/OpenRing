import Testing
import Foundation
@testable import OpenRingCore

@Suite("DSP Math & Physiological Algorithm Tests")
struct DspMathTests {
    
    @Test("rMSSD computation on synthetic IBI series")
    func testRmssdComputation() {
        // Inter-beat intervals (in ms) simulating steady resting heart rate around 60 bpm (1000ms) with minor HRV
        let ibiSeries: [Double] = [
            1000.0, 1020.0, 990.0, 1015.0, 980.0, 1030.0, 995.0, 1010.0
        ]
        
        let rmssd = SignalProcessor.computeRmssd(ibiSeries: ibiSeries)
        #expect(rmssd != nil)
        if let val = rmssd {
            #expect(val > 20.0 && val < 50.0)
        }
    }
    
    @Test("Artifact filtering in rMSSD computation excludes non-adjacent beats across outliers")
    func testRmssdArtifactRejection() throws {
        // Only (1000, 1020) [+20] and (1010, 990) [-20] are originally adjacent valid beats -> exact rMSSD = 20.0
        // (Compacting out 150/2500 first would falsely include (1020, 1010) [-10] and yield sqrt(300) ≈ 17.32.)
        let dirtySeries: [Double] = [
            1000.0, 1020.0, 150.0, 2500.0, 1010.0, 990.0
        ]
        let rmssd = try #require(SignalProcessor.computeRmssd(ibiSeries: dirtySeries))
        #expect(abs(rmssd - 20.0) < 0.0001)

        // Two valid clusters separated by an outlier with a 140ms inter-cluster gap (<= 300ms threshold):
        // intra-cluster diffs are both +10ms -> exact rMSSD must be 10.0 (NOT ~81.24 from differencing 810 & 950).
        let clusteredSeries: [Double] = [
            800.0, 810.0, 2500.0, 950.0, 960.0
        ]
        let clusteredRmssd = try #require(SignalProcessor.computeRmssd(ibiSeries: clusteredSeries))
        #expect(abs(clusteredRmssd - 10.0) < 0.0001)

        // No two valid beats are originally adjacent -> must return nil
        let isolatedValidBeats: [Double] = [
            800.0, 2500.0, 810.0, 150.0, 820.0
        ]
        #expect(SignalProcessor.computeRmssd(ibiSeries: isolatedValidBeats) == nil)
    }
    
    @Test("Exponential Moving Average 14-day update")
    func testEmaBaselineUpdate() {
        // Initial baseline equals first day
        let day1 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: nil, newDailyValue: 50.0)
        #expect(day1 == 50.0)
        
        // Day 2 update with alpha = 2 / 15 = 0.13333...
        let day2 = SignalProcessor.updateExponentialMovingAverage(currentBaseline: day1, newDailyValue: 60.0)
        #expect(day2 > 50.0 && day2 < 52.0)
    }
    
    @Test("Readiness score bounds and penalty calculation")
    func testReadinessScoring() {
        // Optimal conditions: no RHR elevation, no HRV suppression, normal temp, 100% sleep efficiency
        let optimalScore = SignalProcessor.computeReadinessScore(
            nightlyRhr: 50.0,
            baselineRhr: 52.0,
            nightlyHrv: 65.0,
            baselineHrv: 60.0,
            temperatureDeviationCelsius: 0.0,
            sleepEfficiencyPercent: 100.0
        )
        #expect(optimalScore == 100)
        
        // Severe strain conditions: +8 bpm RHR, -40% HRV, +0.65 C temp, 70% sleep efficiency
        let strainedScore = SignalProcessor.computeReadinessScore(
            nightlyRhr: 60.0,
            baselineRhr: 52.0,
            nightlyHrv: 36.0,
            baselineHrv: 60.0,
            temperatureDeviationCelsius: 0.65,
            sleepEfficiencyPercent: 70.0
        )
        #expect(strainedScore < 75)
        #expect(strainedScore >= 0)
    }

    @Test("Sleep score mathematical bounds and component weights (DEC-016)")
    func testSleepScoreBoundsAndWeights() {
        // Optimal 8-hour sleep session with full deep and REM stages
        let perfectScore = SignalProcessor.computeSleepScore(
            durationSeconds: 28_800, // 8 hours -> 35 pts
            efficiencyRatio: 0.92,   // 92% (>=85%) -> 30 pts
            deepSleepSeconds: 6_000, // 100 min (>=90m) -> 20 pts
            remSleepSeconds: 6_000   // 100 min (>=90m) -> 15 pts
        )
        #expect(perfectScore == 100)

        // Short sleep session (4 hours) with standard efficiency and full deep/REM
        let shortSleepScore = SignalProcessor.computeSleepScore(
            durationSeconds: 14_400, // 4 hours -> (4/7)*35 = 20 pts
            efficiencyRatio: 0.85,   // 85% -> 30 pts
            deepSleepSeconds: 5_400, // 90 min -> 20 pts
            remSleepSeconds: 5_400   // 90 min -> 15 pts
        )
        #expect(shortSleepScore == 85)

        // Poor sleep efficiency (60%)
        let restlessScore = SignalProcessor.computeSleepScore(
            durationSeconds: 25_200, // 7 hours -> 35 pts
            efficiencyRatio: 0.60,   // (0.60/0.85)*30 = 21.18 pts
            deepSleepSeconds: 5_400, // 20 pts
            remSleepSeconds: 5_400   // 15 pts
        )
        #expect(restlessScore == 91)

        // Zero sleep edge case
        let zeroScore = SignalProcessor.computeSleepScore(
            durationSeconds: 0,
            efficiencyRatio: 0.0,
            deepSleepSeconds: 0,
            remSleepSeconds: 0
        )
        #expect(zeroScore == 0)
    }

    @Test("Open heuristic sleep stage fallback classifier single and batch (DEC-011)")
    func testHeuristicSleepStageFallback() {
        let baselineRhr = 55.0

        // High motion (>0.30) -> Awake
        #expect(SignalProcessor.classifySleepStageHeuristic(
            heartRateBpm: 54.0,
            baselineRhr: baselineRhr,
            motionIntensity: 0.45
        ) == .awake)

        // Low motion (<0.05) and bradycardia (<= 95% of baseline) -> Deep
        #expect(SignalProcessor.classifySleepStageHeuristic(
            heartRateBpm: 50.0,
            baselineRhr: baselineRhr,
            motionIntensity: 0.02
        ) == .deep)

        // Mild motion (<0.15) and sympathetic activation (> 105% of baseline) -> REM
        #expect(SignalProcessor.classifySleepStageHeuristic(
            heartRateBpm: 60.0,
            baselineRhr: baselineRhr,
            motionIntensity: 0.08
        ) == .rem)

        // Standard resting -> Light
        #expect(SignalProcessor.classifySleepStageHeuristic(
            heartRateBpm: 54.0,
            baselineRhr: baselineRhr,
            motionIntensity: 0.10
        ) == .light)

        // Multi-epoch batch classifier
        let epochSamples: [(heartRateBpm: Double, motionIntensity: Double)] = [
            (50.0, 0.01), // deep
            (54.0, 0.10), // light
            (62.0, 0.09), // rem
            (70.0, 0.50)  // awake
        ]
        let batchStages = SignalProcessor.classifySleepStagesHeuristic(
            samples: epochSamples,
            baselineRhr: baselineRhr
        )
        #expect(batchStages == [.deep, .light, .rem, .awake])
    }

    @Test("14-day EMA multi-day convergence progression")
    func testFourteenDayEmaConvergence() {
        var baseline: Double? = nil

        // Day 1 initialization
        baseline = SignalProcessor.updateExponentialMovingAverage(currentBaseline: baseline, newDailyValue: 50.0)
        #expect(baseline == 50.0)

        // 14 days of sustained 65.0 bpm
        let alpha = 2.0 / 15.0
        var expected = 50.0
        for _ in 1...14 {
            baseline = SignalProcessor.updateExponentialMovingAverage(currentBaseline: baseline, newDailyValue: 65.0)
            expected = (65.0 * alpha) + (expected * (1.0 - alpha))
            #expect(abs((baseline ?? 0) - expected) < 0.0001)
        }

        // After 14 days of +15 bpm, baseline smoothly transitions to ~62.9 bpm
        let finalBaseline = baseline ?? 0
        #expect(finalBaseline > 62.0 && finalBaseline < 64.0)
    }

    @Test("InMemoryAuthKeyStore CRUD, validation, and loadOrCreateKey isolation")
    func testInMemoryAuthKeyStore() throws {
        let store: any AuthKeyStoring = InMemoryAuthKeyStore()
        #expect(try store.loadKey() == nil)

        // Reject invalid key length
        #expect(throws: KeychainAuthKeyError.invalidKeyLength(4)) {
            try store.saveKey(Data([0x01, 0x02, 0x03, 0x04]))
        }
        #expect(try store.loadKey() == nil)

        // loadOrCreateKey generates a 16-byte key once, then reuses it
        let first = try store.loadOrCreateKey()
        #expect(first.key.count == 16)
        #expect(first.isNewlyGenerated == true)

        let second = try store.loadOrCreateKey()
        #expect(second.key == first.key)
        #expect(second.isNewlyGenerated == false)

        // Overwrite with explicit key & delete cleanly
        let customKey = Data((0x10...0x1F).map { UInt8($0) })
        try store.saveKey(customKey)
        #expect(try store.loadKey() == customKey)

        try store.deleteKey()
        #expect(try store.loadKey() == nil)
    }

    // MARK: - v0.3.2 / DEC-024 Scoring Tests

    @Test("ScoreTier maps 85/70/60 boundaries and labels accurately (DEC-024)")
    func testScoreTierBoundaries() {
        #expect(ScoreTier(score: 100) == .optimal)
        #expect(ScoreTier(score: 85) == .optimal)
        #expect(ScoreTier(score: 85).label == "Optimal")

        #expect(ScoreTier(score: 84) == .good)
        #expect(ScoreTier(score: 70) == .good)
        #expect(ScoreTier(score: 70).label == "Good")

        #expect(ScoreTier(score: 69) == .fair)
        #expect(ScoreTier(score: 60) == .fair)
        #expect(ScoreTier(score: 60).label == "Fair")

        #expect(ScoreTier(score: 59) == .payAttention)
        #expect(ScoreTier(score: 0) == .payAttention)
        #expect(ScoreTier(score: 0).label == "Pay Attention")
    }

    @Test("60-day slow EMA update uses alpha = 2/61 and initializes cleanly")
    func testUpdateEMA60d() {
        let day1 = SignalProcessor.updateEMA60d(current: 50.0, previous: nil)
        #expect(day1 == 50.0)

        let day2 = SignalProcessor.updateEMA60d(current: 80.5, previous: day1)
        let expected = 80.5 * (2.0 / 61.0) + 50.0 * (59.0 / 61.0) // 51.0 exact!
        #expect(abs(day2 - expected) < 1e-6)
        #expect(abs(day2 - 51.0) < 1e-6)
    }

    @Test("Sleep Score v2 evaluates all 7 contributors including Latency U-curve, Timing, Deep blend, REM, and Restfulness (DEC-024)")
    func testSleepContributorsV2Curves() throws {
        // 1. Optimal night: 8h sleep, 90% eff, 18% deep (86m), 22% REM (106m), 15m latency, 1:30 AM midpoint, 0.25 wakes/hr
        let optimal = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 28_800,
            efficiencyRatio: 0.90,
            deepSleepSeconds: 5_184, // 86.4m (18% >= 13% and >= 60m)
            remSleepSeconds: 6_336,  // 105.6m (22% >= 20%)
            latencyMinutes: 15.0,
            midpointLocalHours: 1.5,
            wakeTransitionsPerHour: 0.25,
            highMotionBurstRatio: 0.0
        )
        #expect(optimal.totalSleep == 100)
        #expect(optimal.efficiency == 100)
        #expect(optimal.deepSleep == 100)
        #expect(optimal.remSleep == 100)
        #expect(optimal.latency == 100)
        #expect(optimal.timing == 100)
        #expect(optimal.restfulness == 100)
        #expect(optimal.compositeScore == 100)
        #expect(optimal.tier == .optimal)

        // 2. Latency U-curve: <5m sleep-deprivation crash vs 15m optimal vs 45m slow onset vs >=90m floor
        let crashLatency = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 28_800, efficiencyRatio: 0.90, deepSleepSeconds: 5_184, remSleepSeconds: 6_336,
            latencyMinutes: 2.5
        )
        #expect(crashLatency.latency == 70) // 60 + 40*(2.5/10) = 70
        let slowLatency = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 28_800, efficiencyRatio: 0.90, deepSleepSeconds: 5_184, remSleepSeconds: 6_336,
            latencyMinutes: 45.0
        )
        #expect(slowLatency.latency == 64) // round(100 * (1 - 25/70)) = 64
        let extremeLatency = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 28_800, efficiencyRatio: 0.90, deepSleepSeconds: 5_184, remSleepSeconds: 6_336,
            latencyMinutes: 95.0
        )
        #expect(extremeLatency.latency == 0)
        let nilLatency = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 28_800, efficiencyRatio: 0.90, deepSleepSeconds: 5_184, remSleepSeconds: 6_336,
            latencyMinutes: nil, midpointLocalHours: nil
        )
        #expect(nilLatency.latency == 85)
        #expect(nilLatency.timing == 85)

        // 3. Timing curve: 01:30 AM (100) vs 05:30 AM (2.5h past 03:00 -> 63) vs 11:00 PM (1h before midnight -> 85)
        let lateTiming = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 28_800, efficiencyRatio: 0.90, deepSleepSeconds: 5_184, remSleepSeconds: 6_336,
            midpointLocalHours: 5.5
        )
        #expect(lateTiming.timing == 63) // round(100 - 15*2.5) = 63
        let earlyTiming = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 28_800, efficiencyRatio: 0.90, deepSleepSeconds: 5_184, remSleepSeconds: 6_336,
            midpointLocalHours: 23.0
        )
        #expect(earlyTiming.timing == 85) // 100 - 15*1.0 = 85

        // 4. Deep sleep 60% ratio + 40% floor blend & REM 20% target & oversleep taper > 600m
        let shortDeepNight = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 21_600, // 6h (360m -> 86)
            efficiencyRatio: 0.85,
            deepSleepSeconds: 2_700,   // 45m -> 12.5% (ratio=12.5/13=0.9615, floor=45/60=0.75 -> 88)
            remSleepSeconds: 2_160,    // 10% -> 50
            wakeTransitionsPerHour: 2.5,
            highMotionBurstRatio: 1.0
        )
        #expect(shortDeepNight.totalSleep == 86)
        #expect(shortDeepNight.deepSleep == 88)
        #expect(shortDeepNight.remSleep == 50)
        #expect(shortDeepNight.restfulness == 66) // 100 - 12*(2.5-0.5) - 10*1.0 = 66

        let oversleep = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 43_200, // 720m -> tapers down to 80
            efficiencyRatio: 0.90, deepSleepSeconds: 6_000, remSleepSeconds: 9_000
        )
        #expect(oversleep.totalSleep == 80)

        // 5. Stage helpers: latency, wake transitions/hr, local midpoint
        let stages: [SleepStage] = [.awake, .awake, .awake, .light, .deep, .awake, .rem, .light]
        #expect(SignalProcessor.computeSleepLatencyMinutes(stages: stages, epochSeconds: 300.0) == 15.0)
        #expect(SignalProcessor.computeSleepLatencyMinutes(stages: [.awake, .awake]) == nil)
        let wakesPerHour = SignalProcessor.computeWakeTransitionsPerHour(stages: stages, totalSleepSeconds: 7_200)
        #expect(abs(wakesPerHour - 0.5) < 1e-6) // 1 asleep->awake transition / 2h = 0.5/hr

        let utc = try #require(TimeZone(secondsFromGMT: 0))
        // 2026-12-19 22:00 UTC to 2026-12-20 06:00 UTC -> midpoint 02:00 UTC
        let startMs: Int64 = 1_797_717_600_000 // 2026-12-19T22:00:00Z
        let endMs: Int64 = startMs + 8 * 3_600_000
        let midpoint = SignalProcessor.computeLocalMidpointHours(startMs: startMs, endMs: endMs, timeZone: utc)
        #expect(abs(midpoint - 2.0) < 1e-4)
    }

    @Test("Readiness Score v2 enforces Recovery Index 6-hour rule, RHR deadband & outlier guard, two-sided temp, and dual-window HRV/Sleep balance (DEC-024)")
    func testReadinessContributorsV2Curves() throws {
        // 1. Recovery Index 6-hour rule from nocturnal HR series
        let sleepStart: Int64 = 1_700_000_000_000
        let sleepEnd: Int64 = sleepStart + 8 * 3_600_000 // 8h night
        // Hammock curve: HR bottoms at +1.5h -> 6.5h remaining before wake
        let hammockHRs: [(timestampMs: Int64, bpm: Double)] = [
            (sleepStart + 0 * 1_800_000, 62.0),
            (sleepStart + 1 * 1_800_000, 58.0),
            (sleepStart + 2 * 1_800_000, 52.0),
            (sleepStart + 3 * 1_800_000, 50.0), // +1.5h -> lowest smoothed HR!
            (sleepStart + 4 * 1_800_000, 51.0),
            (sleepStart + 10 * 1_800_000, 55.0),
            (sleepStart + 15 * 1_800_000, 60.0)
        ]
        let hammockHours = try #require(SignalProcessor.computeRecoveryIndexHours(
            nocturnalHeartRates: hammockHRs, sleepStartMs: sleepStart, sleepEndMs: sleepEnd
        ))
        #expect(abs(hammockHours - 6.5) < 1e-6)

        // Late-drop curve: HR bottoms at +7.5h -> 0.5h remaining before wake
        let lateDropHRs: [(timestampMs: Int64, bpm: Double)] = [
            (sleepStart + 0 * 1_800_000, 68.0),
            (sleepStart + 8 * 1_800_000, 64.0),
            (sleepStart + 14 * 1_800_000, 58.0),
            (sleepStart + 15 * 1_800_000, 54.0) // +7.5h -> 0.5h before wake
        ]
        let lateDropHours = try #require(SignalProcessor.computeRecoveryIndexHours(
            nocturnalHeartRates: lateDropHRs, sleepStartMs: sleepStart, sleepEndMs: sleepEnd
        ))
        #expect(abs(lateDropHours - 0.5) < 1e-6)

        // 2. Optimal Readiness with +2.5 bpm RHR inside deadband, ±0.50 C temp inside optimal band, >=6h recovery
        let optimal = SignalProcessor.computeReadinessContributors(
            nightlyRhr: 54.5, rhrBaseline: 52.0, // +2.5 bpm -> deadband -> 100
            nightlyHrv: 60.0, hrvBaseline14d: 60.0, hrvBaseline60d: 60.0,
            recoveryIndexHours: hammockHours,
            previousNightSleepScore: 100,
            sleepDurationBaseline14dMinutes: 460.0, sleepDurationBaseline60dMinutes: 450.0,
            temperatureDeviationCelsius: -0.50,
            nightlyRespiratoryRate: 15.0, respiratoryRateBaseline: 14.2 // |delta|=0.8 <= 1.0 -> 100
        )
        #expect(optimal.rhrScore == 100)
        #expect(optimal.hrvBalanceScore == 100)
        #expect(optimal.recoveryIndexScore == 100)
        #expect(optimal.sleepBalanceScore == 100)
        #expect(optimal.temperatureScore == 100)
        #expect(optimal.respiratoryRateScore == 100)
        #expect(optimal.compositeScore == 100)
        #expect(optimal.tier == .optimal)

        // 3. RHR elevated (+5.0 bpm -> 70) vs markedly suppressed (-12.0 bpm -> 90) vs healthy lower (-5.0 bpm -> 100)
        let elevatedRhr = SignalProcessor.computeReadinessContributors(
            nightlyRhr: 57.0, rhrBaseline: 52.0,
            nightlyHrv: 60.0, hrvBaseline14d: 60.0, hrvBaseline60d: 60.0,
            recoveryIndexHours: 6.0, previousNightSleepScore: 85,
            sleepDurationBaseline14dMinutes: 450.0, sleepDurationBaseline60dMinutes: 450.0,
            temperatureDeviationCelsius: 0.0
        )
        #expect(elevatedRhr.rhrScore == 70) // 100 - 12*(5.0 - 2.5) = 70

        let suppressedOutlierRhr = SignalProcessor.computeReadinessContributors(
            nightlyRhr: 40.0, rhrBaseline: 52.0, // -12.0 bpm -> 100 - 5*2 = 90
            nightlyHrv: 60.0, hrvBaseline14d: 60.0, hrvBaseline60d: 60.0,
            recoveryIndexHours: 6.0, previousNightSleepScore: 85,
            sleepDurationBaseline14dMinutes: 450.0, sleepDurationBaseline60dMinutes: 450.0,
            temperatureDeviationCelsius: 0.0
        )
        #expect(suppressedOutlierRhr.rhrScore == 90)

        let healthyLowerRhr = SignalProcessor.computeReadinessContributors(
            nightlyRhr: 47.0, rhrBaseline: 52.0, // -5.0 bpm -> 100
            nightlyHrv: 60.0, hrvBaseline14d: 60.0, hrvBaseline60d: 60.0,
            recoveryIndexHours: 6.0, previousNightSleepScore: 85,
            sleepDurationBaseline14dMinutes: 450.0, sleepDurationBaseline60dMinutes: 450.0,
            temperatureDeviationCelsius: 0.0
        )
        #expect(healthyLowerRhr.rhrScore == 100)

        // 4. Two-sided temperature symmetry (+0.80 C and -0.80 C both score 70) & late Recovery Index (0.5h -> 40)
        let hotTemp = SignalProcessor.computeReadinessContributors(
            nightlyRhr: 52.0, rhrBaseline: 52.0,
            nightlyHrv: 45.0, hrvBaseline14d: 50.0, hrvBaseline60d: 60.0,
            recoveryIndexHours: lateDropHours,
            previousNightSleepScore: 80,
            sleepDurationBaseline14dMinutes: 360.0, sleepDurationBaseline60dMinutes: 450.0,
            temperatureDeviationCelsius: 0.80,
            nightlyRespiratoryRate: 17.0, respiratoryRateBaseline: 14.0 // excess 2.0 -> 70
        )
        let coldTemp = SignalProcessor.computeReadinessContributors(
            nightlyRhr: 52.0, rhrBaseline: 52.0,
            nightlyHrv: 45.0, hrvBaseline14d: 50.0, hrvBaseline60d: 60.0,
            recoveryIndexHours: lateDropHours,
            previousNightSleepScore: 80,
            sleepDurationBaseline14dMinutes: 360.0, sleepDurationBaseline60dMinutes: 450.0,
            temperatureDeviationCelsius: -0.80,
            nightlyRespiratoryRate: 17.0, respiratoryRateBaseline: 14.0
        )
        #expect(hotTemp.temperatureScore == 70)
        #expect(coldTemp.temperatureScore == 70)
        #expect(hotTemp.compositeScore == coldTemp.compositeScore)
        #expect(hotTemp.recoveryIndexScore == 40)
        #expect(hotTemp.sleepBalanceScore == 80) // 360 / 450 = 80
        #expect(hotTemp.respiratoryRateScore == 70)
        // HRV balance: 0.60*(45/50*100=90) + 0.40*(50/60*100=83.33) = 54 + 33.33 = 87
        #expect(hotTemp.hrvBalanceScore == 87)

        // 5. Nil recoveryIndexHours -> 85 neutral & nil respiratoryRate -> body balance uses temp directly
        let neutralRecovery = SignalProcessor.computeReadinessContributors(
            nightlyRhr: 52.0, rhrBaseline: 52.0,
            nightlyHrv: 60.0, hrvBaseline14d: 60.0, hrvBaseline60d: 60.0,
            recoveryIndexHours: nil,
            previousNightSleepScore: 100,
            sleepDurationBaseline14dMinutes: 450.0, sleepDurationBaseline60dMinutes: 450.0,
            temperatureDeviationCelsius: 0.0
        )
        #expect(neutralRecovery.recoveryIndexScore == 85)
        #expect(neutralRecovery.respiratoryRateScore == nil)
    }

    @Test("v0.6 classifyNocturnalSleepStages produces balanced Deep/REM/Light/Awake on tight-HR nights and stillness-gates vitals")
    func testNocturnalPercentileUltradianStagingAndStillnessGatedVitals() {
        // 8-hour night (96 x 5-min epochs) with realistic tight HR range (48-55 bpm) where fixed ±5% fails
        var epochs: [SignalProcessor.NocturnalStagingEpoch] = []
        for i in 0..<96 {
            let progress = Double(i) / 95.0
            if i < 2 {
                // Sleep onset latency (10 min Awake)
                epochs.append(.init(heartRateBpm: 58.0, rmssdMs: 32.0, motionIntensity: 0.45))
            } else if i == 40 {
                // Mid-night wake burst
                epochs.append(.init(heartRateBpm: 62.0, rmssdMs: 25.0, motionIntensity: 0.50))
            } else if progress < 0.45 {
                // First half: lower HR + higher HRV -> Deep & Light
                let hr = (i % 6 < 3) ? 48.0 : 50.5
                let hrv = (i % 6 < 3) ? 68.0 : 55.0
                epochs.append(.init(heartRateBpm: hr, rmssdMs: hrv, motionIntensity: 0.02))
            } else {
                // Second half: slightly higher HR + variable HRV -> REM & Light
                let hr = (i % 6 < 3) ? 53.5 : 51.0
                let hrv = (i % 6 < 3) ? 45.0 : 56.0
                epochs.append(.init(heartRateBpm: hr, rmssdMs: hrv, motionIntensity: 0.04))
            }
        }

        let stages = SignalProcessor.classifyNocturnalSleepStages(epochs: epochs)
        #expect(stages.count == 96)
        // Onset latency & high-motion awake burst preserved
        #expect(stages[0] == .awake)
        #expect(stages[1] == .awake)
        #expect(stages[40] == .awake)

        let deepCount = stages.filter { $0 == .deep }.count
        let remCount = stages.filter { $0 == .rem }.count
        let lightCount = stages.filter { $0 == .light }.count
        #expect(deepCount >= 12) // >= 60 min Deep
        #expect(remCount >= 12)  // >= 60 min REM
        #expect(lightCount >= 10)

        // Stillness-gated nocturnal vitals exclude high-motion awake spikes when calm samples exist
        let vitals = SignalProcessor.aggregateNocturnalVitals(samples: [
            (heartRateBpm: 72.0, rmssdMs: 120.0, motionIntensity: 0.60), // high-motion awake spike -> excluded
            (heartRateBpm: 48.0, rmssdMs: 40.0, motionIntensity: 0.05),
            (heartRateBpm: 50.0, rmssdMs: 42.0, motionIntensity: 0.08)
        ])
        #expect(vitals.lowestHr == 48)
        #expect(abs((vitals.averageHr ?? 0) - 49.0) < 0.001)
        #expect(abs((vitals.averageRmssd ?? 0) - 41.0) < 0.001)
    }

    // MARK: - v0.7 / DEC-022 Activity & Step Estimation DSP Tests

    @Test("v0.7 piecewise MET decoding, activity zone boundaries, steps, distance, and active calories (DEC-022)")
    func testActivityMetDecodingZonesStepsDistanceCalories() {
        // 1. Piecewise MET byte decoding
        #expect(SignalProcessor.decodeMetByte(0) == 0.0)
        #expect(SignalProcessor.decodeMetByte(1) == 0.1)
        #expect(SignalProcessor.decodeMetByte(15) == 1.5)
        #expect(SignalProcessor.decodeMetByte(26) == 2.6)
        #expect(SignalProcessor.decodeMetByte(127) == 12.7)
        #expect(SignalProcessor.decodeMetByte(128) == 12.8)
        #expect(SignalProcessor.decodeMetByte(129) == 13.0)
        #expect(SignalProcessor.decodeMetByte(255) == 38.2)

        // 2. Activity intensity zone boundaries (< 1.5, 1.5..<3.0, 3.0..<6.0, >= 6.0)
        #expect(SignalProcessor.classifyActivityZone(met: 0.0) == .inactive)
        #expect(SignalProcessor.classifyActivityZone(met: 1.49) == .inactive)
        #expect(SignalProcessor.classifyActivityZone(met: 1.5) == .low)
        #expect(SignalProcessor.classifyActivityZone(met: 2.99) == .low)
        #expect(SignalProcessor.classifyActivityZone(met: 3.0) == .medium)
        #expect(SignalProcessor.classifyActivityZone(met: 5.99) == .medium)
        #expect(SignalProcessor.classifyActivityZone(met: 6.0) == .high)
        #expect(SignalProcessor.classifyActivityZone(met: 12.8) == .high)

        // 3. Step estimation from MET (zero phantom desk steps below 1.5 MET + piecewise cadence ramp + 190 spm cap)
        #expect(SignalProcessor.estimateStepsFromMet(0.0) == 0)
        #expect(SignalProcessor.estimateStepsFromMet(1.4) == 0)
        #expect(SignalProcessor.estimateStepsFromMet(1.49) == 0)
        #expect(SignalProcessor.estimateStepsFromMet(3.0, durationSeconds: 0) == 0)
        #expect(SignalProcessor.estimateStepsFromMet(3.0, durationSeconds: -30) == 0)
        #expect(SignalProcessor.estimateStepsFromMet(1.5) == 0)
        #expect(SignalProcessor.estimateStepsFromMet(1.6) == 6)
        #expect(SignalProcessor.estimateStepsFromMet(2.25) == 45)
        #expect(SignalProcessor.estimateStepsFromMet(2.6) == 66)
        #expect(SignalProcessor.estimateStepsFromMet(3.0) == 90)
        #expect(SignalProcessor.estimateStepsFromMet(4.5) == 113)
        #expect(SignalProcessor.estimateStepsFromMet(6.0) == 135)
        #expect(SignalProcessor.estimateStepsFromMet(8.0) == 157)
        #expect(SignalProcessor.estimateStepsFromMet(15.0) == 190) // capped at 190 steps/min
        #expect(SignalProcessor.estimateStepsFromMet(3.0, durationSeconds: 30) == 45) // 30s scaling

        // 4. Distance estimation (default 0.762 m stride & non-negative guard)
        #expect(SignalProcessor.estimateDistanceMeters(steps: 0) == 0.0)
        #expect(SignalProcessor.estimateDistanceMeters(steps: -50) == 0.0)
        #expect(abs(SignalProcessor.estimateDistanceMeters(steps: 1000) - 762.0) < 1e-6)
        #expect(abs(SignalProcessor.estimateDistanceMeters(steps: 1000, strideMeters: 0.80) - 800.0) < 1e-6)

        // 5. ACSM active calories (above 1.0 MET rest, gated at >= 1.5 MET, rounded to 2 decimal places)
        #expect(SignalProcessor.estimateActiveCalories(met: 1.4) == 0.0)
        #expect(SignalProcessor.estimateActiveCalories(met: 3.0, durationSeconds: 0) == 0.0)
        #expect(SignalProcessor.estimateActiveCalories(met: 3.0, durationSeconds: 60, bodyWeightKg: 70.0) == 2.45)
        #expect(SignalProcessor.estimateActiveCalories(met: 6.0, durationSeconds: 30, bodyWeightKg: 70.0) == 3.06)
        #expect(SignalProcessor.estimateActiveCalories(met: 1.5, durationSeconds: 60, bodyWeightKg: 80.0) == 0.7)
    }
}

