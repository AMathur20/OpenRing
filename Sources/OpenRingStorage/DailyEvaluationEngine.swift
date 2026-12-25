import Foundation
import OpenRingCore

/// Swift 6 isolated actor responsible for deterministic post-sleep physiological evaluation.
///
/// Orchestrates the end-to-end evaluation pipeline:
/// 1. Correlates nocturnal biometric samples (heart rate, rMSSD) and temperature telemetry with sleep episodes.
/// 2. Calculates Sleep Score (0-100) based on duration, efficiency, deep, and REM sleep (DEC-016).
/// 3. Computes 14-day rolling Exponential Moving Average (EMA) baselines for RHR, HRV, and skin temperature.
/// 4. Evaluates daily Readiness Score (0-100) using multi-factor physiological penalty models.
/// 5. Assigns scores to the morning wake-up date (DEC-016) while guarding primary night sleep against daytime naps
///    and preserving only the same date's AI coaching synthesis.
public actor DailyEvaluationEngine {

    // MARK: - Dependencies

    public let database: DatabaseService

    /// Minimum duration (3 hours) distinguishing primary nocturnal sleep from a daytime nap when evaluating a date.
    public static let minimumPrimarySleepSeconds: Int = 3 * 3600

    // MARK: - Initialization

    public init(database: DatabaseService) {
        self.database = database
    }

    // MARK: - Evaluation Pipeline

    /// Evaluates a specific sleep episode, updating its correlated biometrics in `sleep_episodes` and
    /// persisting a `DailyEvaluationRecord` if the episode qualifies as primary sleep (`>= minimumPrimarySleepSeconds`).
    /// For shorter daytime naps (`< minimumPrimarySleepSeconds`), the nap record is still updated in `sleep_episodes`,
    /// but `daily_evaluations` and 14-day EMA baselines are left untouched (returning `existingToday` or `nil`).
    @discardableResult
    public func evaluateSleepSession(
        _ episode: SleepEpisodeRecord,
        timeZone: TimeZone = .current
    ) async throws -> (evaluation: DailyEvaluationRecord?, updatedEpisode: SleepEpisodeRecord) {
        // 1. Determine wake-up evaluation date (DEC-016) and load prior/same-day evaluation context
        let evalDate = Self.calculateWakeDate(forEndTimeMs: episode.endTime, timeZone: timeZone)
        let priorEvaluation = try await database.fetchLatestDailyEvaluation(before: evalDate)
        let existingToday = try await database.fetchDailyEvaluation(for: evalDate)

        // 2. Fetch biometrics and temperatures during the sleep episode window.
        //    Isolate nocturnal HRV/period biometrics from daytime/green-PPG 0x80 (`ibi_0x80`) rows (DEC-030)
        //    so stray 0x80 artifacts cannot drag lowestHR down or dilute nocturnal high-motion ratios.
        let biometrics = try await database.fetchBiometrics(from: episode.startTime, to: episode.endTime)
        let hrvSamples = biometrics.filter { $0.source != "ibi_0x80" }
        let nocturnalBiometrics = !hrvSamples.isEmpty ? hrvSamples : biometrics
        let temps = try await database.fetchTemperature(from: episode.startTime, to: episode.endTime)
        let spo2Samples = try await database.fetchSpO2Samples(from: episode.startTime, to: episode.endTime)
        let spo2Summary = SignalProcessor.computeSpO2Summary(
            samples: spo2Samples.map { (timestampMs: $0.timestamp, spo2Percent: $0.spo2Percent) },
            sleepDurationHours: Double(max(1, episode.durationSeconds)) / 3600.0
        )
        let resolvedAvgSpO2 = spo2Summary?.averageSpO2 ?? episode.averageSpO2
        let resolvedLowSpO2 = spo2Summary?.lowestSpO2 ?? episode.lowestSpO2
        let resolvedSpO2Count = spo2Summary?.sampleCount ?? episode.spo2SampleCount
        let resolvedRegularityTier = spo2Summary?.regularityTier ?? episode.breathingRegularityTier

        // 3. Aggregate stillness-gated nocturnal physiological markers (excludes high-motion awake spikes when calm samples exist)
        var lowestHr = episode.lowestHeartRate
        var avgHr = episode.averageHeartRate
        var avgRmssd = episode.averageRmssd

        if !nocturnalBiometrics.isEmpty {
            let vitals = SignalProcessor.aggregateNocturnalVitals(
                samples: nocturnalBiometrics.map {
                    (heartRateBpm: $0.heartRateBpm, rmssdMs: $0.rmssdMs, motionIntensity: $0.motionIntensity)
                }
            )
            if let low = vitals.lowestHr { lowestHr = low }
            if let meanHr = vitals.averageHr { avgHr = meanHr }
            if let meanRmssd = vitals.averageRmssd { avgRmssd = meanRmssd }
        }

        // Compute nocturnal skin temperature deviation against rolling 14-day EMA baseline.
        // When no raw temperatures are present in the sleep window, carry forward priorTempBaseline unchanged.
        let priorTempBaseline = priorEvaluation?.temperatureBaseline
        let validRawTemps = temps.map(\.rawCelsius).filter { $0 > 0 }
        let updatedTempBaseline: Double?
        var tempDev = episode.temperatureDeviation

        if !validRawTemps.isEmpty {
            let meanTemp = validRawTemps.reduce(0.0, +) / Double(validRawTemps.count)
            let referenceBaseline = priorTempBaseline ?? meanTemp
            tempDev = round((meanTemp - referenceBaseline) * 100.0) / 100.0
            updatedTempBaseline = SignalProcessor.updateExponentialMovingAverage(
                currentBaseline: priorTempBaseline,
                newDailyValue: meanTemp,
                windowDays: 14.0
            )
        } else if !temps.isEmpty {
            let meanOffset = temps.map(\.baselineOffsetCelsius).reduce(0.0, +) / Double(temps.count)
            tempDev = round(meanOffset * 100.0) / 100.0
            updatedTempBaseline = priorTempBaseline
        } else {
            updatedTempBaseline = priorTempBaseline
        }

        // 4. Update the sleep episode with correlated biometrics (preserving hardware stages, resp rate & DEC-030 firmware fields)
        let updatedEpisode = SleepEpisodeRecord(
            sessionId: episode.sessionId,
            startTime: episode.startTime,
            endTime: episode.endTime,
            durationSeconds: episode.durationSeconds,
            efficiencyRatio: episode.efficiencyRatio,
            deepSleepSeconds: episode.deepSleepSeconds,
            remSleepSeconds: episode.remSleepSeconds,
            lightSleepSeconds: episode.lightSleepSeconds,
            awakeSeconds: episode.awakeSeconds,
            lowestHeartRate: lowestHr,
            averageHeartRate: avgHr,
            averageRmssd: avgRmssd,
            temperatureDeviation: tempDev,
            sleepStages: episode.sleepStages,
            averageRespiratoryRate: episode.averageRespiratoryRate,
            firmwareSleepScore: episode.firmwareSleepScore,
            firmwareContributors: episode.firmwareContributors,
            rawWakeTransitionsPerHour: episode.rawWakeTransitionsPerHour,
            rawLatencyMinutes: episode.rawLatencyMinutes,
            rawHighMotionBurstRatio: episode.rawHighMotionBurstRatio,
            averageSpO2: resolvedAvgSpO2,
            lowestSpO2: resolvedLowSpO2,
            spo2SampleCount: resolvedSpO2Count,
            breathingRegularityTier: resolvedRegularityTier
        )
        try await database.saveSleepEpisode(updatedEpisode)

        // 5a. Enforce minimum primary sleep duration (3 hours) so short daytime naps never create
        //     a daily evaluation or pollute 14-day RHR/HRV/temperature EMA baselines.
        if updatedEpisode.durationSeconds < Self.minimumPrimarySleepSeconds {
            return (existingToday, updatedEpisode)
        }

        // 5b. Guard primary daily evaluation against shorter secondary episodes on the same calendar date
        if let existingToday = existingToday,
           let primaryForDate = try await database.fetchSleepEpisode(forDate: evalDate, timeZone: timeZone),
           primaryForDate.sessionId != updatedEpisode.sessionId,
           primaryForDate.durationSeconds > updatedEpisode.durationSeconds {
            return (existingToday, updatedEpisode)
        }

        // 6. Compute DEC-030 / DEC-024 7-factor Sleep Score v2 contributors
        //    Prefer verified Gen 3 firmware 0x58 contributors + 0x4C Sleep Score when present;
        //    otherwise compute calibrated DEC-030 fallback using pre-downsampled 30s latency/wake/motion metrics.
        let asleepFromStages = updatedEpisode.deepSleepSeconds + updatedEpisode.remSleepSeconds + updatedEpisode.lightSleepSeconds
        let totalSleepSeconds = asleepFromStages > 0
            ? asleepFromStages
            : max(0, updatedEpisode.durationSeconds - updatedEpisode.awakeSeconds)

        let sleepContributors: SleepContributors
        let sleepScore: Int
        if let fwContributors = updatedEpisode.firmwareContributors {
            sleepContributors = fwContributors
            sleepScore = (updatedEpisode.firmwareSleepScore.flatMap { $0 > 0 ? $0 : nil }) ?? fwContributors.compositeScore
        } else {
            let latencyMinutes: Double?
            let wakeTransitionsPerHour: Double
            if let stages = updatedEpisode.sleepStages, !stages.isEmpty {
                latencyMinutes = updatedEpisode.rawLatencyMinutes
                    ?? SignalProcessor.computeSleepLatencyMinutes(stages: stages, epochSeconds: 300.0)
                wakeTransitionsPerHour = updatedEpisode.rawWakeTransitionsPerHour
                    ?? SignalProcessor.computeWakeTransitionsPerHour(
                        stages: stages,
                        totalSleepSeconds: Double(totalSleepSeconds)
                    )
            } else {
                latencyMinutes = updatedEpisode.rawLatencyMinutes
                wakeTransitionsPerHour = updatedEpisode.rawWakeTransitionsPerHour ?? 0.0
            }

            let midpointLocalHours = SignalProcessor.computeLocalMidpointHours(
                startMs: updatedEpisode.startTime,
                endMs: updatedEpisode.endTime,
                timeZone: timeZone
            )

            let highMotionBurstRatio: Double
            if let rawMotionRatio = updatedEpisode.rawHighMotionBurstRatio {
                highMotionBurstRatio = rawMotionRatio
            } else if !nocturnalBiometrics.isEmpty {
                let highMotionCount = nocturnalBiometrics.filter { $0.motionIntensity > 0.30 }.count
                highMotionBurstRatio = Double(highMotionCount) / Double(nocturnalBiometrics.count)
            } else {
                highMotionBurstRatio = 0.0
            }

            sleepContributors = SignalProcessor.computeSleepContributors(
                totalSleepSeconds: totalSleepSeconds,
                efficiencyRatio: updatedEpisode.efficiencyRatio,
                deepSleepSeconds: updatedEpisode.deepSleepSeconds,
                remSleepSeconds: updatedEpisode.remSleepSeconds,
                latencyMinutes: latencyMinutes,
                midpointLocalHours: midpointLocalHours,
                wakeTransitionsPerHour: wakeTransitionsPerHour,
                highMotionBurstRatio: highMotionBurstRatio
            )
            sleepScore = sleepContributors.compositeScore
        }

        // 7. Compute Recovery Index (6-Hour Rule) from timestamped nocturnal heart rates
        let nocturnalHeartRates: [(timestampMs: Int64, bpm: Double)] = nocturnalBiometrics.compactMap { sample in
            guard sample.heartRateBpm > 0 else { return nil }
            return (timestampMs: sample.timestamp, bpm: sample.heartRateBpm)
        }
        let recoveryIndexHours = SignalProcessor.computeRecoveryIndexHours(
            nocturnalHeartRates: nocturnalHeartRates,
            sleepStartMs: updatedEpisode.startTime,
            sleepEndMs: updatedEpisode.endTime
        )

        // 8. Update dual-window 14-day & 60-day EMA baselines from prior evaluation only when actual nocturnal vitals exist.
        //    When biometrics are absent, carry forward priorEvaluation baselines unchanged (falling back
        //    to 60.0 bpm / 45.0 ms only when no prior baseline exists).
        let hasHr = (lowestHr > 0 || avgHr > 0)
        let nightlyRhr: Double
        let updatedRhrBaseline14d: Double
        let updatedRhrBaseline60d: Double?
        let priorRhr60d = priorEvaluation?.rhrBaseline60d ?? priorEvaluation?.rhrBaseline
        if hasHr {
            nightlyRhr = (lowestHr > 0) ? Double(lowestHr) : avgHr
            updatedRhrBaseline14d = SignalProcessor.updateExponentialMovingAverage(
                currentBaseline: priorEvaluation?.rhrBaseline,
                newDailyValue: nightlyRhr,
                windowDays: 14.0
            )
            updatedRhrBaseline60d = SignalProcessor.updateEMA60d(
                current: nightlyRhr,
                previous: priorRhr60d
            )
        } else {
            nightlyRhr = priorEvaluation?.rhrBaseline ?? 60.0
            updatedRhrBaseline14d = priorEvaluation?.rhrBaseline ?? 60.0
            updatedRhrBaseline60d = priorRhr60d
        }

        let hasHrv = (avgRmssd > 0)
        let nightlyHrv: Double
        let updatedHrvBaseline14d: Double
        let updatedHrvBaseline60d: Double?
        let priorHrv60d = priorEvaluation?.hrvBaseline60d ?? priorEvaluation?.hrvBaseline
        if hasHrv {
            nightlyHrv = avgRmssd
            updatedHrvBaseline14d = SignalProcessor.updateExponentialMovingAverage(
                currentBaseline: priorEvaluation?.hrvBaseline,
                newDailyValue: nightlyHrv,
                windowDays: 14.0
            )
            updatedHrvBaseline60d = SignalProcessor.updateEMA60d(
                current: nightlyHrv,
                previous: priorHrv60d
            )
        } else {
            nightlyHrv = priorEvaluation?.hrvBaseline ?? 45.0
            updatedHrvBaseline14d = priorEvaluation?.hrvBaseline ?? 45.0
            updatedHrvBaseline60d = priorHrv60d
        }

        let nightlySleepMinutes = Double(totalSleepSeconds) / 60.0
        let priorSleep14d = priorEvaluation?.sleepDurationBaseline14d
        let priorSleep60d = priorEvaluation?.sleepDurationBaseline60d ?? priorEvaluation?.sleepDurationBaseline14d
        let updatedSleepDurationBaseline14d = SignalProcessor.updateExponentialMovingAverage(
            currentBaseline: priorSleep14d,
            newDailyValue: nightlySleepMinutes,
            windowDays: 14.0
        )
        let updatedSleepDurationBaseline60d = SignalProcessor.updateEMA60d(
            current: nightlySleepMinutes,
            previous: priorSleep60d
        )

        // 8b. Update 14-day nocturnal respiratory rate EMA baseline when valid 0x6A breath rate is present (8.0...28.0 brpm)
        let priorRespBaseline = priorEvaluation?.respiratoryRateBaseline
        let nightlyRespRate: Double?
        let updatedRespBaseline: Double?
        if let resp = updatedEpisode.averageRespiratoryRate, (8.0...28.0).contains(resp) {
            nightlyRespRate = round(resp * 100.0) / 100.0
            updatedRespBaseline = SignalProcessor.updateExponentialMovingAverage(
                currentBaseline: priorRespBaseline,
                newDailyValue: resp,
                windowDays: 14.0
            )
        } else {
            nightlyRespRate = nil
            updatedRespBaseline = priorRespBaseline
        }

        // 9. Compute DEC-024 3-pillar Readiness Score v2 contributors
        let baselineRhr = priorEvaluation?.rhrBaseline ?? nightlyRhr
        let baselineHrv14d = priorEvaluation?.hrvBaseline ?? nightlyHrv
        let baselineHrv60d = priorHrv60d ?? baselineHrv14d
        let sleepBalance60d = priorSleep60d ?? updatedSleepDurationBaseline60d
        let baselineRespRate = priorRespBaseline ?? nightlyRespRate

        let readinessContributors = SignalProcessor.computeReadinessContributors(
            nightlyRhr: nightlyRhr,
            rhrBaseline: baselineRhr,
            nightlyHrv: nightlyHrv,
            hrvBaseline14d: baselineHrv14d,
            hrvBaseline60d: baselineHrv60d,
            recoveryIndexHours: recoveryIndexHours,
            previousNightSleepScore: sleepScore,
            sleepDurationBaseline14dMinutes: updatedSleepDurationBaseline14d,
            sleepDurationBaseline60dMinutes: sleepBalance60d,
            temperatureDeviationCelsius: tempDev,
            nightlyRespiratoryRate: nightlyRespRate,
            respiratoryRateBaseline: baselineRespRate
        )
        let readinessScore = readinessContributors.compositeScore

        // 10. Persist Daily Evaluation Record — preserve ONLY today's existing AI synthesis (never prior day's!)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let evaluation = DailyEvaluationRecord(
            evaluationDate: evalDate,
            readinessScore: readinessScore,
            sleepScore: sleepScore,
            rhrBaseline: updatedRhrBaseline14d,
            hrvBaseline: updatedHrvBaseline14d,
            temperatureBaseline: updatedTempBaseline,
            rhrBaseline60d: updatedRhrBaseline60d,
            hrvBaseline60d: updatedHrvBaseline60d,
            sleepDurationBaseline14d: updatedSleepDurationBaseline14d,
            sleepDurationBaseline60d: updatedSleepDurationBaseline60d,
            recoveryIndexHours: recoveryIndexHours,
            sleepContributors: sleepContributors,
            readinessContributors: readinessContributors,
            nocturnalRespiratoryRate: nightlyRespRate,
            respiratoryRateBaseline: updatedRespBaseline,
            aiSynthesisMarkdown: existingToday?.aiSynthesisMarkdown,
            aiModelTag: existingToday?.aiModelTag,
            aiSynthesisGeneratedAt: existingToday?.aiSynthesisGeneratedAt,
            aiSynthesisSource: existingToday?.aiSynthesisSource,
            overnightSpO2Average: updatedEpisode.averageSpO2,
            breathingRegularityTier: updatedEpisode.breathingRegularityTier,
            generatedAt: nowMs
        )
        try await database.saveDailyEvaluation(evaluation)

        return (evaluation, updatedEpisode)
    }

    /// Evaluates the most recent sleep episode in the database.
    @discardableResult
    public func evaluateLatestSession(timeZone: TimeZone = .current) async throws -> DailyEvaluationRecord? {
        guard let latestEpisode = try await database.fetchLatestSleepEpisode() else {
            return nil
        }
        let (eval, _) = try await evaluateSleepSession(latestEpisode, timeZone: timeZone)
        return eval
    }

    /// Recomputes `DailyEvaluationRecord`s and cascading 14-day RHR/HRV/temperature EMA baselines chronologically
    /// from `startDate` (`'YYYY-MM-DD'`) onward across all primary sleep episodes (`>= minimumPrimarySleepSeconds`).
    /// Preserves each day's existing `aiSynthesisMarkdown` and `aiModelTag`.
    @discardableResult
    public func recomputeEvaluations(
        from startDate: String,
        timeZone: TimeZone = .current
    ) async throws -> [DailyEvaluationRecord] {
        let allEpisodes = try await database.fetchAllSleepEpisodes()
        let primaryEpisodes = allEpisodes.filter { $0.durationSeconds >= Self.minimumPrimarySleepSeconds }

        // Select the single longest primary sleep episode per wake-up calendar date >= startDate
        var primaryByDate: [String: SleepEpisodeRecord] = [:]
        for episode in primaryEpisodes {
            let evalDate = Self.calculateWakeDate(forEndTimeMs: episode.endTime, timeZone: timeZone)
            guard evalDate >= startDate else { continue }
            if let existing = primaryByDate[evalDate] {
                if episode.durationSeconds > existing.durationSeconds ||
                    (episode.durationSeconds == existing.durationSeconds && episode.endTime > existing.endTime) {
                    primaryByDate[evalDate] = episode
                }
            } else {
                primaryByDate[evalDate] = episode
            }
        }

        let sortedDates = primaryByDate.keys.sorted()
        var recomputed: [DailyEvaluationRecord] = []
        recomputed.reserveCapacity(sortedDates.count)

        for date in sortedDates {
            guard let episode = primaryByDate[date] else { continue }
            let (eval, _) = try await evaluateSleepSession(episode, timeZone: timeZone)
            if let eval = eval {
                recomputed.append(eval)
            }
        }

        return recomputed
    }

    /// Derives the evaluation calendar date ('YYYY-MM-DD') for a sleep session's end time (DEC-016).
    public static func calculateWakeDate(forEndTimeMs endTimeMs: Int64, timeZone: TimeZone = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(endTimeMs) / 1000.0)
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
