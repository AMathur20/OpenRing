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
}

