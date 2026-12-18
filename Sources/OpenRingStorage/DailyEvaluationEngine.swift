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

        // 2. Fetch biometrics and temperatures during the sleep episode window
        let biometrics = try await database.fetchBiometrics(from: episode.startTime, to: episode.endTime)
        let temps = try await database.fetchTemperature(from: episode.startTime, to: episode.endTime)

        // 3. Aggregate nocturnal physiological markers
        var lowestHr = episode.lowestHeartRate
        var avgHr = episode.averageHeartRate
        var avgRmssd = episode.averageRmssd

        if !biometrics.isEmpty {
            let validHr = biometrics.map(\.heartRateBpm).filter { $0 > 0 }
            if !validHr.isEmpty {
                lowestHr = Int(validHr.min() ?? Double(lowestHr))
                avgHr = validHr.reduce(0.0, +) / Double(validHr.count)
            }
            let validRmssd = biometrics.map(\.rmssdMs).filter { $0 > 0 }
            if !validRmssd.isEmpty {
                avgRmssd = validRmssd.reduce(0.0, +) / Double(validRmssd.count)
            }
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

        // 4. Update the sleep episode with correlated biometrics (preserving hardware sleepStages)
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
            sleepStages: episode.sleepStages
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

        // 6. Compute Sleep Score (0 - 100)
        let sleepScore = SignalProcessor.computeSleepScore(
            durationSeconds: updatedEpisode.durationSeconds,
            efficiencyRatio: updatedEpisode.efficiencyRatio,
            deepSleepSeconds: updatedEpisode.deepSleepSeconds,
            remSleepSeconds: updatedEpisode.remSleepSeconds
        )

        // 7. Update 14-day EMA baselines from prior evaluation only when actual nocturnal vitals exist.
        //    When biometrics are absent, carry forward priorEvaluation baselines unchanged (falling back
        //    to 60.0 bpm / 45.0 ms only when no prior baseline exists).
        let hasHr = (lowestHr > 0 || avgHr > 0)
        let nightlyRhr: Double
        let updatedRhrBaseline: Double
        if hasHr {
            nightlyRhr = (lowestHr > 0) ? Double(lowestHr) : avgHr
            updatedRhrBaseline = SignalProcessor.updateExponentialMovingAverage(
                currentBaseline: priorEvaluation?.rhrBaseline,
                newDailyValue: nightlyRhr,
                windowDays: 14.0
            )
        } else {
            nightlyRhr = priorEvaluation?.rhrBaseline ?? 60.0
            updatedRhrBaseline = priorEvaluation?.rhrBaseline ?? 60.0
        }

        let hasHrv = (avgRmssd > 0)
        let nightlyHrv: Double
        let updatedHrvBaseline: Double
        if hasHrv {
            nightlyHrv = avgRmssd
            updatedHrvBaseline = SignalProcessor.updateExponentialMovingAverage(
                currentBaseline: priorEvaluation?.hrvBaseline,
                newDailyValue: nightlyHrv,
                windowDays: 14.0
            )
        } else {
            nightlyHrv = priorEvaluation?.hrvBaseline ?? 45.0
            updatedHrvBaseline = priorEvaluation?.hrvBaseline ?? 45.0
        }

        // 8. Compute Readiness Score (0 - 100)
        let baselineRhr = priorEvaluation?.rhrBaseline ?? nightlyRhr
        let baselineHrv = priorEvaluation?.hrvBaseline ?? nightlyHrv

        let readinessScore = SignalProcessor.computeReadinessScore(
            nightlyRhr: nightlyRhr,
            baselineRhr: baselineRhr,
            nightlyHrv: nightlyHrv,
            baselineHrv: baselineHrv,
            temperatureDeviationCelsius: tempDev,
            sleepEfficiencyPercent: updatedEpisode.efficiencyRatio * 100.0
        )

        // 9. Persist Daily Evaluation Record — preserve ONLY today's existing AI synthesis (never prior day's!)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let evaluation = DailyEvaluationRecord(
            evaluationDate: evalDate,
            readinessScore: readinessScore,
            sleepScore: sleepScore,
            rhrBaseline: updatedRhrBaseline,
            hrvBaseline: updatedHrvBaseline,
            temperatureBaseline: updatedTempBaseline,
            aiSynthesisMarkdown: existingToday?.aiSynthesisMarkdown,
            aiModelTag: existingToday?.aiModelTag,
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
