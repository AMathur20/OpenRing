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
}

