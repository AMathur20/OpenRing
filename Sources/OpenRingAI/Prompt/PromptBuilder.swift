import Foundation
import OpenRingCore
import OpenRingStorage

/// Prompt template format supported by `PromptBuilder`.
public enum PromptFormat: String, Sendable, Codable, Equatable {
    /// Qwen3 ChatML instruct format with `/no_think` soft switch and pre-closed empty `<think>` block
    /// for low-latency on-device generation.
    case qwen3NoThink
    /// Legacy Llama-3.2 instruct special-token format.
    case llama3
}

/// Deterministic prompt builder formatting physiological biometric tables into ChatML (Qwen3) or Llama-3.2 instruct templates.
/// Strictly enforces FDA SaMD and App Store Guideline 1.4.1 non-diagnostic functional wellness boundaries.
public enum PromptBuilder {
    
    // MARK: - Special Tokens (Qwen3 ChatML Format)
    
    public static let imStartToken = "<|im_start|>"
    public static let imEndToken = "<|im_end|>"
    public static let thinkOpenToken = "<think>"
    public static let thinkCloseToken = "</think>"
    
    // MARK: - Special Tokens (Llama-3.2 Instruct Format)
    
    public static let bosToken = "<|begin_of_text|>"
    public static let startHeaderToken = "<|start_header_id|>"
    public static let endHeaderToken = "<|end_header_id|>"
    public static let eotToken = "<|eot_id|>"
    
    // MARK: - System Prompt
    
    public static let systemPrompt: String = """
    You are the OpenRing Local Engine, an offline physiological analysis system.
    You specialize in sports science, autonomic nervous system balance, and sleep hygiene.
    Synthesize the user's daily metrics objectively without diagnostic claims or clinical hedging.
    Reference targets: Sleep >=7h, Efficiency >=85%, Deep >=90m, REM >=90m, Recovery Index >=6.0h, Scores >=85/100.
    Structure your analysis into three concise sections separated by blank lines, placing each bold heading on its own line:
    1. Autonomic Load — start with **Autonomic Load** on its own line, then interpret resting heart rate and HRV relative to baseline.
    2. Sleep Architecture — start with **Sleep Architecture** on its own line, then assess deep, REM, and total duration against recovery needs.
    3. Actionable Recovery Protocol — start with **Actionable Recovery Protocol** on its own line, then provide recommendations for training pacing and rest, factoring in recent daily activity load when provided.
    Separate each section with a blank line (two newlines) and keep the total output under 140 words.
    """

    /// Deterministic static prompt prefix shared across all daily recovery syntheses for the given format.
    /// Pre-evaluated into the on-device Metal KV cache during morning launch preload so the static system
    /// instructions and target definitions do not need to be re-prefilled when the user taps Synthesize.
    public static func systemPromptPrefix(format: PromptFormat = .qwen3NoThink) -> String {
        switch format {
        case .qwen3NoThink:
            return """
            \(imStartToken)system
            \(systemPrompt)\(imEndToken)
            \(imStartToken)user
            Computed Biometric Status:

            """
        case .llama3:
            return """
            \(bosToken)\(startHeaderToken)system\(endHeaderToken)
            \(systemPrompt)\(eotToken)
            \(startHeaderToken)user\(endHeaderToken)
            Computed Biometric Status:

            """
        }
    }

    // MARK: - Prompt Assembly
    
    /// Constructs the full instruct prompt template with special tokens and biometric markdown status table.
    /// Defaults to `.qwen3NoThink` (Qwen3 ChatML with `/no_think` and pre-closed `<think>\n\n</think>`).
    /// When `priorEvaluation` is provided, nightly RHR and HRV deltas are evaluated against the uncontaminated
    /// pre-night 14-day EMA baselines from `priorEvaluation` rather than the post-night updated `evaluation`.
    public static func buildPrompt(
        evaluation: DailyEvaluationRecord,
        episode: SleepEpisodeRecord?,
        priorEvaluation: DailyEvaluationRecord? = nil,
        priorDayActivity: DailyActivitySummary? = nil,
        todayActivity: DailyActivitySummary? = nil,
        priorDayWorkouts: [WorkoutSessionRecord] = [],
        todayWorkouts: [WorkoutSessionRecord] = [],
        priorDayStress: DaytimeStressSummary? = nil,
        useMetricDistance: Bool = false,
        format: PromptFormat = .qwen3NoThink
    ) -> String {
        let table = buildBiometricStatusTable(
            evaluation: evaluation,
            episode: episode,
            priorEvaluation: priorEvaluation,
            priorDayActivity: priorDayActivity,
            todayActivity: todayActivity,
            priorDayWorkouts: priorDayWorkouts,
            todayWorkouts: todayWorkouts,
            priorDayStress: priorDayStress,
            useMetricDistance: useMetricDistance
        )
        
        switch format {
        case .qwen3NoThink:
            return """
            \(imStartToken)system
            \(systemPrompt)\(imEndToken)
            \(imStartToken)user
            Computed Biometric Status:
            \(table)

            Generate recovery synthesis. /no_think\(imEndToken)
            \(imStartToken)assistant
            \(thinkOpenToken)

            \(thinkCloseToken)

            """
        case .llama3:
            return """
            \(bosToken)\(startHeaderToken)system\(endHeaderToken)
            \(systemPrompt)\(eotToken)
            \(startHeaderToken)user\(endHeaderToken)
            Computed Biometric Status:
            \(table)
            
            Generate recovery synthesis.\(eotToken)
            \(startHeaderToken)assistant\(endHeaderToken)
            
            """
        }
    }
    
    /// Builds a compact, token-efficient biometric status summary comparing nightly vitals against 14-day baselines.
    /// Static target definitions live in `systemPrompt` (KV-cached during launch preload) so only concise daily
    /// numbers and deltas need prefill when synthesizing.
    /// When `priorEvaluation` is non-nil, uses `priorEvaluation.rhrBaseline` and `priorEvaluation.hrvBaseline`
    /// (the uncontaminated pre-night rolling EMA baselines) to align with `DailyEvaluationEngine` scoring.
    public static func buildBiometricStatusTable(
        evaluation: DailyEvaluationRecord,
        episode: SleepEpisodeRecord?,
        priorEvaluation: DailyEvaluationRecord? = nil,
        priorDayActivity: DailyActivitySummary? = nil,
        todayActivity: DailyActivitySummary? = nil,
        priorDayWorkouts: [WorkoutSessionRecord] = [],
        todayWorkouts: [WorkoutSessionRecord] = [],
        priorDayStress: DaytimeStressSummary? = nil,
        useMetricDistance: Bool = false
    ) -> String {
        let baselineSource = priorEvaluation ?? evaluation
        let rhrBase = Int(round(baselineSource.rhrBaseline))
        let hrvBase = max(1.0, baselineSource.hrvBaseline)
        let hrvBaseInt = Int(round(hrvBase))

        var lines: [String] = []
        lines.reserveCapacity(10)

        // 1. Resting Heart Rate
        if let episode, episode.lowestHeartRate > 0 {
            let rhrNight = episode.lowestHeartRate
            let rhrDelta = rhrNight - rhrBase
            let rhrStatus = rhrDelta > 0 ? "Elevated +\(rhrDelta)" : (rhrDelta < 0 ? "Favorable \(rhrDelta)" : "Nominal 0")
            lines.append("RHR: \(rhrNight) bpm (base \(rhrBase), \(rhrStatus))")
        } else {
            lines.append("RHR: N/A (base \(rhrBase), Unavailable)")
        }

        // 2. Overnight HRV (rMSSD)
        if let episode, episode.averageRmssd > 0 {
            let hrvNight = episode.averageRmssd
            let hrvPctDelta = ((hrvNight - hrvBase) / hrvBase) * 100.0
            let hrvStatus: String
            if hrvPctDelta <= -15.0 {
                hrvStatus = String(format: "Suppressed %.1f%%", hrvPctDelta)
            } else if hrvPctDelta >= 15.0 {
                hrvStatus = String(format: "Elevated +%.1f%%", hrvPctDelta)
            } else if hrvPctDelta >= 0 {
                hrvStatus = String(format: "Balanced +%.1f%%", hrvPctDelta)
            } else {
                hrvStatus = String(format: "Balanced %.1f%%", hrvPctDelta)
            }
            lines.append("HRV: \(Int(round(hrvNight))) ms (base \(hrvBaseInt), \(hrvStatus))")
        } else {
            lines.append("HRV: N/A (base \(hrvBaseInt), Unavailable)")
        }

        // 3. Sleep Architecture & Thermal Deviation
        if let episode {
            let durationSec = episode.durationSeconds
            let durHours = durationSec / 3600
            let durMins = (durationSec % 3600) / 60
            let durDeltaMin = (durationSec - 25200) / 60
            let durStatus = durDeltaMin >= 0 ? "Optimal +\(durDeltaMin)m" : "Deficit \(durDeltaMin)m"

            let effPct = episode.efficiencyRatio * 100.0
            let effDeltaPct = effPct - 85.0
            let effStatus = effDeltaPct >= 0
                ? String(format: "Optimal +%.1f%%", effDeltaPct)
                : String(format: "Low %.1f%%", effDeltaPct)

            let deepMin = episode.deepSleepSeconds / 60
            let deepDeltaMin = deepMin - 90
            let deepStatus = deepDeltaMin >= 0 ? "Optimal +\(deepDeltaMin)m" : "Low \(deepDeltaMin)m"

            let remMin = episode.remSleepSeconds / 60
            let remDeltaMin = remMin - 90
            let remStatus = remDeltaMin >= 0 ? "Optimal +\(remDeltaMin)m" : "Low \(remDeltaMin)m"

            lines.append(
                String(
                    format: "Sleep: %dh %dm (%@), Efficiency %.1f%% (%@), Deep %dm (%@), REM %dm (%@)",
                    durHours, durMins, durStatus,
                    effPct, effStatus,
                    deepMin, deepStatus,
                    remMin, remStatus
                )
            )

            let tempDev = episode.temperatureDeviation
            let tempValueStr = tempDev > 0 ? String(format: "+%.2f C", tempDev) : String(format: "%.2f C", tempDev)
            let tempStatusStr = tempDev >= 0.50 ? "Elevated (Strain)" : (tempDev <= -0.50 ? "Suppressed" : "Nominal")
            lines.append("Temp: \(tempValueStr) (\(tempStatusStr))")
        } else {
            lines.append("Sleep: N/A (No sleep episode synced), Efficiency N/A, Deep N/A, REM N/A")
            lines.append("Temp: N/A (Unavailable)")
        }

        // 4. Composite Scores
        let readinessTier: String
        switch evaluation.readinessScore {
        case 85...100: readinessTier = "Optimal Recovery"
        case 70...84: readinessTier = "Good Recovery"
        case 55...69: readinessTier = "Moderate Recovery"
        default: readinessTier = "Critical Recovery"
        }

        let sleepTier: String
        switch evaluation.sleepScore {
        case 85...100: sleepTier = "Optimal Rest"
        case 70...84: sleepTier = "Good Rest"
        default: sleepTier = "Fragmented Rest"
        }

        lines.append("Scores: Readiness \(evaluation.readinessScore) (\(readinessTier)), Sleep \(evaluation.sleepScore) (\(sleepTier))")

        // 5. Optional Sleep Quality Details (Recovery Index, Latency, Restfulness)
        var qualityParts: [String] = []
        if let recoveryHours = evaluation.recoveryIndexHours {
            let recoveryStatus = recoveryHours >= 6.0 ? "Optimal" : (recoveryHours >= 3.0 ? "Moderate" : "Late HR Dip")
            qualityParts.append(String(format: "Recovery Index %.1fh (%@)", recoveryHours, recoveryStatus))
        }
        if let sleepContrib = evaluation.sleepContributors {
            let latencyStatus = sleepContrib.latency >= 85 ? "Optimal" : (sleepContrib.latency >= 70 ? "Good" : "Suboptimal")
            let restfulnessStatus = sleepContrib.restfulness >= 85 ? "Calm" : (sleepContrib.restfulness >= 70 ? "Moderate" : "Restless")
            qualityParts.append("Latency \(sleepContrib.latency) (\(latencyStatus))")
            qualityParts.append("Restfulness \(sleepContrib.restfulness) (\(restfulnessStatus))")
        }
        if !qualityParts.isEmpty {
            lines.append("Quality: \(qualityParts.joined(separator: ", "))")
        }

        // 6. Optional Nocturnal Respiratory Rate
        if let nightlyResp = evaluation.nocturnalRespiratoryRate {
            let respBase = priorEvaluation?.respiratoryRateBaseline ?? evaluation.respiratoryRateBaseline ?? nightlyResp
            let respDelta = nightlyResp - respBase
            let respStatus: String
            if abs(respDelta) <= 1.0 {
                respStatus = "Nominal"
            } else if respDelta > 1.0 {
                respStatus = String(format: "Elevated +%.1f", respDelta)
            } else {
                respStatus = String(format: "Lower %.1f", respDelta)
            }
            lines.append(String(format: "Resp: %.1f brpm (base %.1f, %@)", nightlyResp, respBase, respStatus))
        }

        // 7. Optional Prior-Day Activity Load
        if let prior = priorDayActivity, prior.totalSteps > 0 || prior.totalActiveMinutes > 0 {
            let stepsStr = Self.formatGroupedSteps(prior.totalSteps)
            let goalStr = Self.formatGroupedSteps(prior.stepGoal)
            let distStr = Self.formatActivityDistance(meters: prior.estimatedDistanceMeters, useMetric: useMetricDistance)
            let loadStatus: String
            if prior.goalProgress >= 1.0 {
                loadStatus = "Goal Met"
            } else if prior.goalProgress >= 0.75 {
                loadStatus = "Moderate-High Load"
            } else if prior.goalProgress >= 0.40 {
                loadStatus = "Moderate Load"
            } else {
                loadStatus = "Light Load"
            }
            let sourceLabel = prior.usesActivityMetPackets ? "Ring Activity" : "Motion Est."
            lines.append(
                "Yesterday: \(stepsStr) steps (\(distStr), goal \(goalStr), \(loadStatus)), \(Int(round(prior.activeCalories))) kcal (\(prior.totalActiveMinutes)m: \(prior.mediumActivityMinutes)m Med / \(prior.highActivityMinutes)m High, \(sourceLabel))"
            )
        }

        // 8. Optional Today's Activity So Far (non-trivial load only)
        if let today = todayActivity, today.totalSteps >= 500 || today.activeCalories >= 50.0 {
            let todayStepsStr = Self.formatGroupedSteps(today.totalSteps)
            let todayGoalStr = Self.formatGroupedSteps(today.stepGoal)
            let todayDistStr = Self.formatActivityDistance(meters: today.estimatedDistanceMeters, useMetric: useMetricDistance)
            lines.append(
                "Today: \(todayStepsStr) steps (\(todayDistStr)), \(Int(round(today.activeCalories))) kcal (goal \(todayGoalStr))"
            )
        }

        // 9. Optional Completed Workouts Context (compact <= 1 line/day for sessions >= 5m; zero Readiness penalty per DEC-024)
        if let priorWorkoutLine = Self.formatWorkoutsLine(label: "Yesterday Workouts", workouts: priorDayWorkouts) {
            lines.append(priorWorkoutLine)
        }
        if let todayWorkoutLine = Self.formatWorkoutsLine(label: "Today Workouts", workouts: todayWorkouts) {
            lines.append(todayWorkoutLine)
        }

        // 10. Optional Overnight SpO2 Context (strictly non-diagnostic wellness framing per DEC-005; zero Readiness penalty)
        if let avgSpO2 = episode?.averageSpO2 ?? evaluation.overnightSpO2Average {
            var detailParts: [String] = []
            if let lowSpO2 = episode?.lowestSpO2 {
                detailParts.append("min \(Int(round(lowSpO2)))%")
            }
            if let tier = episode?.breathingRegularityTier ?? evaluation.breathingRegularityTier {
                detailParts.append("Breathing Regularity: \(tier.displayName)")
            }
            let detailSuffix = detailParts.isEmpty ? "" : " (\(detailParts.joined(separator: ", ")))"
            lines.append(String(format: "SpO2: %.1f%% avg%@", avgSpO2, detailSuffix))
        }

        // 11. Optional Prior-Day Daytime Stress Context (requires >= 8 valid 15-min calm buckets = >= 2h; strictly non-diagnostic)
        if let stress = priorDayStress, stress.validBucketCount >= 8 {
            lines.append(
                "Yesterday Stress: Restored \(stress.restoredMinutes)m, Relaxed \(stress.relaxedMinutes)m, Engaged \(stress.engagedMinutes)m, Stressed \(stress.stressedMinutes)m"
            )
        }

        return lines.joined(separator: "\n")
    }

    private static func formatWorkoutsLine(label: String, workouts: [WorkoutSessionRecord]) -> String? {
        let completed = workouts.filter { $0.status == .completed && $0.activeDurationSeconds >= 300 }
        guard !completed.isEmpty else { return nil }

        if completed.count == 1, let w = completed.first {
            let mins = max(1, Int(round(Double(w.activeDurationSeconds) / 60.0)))
            let z45Mins = Int(round(Double(w.zoneBreakdown.zone4Seconds + w.zoneBreakdown.zone5Seconds) / 60.0))
            let kcal = Int(round(w.estimatedCalories))
            var parts: [String] = []
            if w.averageHeartRate > 0 {
                parts.append("avg \(Int(round(w.averageHeartRate))) bpm")
            }
            if z45Mins > 0 {
                parts.append("\(z45Mins)m Z4-5")
            }
            if kcal > 0 {
                parts.append("\(kcal) kcal")
            }
            let detail = parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
            return "\(label): \(w.activityType.displayName) \(mins)m\(detail)"
        }

        let totalMins = max(1, Int(round(Double(completed.reduce(0) { $0 + $1.activeDurationSeconds }) / 60.0)))
        let totalZ45Mins = Int(round(Double(completed.reduce(0) { $0 + $1.zoneBreakdown.zone4Seconds + $1.zoneBreakdown.zone5Seconds }) / 60.0))
        let totalKcal = Int(round(completed.reduce(0.0) { $0 + $1.estimatedCalories }))
        var parts: [String] = []
        if totalZ45Mins > 0 {
            parts.append("\(totalZ45Mins)m Z4-5")
        }
        if totalKcal > 0 {
            parts.append("\(totalKcal) kcal")
        }
        let detail = parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
        return "\(label): \(completed.count) sessions, \(totalMins)m total\(detail)"
    }

    private static func formatGroupedSteps(_ steps: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: max(0, steps))) ?? "\(max(0, steps))"
    }

    private static func formatActivityDistance(meters: Double, useMetric: Bool) -> String {
        let safeMeters = max(0.0, meters)
        if useMetric {
            return String(format: "%.2f km", safeMeters / 1000.0)
        }
        return String(format: "%.2f mi", safeMeters / 1609.344)
    }
    
    // MARK: - Validation
    
    /// Validates that a generated prompt conforms to Qwen3 ChatML or Llama-3.2 special token rules
    /// and includes structured biometric metrics plus FDA SaMD non-diagnostic constraints.
    public static func validatePromptStructure(_ prompt: String) -> Bool {
        guard prompt.contains("Computed Biometric Status:"),
              prompt.contains("RHR:"),
              prompt.contains("HRV:"),
              prompt.contains("Efficiency"),
              prompt.contains("without diagnostic claims") else {
            return false
        }
        
        let isValidQwen3 =
            prompt.contains("\(imStartToken)system") &&
            prompt.contains("\(imStartToken)user") &&
            prompt.contains("\(imStartToken)assistant") &&
            prompt.contains(imEndToken)
        
        let isValidLlama3 =
            prompt.contains(bosToken) &&
            prompt.contains("\(startHeaderToken)system\(endHeaderToken)") &&
            prompt.contains("\(startHeaderToken)user\(endHeaderToken)") &&
            prompt.contains("\(startHeaderToken)assistant\(endHeaderToken)") &&
            prompt.contains(eotToken)
        
        return isValidQwen3 || isValidLlama3
    }
    
    /// Removes `<think>...</think>` reasoning blocks (including multiline or unclosed trailing `<think>` blocks)
    /// and trims surrounding whitespace for clean user-facing recovery synthesis output.
    public static func stripThinkingTags(_ text: String) -> String {
        var result = text
        while let openRange = result.range(of: thinkOpenToken) {
            if let closeRange = result.range(of: thinkCloseToken, range: openRange.upperBound..<result.endIndex) {
                result.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
            } else {
                result.removeSubrange(openRange.lowerBound..<result.endIndex)
                break
            }
        }
        while let strayClose = result.range(of: thinkCloseToken) {
            result.removeSubrange(strayClose)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

