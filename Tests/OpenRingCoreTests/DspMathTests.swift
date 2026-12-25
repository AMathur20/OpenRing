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

    @Test("Sleep Score evaluates all 7 contributors with DEC-030 Gen 3 firmware weights and calibrated curves")
    func testSleepContributorsV2Curves() throws {
        // 1. Optimal night: 8h30m sleep, 94% eff, 80m deep, 110m REM, 15m latency, 1:30 AM midpoint, 0.5 wakes/hr, 0.05 motion
        let optimal = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 30_600,
            efficiencyRatio: 0.94,
            deepSleepSeconds: 4_800,
            remSleepSeconds: 6_600,
            latencyMinutes: 15.0,
            midpointLocalHours: 1.5,
            wakeTransitionsPerHour: 0.5,
            highMotionBurstRatio: 0.05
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

        // 2. Latency U-curve: <10m (20->100), 10...20m (100), >20m (100->0 at >=75m), nil -> 75
        let crashLatency = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 30_600, efficiencyRatio: 0.94, deepSleepSeconds: 4_800, remSleepSeconds: 6_600,
            latencyMinutes: 2.5
        )
        #expect(crashLatency.latency == 40) // 20 + 80*(2.5/10) = 40
        let slowLatency = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 30_600, efficiencyRatio: 0.94, deepSleepSeconds: 4_800, remSleepSeconds: 6_600,
            latencyMinutes: 45.0
        )
        #expect(slowLatency.latency == 55) // round(100 * (1 - 25/55)) = 55
        let extremeLatency = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 30_600, efficiencyRatio: 0.94, deepSleepSeconds: 4_800, remSleepSeconds: 6_600,
            latencyMinutes: 80.0
        )
        #expect(extremeLatency.latency == 0)
        let nilLatency = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 30_600, efficiencyRatio: 0.94, deepSleepSeconds: 4_800, remSleepSeconds: 6_600,
            latencyMinutes: nil, midpointLocalHours: nil
        )
        #expect(nilLatency.latency == 75)
        #expect(nilLatency.timing == 75)

        // 3. Timing curve: [0.0, 2.25] -> 100; 4:15 AM (2h past 2:15 -> 56); 11:00 PM (1h before midnight -> 78)
        let lateTiming = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 30_600, efficiencyRatio: 0.94, deepSleepSeconds: 4_800, remSleepSeconds: 6_600,
            midpointLocalHours: 4.25
        )
        #expect(lateTiming.timing == 56) // 100 - 22*2.0 = 56
        let earlyTiming = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 30_600, efficiencyRatio: 0.94, deepSleepSeconds: 4_800, remSleepSeconds: 6_600,
            midpointLocalHours: 23.0
        )
        #expect(earlyTiming.timing == 78) // 100 - 22*1.0 = 78

        // 4. Calibrated floors & restfulness: 6h total -> 63, 78% eff -> 64, 45m deep -> 56, 55m REM -> 50, restfulness -> 71
        let shortRestlessNight = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 21_600, // 360m -> (360-110)/4 = 62.5 -> 63
            efficiencyRatio: 0.78,     // (0.78-0.50)/0.44 = 63.64 -> 64
            deepSleepSeconds: 2_700,   // 45m / 80m = 56.25 -> 56
            remSleepSeconds: 3_300,    // 55m / 110m = 50
            latencyMinutes: 15.0,
            midpointLocalHours: 2.0,
            wakeTransitionsPerHour: 2.5, // excess 2.0 * 7.5 = 15
            highMotionBurstRatio: 0.45   // excess 0.40 * 35 = 14 -> 100 - 29 = 71
        )
        #expect(shortRestlessNight.totalSleep == 63)
        #expect(shortRestlessNight.efficiency == 64)
        #expect(shortRestlessNight.deepSleep == 56)
        #expect(shortRestlessNight.remSleep == 50)
        #expect(shortRestlessNight.restfulness == 71)
        // Composite (35/10/10/10/10/15/10): 22.05 + 5.6 + 5.0 + 6.4 + 10.0 + 10.65 + 10.0 = 69.7 -> 70
        #expect(shortRestlessNight.compositeScore == 70)

        // Floor clamping (<= 110m total -> 0, <= 50% eff -> 0) and oversleep taper (> 600m -> 80 at 720m)
        let floorClamped = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 6_600, efficiencyRatio: 0.50, deepSleepSeconds: 0, remSleepSeconds: 0
        )
        #expect(floorClamped.totalSleep == 0)
        #expect(floorClamped.efficiency == 0)

        let oversleep = SignalProcessor.computeSleepContributors(
            totalSleepSeconds: 43_200, // 720m -> tapers down to 80
            efficiencyRatio: 0.94, deepSleepSeconds: 4_800, remSleepSeconds: 6_600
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

    @Test("DEC-030 calibrated Sleep Score fallback curves track all 5 real Gen 3 audit nights within ~3 pts MAE")
    func testCalibratedSleepContributorsFiveNightAuditMAE() {
        let nights: [(tstSec: Int, eff: Double, deepSec: Int, remSec: Int, latMin: Double, midHr: Double, wakesPerHr: Double, motionRatio: Double, fwScore: Int)] = [
            (24_060, 0.832, 5_910, 8_250, 20.0, 3.67, 2.24, 0.176, 79), // Dec 19
            (25_650, 0.838, 2_910, 6_840, 5.5,  4.27, 3.51, 0.150, 75), // Dec 20
            (23_100, 0.761, 4_350, 5_580, 16.0, 3.37, 2.18, 0.179, 72), // Dec 21
            (19_380, 0.824, 4_650, 5_730, 4.0,  3.73, 3.72, 0.171, 63), // Dec 22
            (22_320, 0.861, 5_610, 6_630, 8.0,  4.40, 1.77, 0.173, 76)  // Dec 23
        ]

        var totalAbsError = 0.0
        for night in nights {
            let contributors = SignalProcessor.computeSleepContributors(
                totalSleepSeconds: night.tstSec,
                efficiencyRatio: night.eff,
                deepSleepSeconds: night.deepSec,
                remSleepSeconds: night.remSec,
                latencyMinutes: night.latMin,
                midpointLocalHours: night.midHr,
                wakeTransitionsPerHour: night.wakesPerHr,
                highMotionBurstRatio: night.motionRatio
            )
            let absError = abs(contributors.compositeScore - night.fwScore)
            #expect(absError <= 6)
            totalAbsError += Double(absError)
        }
        let mae = totalAbsError / Double(nights.count)
        #expect(mae <= 3.5)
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

    // MARK: - v0.8 Workout HR Zones, Calories & EhrSpectralTracker Tests

    @Test("v0.8 HeartRateZone 5-zone Tanaka math, gap-clamped accumulation, and Karvonen workout active calories")
    func testWorkoutHeartRateZonesTanakaAccumulationAndCalories() {
        // 1. Tanaka Max HR (208 - 0.7 * age, clamped 13...100)
        #expect(SignalProcessor.defaultMaxHeartRate(ageYears: 30) == 187)
        #expect(SignalProcessor.defaultMaxHeartRate(ageYears: 40) == 180)
        #expect(SignalProcessor.defaultMaxHeartRate(ageYears: 10) == 199) // clamped to age 13
        #expect(SignalProcessor.defaultMaxHeartRate(ageYears: 120) == 138) // clamped to age 100

        // 2. 5-zone classification boundaries (maxHR = 200)
        #expect(SignalProcessor.classifyHeartRateZone(bpm: 119, maxHeartRate: 200) == .zone1)
        #expect(SignalProcessor.classifyHeartRateZone(bpm: 120, maxHeartRate: 200) == .zone2)
        #expect(SignalProcessor.classifyHeartRateZone(bpm: 139, maxHeartRate: 200) == .zone2)
        #expect(SignalProcessor.classifyHeartRateZone(bpm: 140, maxHeartRate: 200) == .zone3)
        #expect(SignalProcessor.classifyHeartRateZone(bpm: 159, maxHeartRate: 200) == .zone3)
        #expect(SignalProcessor.classifyHeartRateZone(bpm: 160, maxHeartRate: 200) == .zone4)
        #expect(SignalProcessor.classifyHeartRateZone(bpm: 179, maxHeartRate: 200) == .zone4)
        #expect(SignalProcessor.classifyHeartRateZone(bpm: 180, maxHeartRate: 200) == .zone5)
        #expect(HeartRateZone.zone1.shortLabel == "Z1")
        #expect(HeartRateZone.zone3.displayName == "Aerobic")
        #expect(HeartRateZone.zone5.percentRangeLabel == "90–100%")
        #expect(HeartRateZone.zone2.bpmRange(maxHeartRate: 200) == 120...139)
        #expect(HeartRateZone.zone5.bpmRange(maxHeartRate: 200) == 180...200)

        // 3. Gap-clamped zone accumulation (180s BLE dropout clamped to maxGapSeconds=30s)
        let samples: [(timestampMs: Int64, bpm: Int)] = [
            (0, 110),        // Z1 for 10s
            (10_000, 130),   // Z2 for 20s
            (30_000, 150),   // Z3 followed by 180s dropout -> clamped to 30s!
            (210_000, 170),  // Z4 for 15s
            (225_000, 185),  // Z5 for 10s
            (235_000, 185)
        ]
        let dist = SignalProcessor.accumulateHRZones(samples: samples, maxHeartRate: 200, maxGapSeconds: 30.0)
        #expect(dist.zone1Seconds == 10)
        #expect(dist.zone2Seconds == 20)
        #expect(dist.zone3Seconds == 30)
        #expect(dist.zone4Seconds == 15)
        #expect(dist.zone5Seconds == 10)
        #expect(dist.totalSeconds == 85)
        #expect(dist.seconds(for: .zone3) == 30)
        #expect(abs(dist.fraction(for: .zone3) - (30.0 / 85.0)) < 1e-6)

        // 4. Workout active calories: HR-based Karvonen %HRR vs activity MET fallback
        let hrKcal = SignalProcessor.estimateWorkoutActiveCalories(
            averageBpm: 155.0, durationSeconds: 1_800, restingHeartRate: 60.0, maxHeartRate: 190, bodyWeightKg: 70.0
        )
        #expect(hrKcal > 200.0 && hrKcal < 350.0)
        let fallbackKcal = SignalProcessor.estimateWorkoutActiveCalories(
            averageBpm: 0.0, durationSeconds: 1_800, bodyWeightKg: 70.0, activityFallbackMet: 5.0
        )
        #expect(fallbackKcal == SignalProcessor.estimateActiveCalories(met: 5.0, durationSeconds: 1_800, bodyWeightKg: 70.0))
    }

    @Test("v0.8 EhrSpectralTracker rejects ACM cadence artifacts and 2x/3x harmonics on real Gen 3 fw 2.10.4 captures")
    func testEhrSpectralTrackerMotionArtifactRejectionOnRealGen3Captures() throws {
        var tracker = EhrSpectralTracker()

        // 1. Real captured PPG trace 1 (2b4d5800): top peak 76 bpm (amp=12), harmonic 202 (amp=4)
        let ppg1 = EhrTraceEvent(sequence: 0x16, channel: .ppg, peaks: [
            EhrSpectralPeak(bpmStart: 76, bpmEnd: 76, amplitude: 12),
            EhrSpectralPeak(bpmStart: 202, bpmEnd: 202, amplitude: 4),
            EhrSpectralPeak(bpmStart: 58, bpmEnd: 58, amplitude: 3),
            EhrSpectralPeak(bpmStart: 123, bpmEnd: 123, amplitude: 1)
        ])
        let raw1 = tracker.ingest(ppg1, timestampSeconds: 100.0)
        let r1 = try #require(raw1)
        #expect(r1.bpm == 76)
        #expect(r1.confidence > 0.5)

        // 2. Real captured motion window (a54d5800 PPG + a74d5800 ACM):
        //    ACM has strong cadence at 52 bpm (amp=60); PPG has motion peak 58->55 (amp=11) vs true HR 73->70 (amp=8)
        let acm = EhrTraceEvent(sequence: 0x1C, channel: .accelerometer, peaks: [
            EhrSpectralPeak(bpmStart: 52, bpmEnd: 52, amplitude: 60),
            EhrSpectralPeak(bpmStart: 84, bpmEnd: 96, amplitude: 35),
            EhrSpectralPeak(bpmStart: 67, bpmEnd: 67, amplitude: 26),
            EhrSpectralPeak(bpmStart: 108, bpmEnd: 128, amplitude: 21)
        ])
        let ppg2 = EhrTraceEvent(sequence: 0x1A, channel: .ppg, peaks: [
            EhrSpectralPeak(bpmStart: 58, bpmEnd: 55, amplitude: 11),
            EhrSpectralPeak(bpmStart: 73, bpmEnd: 70, amplitude: 8),
            EhrSpectralPeak(bpmStart: 199, bpmEnd: 199, amplitude: 4),
            EhrSpectralPeak(bpmStart: 123, bpmEnd: 123, amplitude: 3)
        ])
        let acmOut = tracker.ingest(acm, timestampSeconds: 112.4)
        #expect(acmOut == nil)
        let raw2 = tracker.ingest(ppg2, timestampSeconds: 112.2)
        let r2 = try #require(raw2)
        #expect((70...73).contains(r2.bpm)) // stays near 73->70 (72 bpm) instead of jumping to 56 or 199!

        // 3. Cold-start check (fresh tracker with zero prior lastTrackedBpm) still rejects 58->55 ACM artifact
        var coldTracker = EhrSpectralTracker()
        _ = coldTracker.ingest(acm, timestampSeconds: 112.4)
        let rawCold = coldTracker.ingest(ppg2, timestampSeconds: 112.2)
        let coldResult = try #require(rawCold)
        #expect((70...73).contains(coldResult.bpm))

        // 4. Cold-start guard prefers plausible 45-155 bpm over >180 bpm harmonic
        var harmonicTracker = EhrSpectralTracker()
        let harmonicTrace = EhrTraceEvent(
            sequence: 0,
            channel: .ppg,
            peaks: [
                EhrSpectralPeak(bpmStart: 196, bpmEnd: 196, amplitude: 8),
                EhrSpectralPeak(bpmStart: 96, bpmEnd: 98, amplitude: 6)
            ]
        )
        let rawHarmonic = harmonicTracker.ingest(harmonicTrace, timestampSeconds: 200.0)
        let harmonicRes = try #require(rawHarmonic)
        #expect((95...99).contains(harmonicRes.bpm))

        // 5. Sudden weak harmonic spike (+100 bpm in 6s) is suppressed instead of spiking Zone 5
        let spikeTrace = EhrTraceEvent(
            sequence: 2,
            channel: .ppg,
            peaks: [
                EhrSpectralPeak(bpmStart: 196, bpmEnd: 196, amplitude: 4)
            ]
        )
        let spikeRes = harmonicTracker.ingest(spikeTrace, timestampSeconds: 206.0)
        #expect(spikeRes == nil)
        #expect((95.0...99.0).contains(try #require(harmonicTracker.lastTrackedBpm)))
    }

    @Test("v0.9 computeSpO2Summary requires >= 5 valid samples, applies dip hysteresis, and classifies all 4 non-diagnostic regularity tiers")
    func testComputeSpO2SummaryAndRegularityTiers() throws {
        // 1. Fewer than 5 valid samples -> nil (ignoring out-of-range values)
        let tooFew: [(timestampMs: Int64, spo2Percent: Double)] = [
            (0, 98), (60_000, 97), (120_000, 98), (180_000, 99), (240_000, 62), (300_000, 105)
        ]
        #expect(SignalProcessor.computeSpO2Summary(samples: tooFew, sleepDurationHours: 7.0) == nil)

        // 2. Clean night (0 dips over 7h -> .optimal)
        let cleanSamples: [(timestampMs: Int64, spo2Percent: Double)] = (0..<20).map { i in
            (Int64(i) * 60_000, (i % 3 == 0) ? 98.0 : 97.0)
        }
        let optimal = try #require(SignalProcessor.computeSpO2Summary(samples: cleanSamples, sleepDurationHours: 7.0))
        #expect(optimal.regularityTier == .optimal)
        #expect(optimal.transientDipRatePerHour == 0.0)
        #expect(optimal.lowestSpO2 == 97.0)
        #expect(optimal.highestSpO2 == 98.0)
        #expect(optimal.sampleCount == 20)

        // 3. Hysteresis test: sustained dip (98 -> 94 -> 93 -> 95 -> 97) counts as ONE distinct dip, not three!
        //    2 distinct dips over 1h -> dipRate = 2.0 -> .good (1..<3)
        let goodSamples: [(timestampMs: Int64, spo2Percent: Double)] = [
            (0, 98), (60_000, 98), (120_000, 98),
            (180_000, 94), (240_000, 93), (300_000, 95), // 1st dip sustained, still >1.5 below 98 -> still inDip
            (360_000, 97), (420_000, 98), (480_000, 98), (540_000, 98), // recovered
            (600_000, 94), (660_000, 98) // 2nd dip
        ]
        let good = try #require(SignalProcessor.computeSpO2Summary(samples: goodSamples, sleepDurationHours: 1.0))
        #expect(good.transientDipRatePerHour == 2.0)
        #expect(good.regularityTier == .good)
        #expect(good.lowestSpO2 == 93.0)

        // 4. Helper to synthesize N distinct dips over 1 hour (4 dips -> .fair, 6 dips -> .variationsNoted)
        func makeDips(_ dipCount: Int) -> [(timestampMs: Int64, spo2Percent: Double)] {
            var out: [(Int64, Double)] = []
            var ts: Int64 = 0
            for _ in 0..<4 {
                out.append((ts, 98.0))
                ts += 60_000
            }
            for _ in 0..<dipCount {
                out.append((ts, 94.0)) // drop = 4% >= 3%
                ts += 60_000
                for _ in 0..<3 {
                    out.append((ts, 98.0)) // full recovery
                    ts += 60_000
                }
            }
            return out
        }

        let fair = try #require(SignalProcessor.computeSpO2Summary(samples: makeDips(4), sleepDurationHours: 1.0))
        #expect(fair.transientDipRatePerHour == 4.0)
        #expect(fair.regularityTier == .fair)

        let variations = try #require(SignalProcessor.computeSpO2Summary(samples: makeDips(6), sleepDurationHours: 1.0))
        #expect(variations.transientDipRatePerHour == 6.0)
        #expect(variations.regularityTier == .variationsNoted)

        // 5. DEC-005 non-diagnostic wording check across all display names
        let prohibited = ["apnea", "hypoxia", "hypoxemia", "desaturation", "disorder", "diagnos", "clinical"]
        for tier in BreathingRegularityTier.allCases {
            let lower = tier.displayName.lowercased()
            for term in prohibited {
                #expect(!lower.contains(term))
            }
        }
    }

    @Test("v0.9 computeDaytimeStress enforces stillness gating, 15-min bucketing, contiguous smoothing, and all 4 non-diagnostic stress states")
    func testComputeDaytimeStressStillnessGatingSmoothingAndStates() throws {
        let bucketMs: Int64 = 900_000 // 15 min
        let baseMs: Int64 = 1_700_000_000_000 / bucketMs * bucketMs // aligned to 15-min boundary

        // 1. Excluded windows (sleep & workout), active MET minutes, and high-motion (> 0.25) samples must be rejected
        let sleepWindow = (startMs: baseMs, endMs: baseMs + bucketMs - 1)
        let workoutWindow = (startMs: baseMs + bucketMs, endMs: baseMs + 2 * bucketMs - 1)
        let activeMetMinute = baseMs + 2 * bucketMs // minute 0 of bucket 2

        let gatedSamples: [(timestampMs: Int64, heartRateBpm: Double, rmssdMs: Double, motionIntensity: Double)] = [
            (baseMs + 60_000, 52, 80, 0.02),                     // rejected: sleep window
            (baseMs + bucketMs + 60_000, 145, 18, 0.10),         // rejected: workout window
            (activeMetMinute + 15_000, 110, 25, 0.15),           // rejected: active MET >= 2.0 minute
            (baseMs + 2 * bucketMs + 120_000, 95, 30, 0.40)      // rejected: motionIntensity > 0.25
        ]
        let emptySummary = SignalProcessor.computeDaytimeStress(
            dateString: "2026-12-24",
            samples: gatedSamples,
            temperatureSamples: [],
            excludedWindowsMs: [sleepWindow, workoutWindow],
            activeMetTimestampsMs: [activeMetMinute],
            restingHeartRateBaseline: 56.0,
            hrvBaseline: 60.0,
            temperatureBaseline: 34.0
        )
        #expect(emptySummary.validBucketCount == 0)
        #expect(emptySummary.totalTrackedMinutes == 0)
        #expect(emptySummary.dominantState == nil)
        #expect(emptySummary.latestState == nil)

        // 2. Non-contiguous isolated calm buckets across all 4 physiological stress states (no cross-gap smoothing!)
        //    rhrBaseline = 56 -> daytimeHrBaseline = 64, hrvBaseline = 60, tempBaseline = 34.0
        let b0 = baseMs + 4 * bucketMs   // Restored: low HR (52), high HRV (95), warm skin (+0.4C)
        let b1 = baseMs + 6 * bucketMs   // Relaxed: calm HR (60), good HRV (70), neutral skin (0.0C)
        let b2 = baseMs + 8 * bucketMs   // Engaged: moderately elevated HR (69), slightly lower HRV (52), mild cooling (-0.1C) -> ~63.5
        let b3 = baseMs + 10 * bucketMs  // Stressed: high calm HR (88), low HRV (24), peripheral cooling (-0.7C)

        let stateSamples: [(timestampMs: Int64, heartRateBpm: Double, rmssdMs: Double, motionIntensity: Double)] = [
            (b0 + 60_000, 52, 95, 0.05),
            (b1 + 60_000, 60, 70, 0.08),
            (b2 + 60_000, 69, 52, 0.10),
            (b3 + 60_000, 88, 24, 0.05)
        ]
        let stateTemps: [(timestampMs: Int64, celsius: Double)] = [
            (b0 + 60_000, 34.4),
            (b1 + 60_000, 34.0),
            (b2 + 60_000, 33.9),
            (b3 + 60_000, 33.3)
        ]

        let statesSummary = SignalProcessor.computeDaytimeStress(
            dateString: "2026-12-24",
            samples: stateSamples,
            temperatureSamples: stateTemps,
            excludedWindowsMs: [],
            activeMetTimestampsMs: [],
            restingHeartRateBaseline: 56.0,
            hrvBaseline: 60.0,
            temperatureBaseline: 34.0
        )
        #expect(statesSummary.validBucketCount == 4)
        #expect(statesSummary.totalTrackedMinutes == 60)
        #expect(statesSummary.restoredMinutes == 15)
        #expect(statesSummary.relaxedMinutes == 15)
        #expect(statesSummary.engagedMinutes == 15)
        #expect(statesSummary.stressedMinutes == 15)
        #expect(statesSummary.buckets.map(\.state) == [.restored, .relaxed, .engaged, .stressed])
        #expect(statesSummary.latestState == .stressed)
        #expect(statesSummary.buckets[3].temperatureDeltaC == -0.7)

        // 3. Contiguous 3-bucket [0.2, 0.6, 0.2] smoothing check
        let c0 = baseMs + 20 * bucketMs
        let c1 = c0 + bucketMs
        let c2 = c0 + 2 * bucketMs
        let contiguous = SignalProcessor.computeDaytimeStress(
            dateString: "2026-12-24",
            samples: [
                (c0 + 60_000, 52, 95, 0.05), // raw ~17.5 (restored)
                (c1 + 60_000, 88, 24, 0.05), // raw ~96.5 (stressed)
                (c2 + 60_000, 52, 95, 0.05)  // raw ~17.5 (restored)
            ],
            temperatureSamples: [],
            excludedWindowsMs: [],
            activeMetTimestampsMs: [],
            restingHeartRateBaseline: 56.0,
            hrvBaseline: 60.0,
            temperatureBaseline: nil
        )
        #expect(contiguous.validBucketCount == 3)
        // Middle spike is damped by [0.2, 0.6, 0.2] neighbors vs isolated raw score (~96.5 -> ~60-66)
        #expect(contiguous.buckets[1].stressIndex < 72.0)
        #expect(contiguous.buckets[1].stressIndex > contiguous.buckets[0].stressIndex)

        // 4. DEC-005 non-diagnostic wording check across stress state labels
        let prohibited = ["anxiety", "disorder", "diagnos", "clinical", "panic", "cortisol"]
        for st in DaytimeStressState.allCases {
            let lower = st.displayName.lowercased()
            for term in prohibited {
                #expect(!lower.contains(term))
            }
        }
    }
}

