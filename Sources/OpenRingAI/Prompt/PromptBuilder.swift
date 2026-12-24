import Foundation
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
    Structure your analysis into three concise sections separated by blank lines, placing each bold heading on its own line:
    1. Autonomic Load — start with **Autonomic Load** on its own line, then interpret resting heart rate and HRV relative to baseline.
    2. Sleep Architecture — start with **Sleep Architecture** on its own line, then assess deep, REM, and total duration against recovery needs.
    3. Actionable Recovery Protocol — start with **Actionable Recovery Protocol** on its own line, then provide recommendations for training pacing and rest, factoring in recent daily activity load when provided.
    Separate each section with a blank line (two newlines) and keep the total output under 140 words.
    """
    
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
        useMetricDistance: Bool = false,
        format: PromptFormat = .qwen3NoThink
    ) -> String {
        let table = buildBiometricStatusTable(
            evaluation: evaluation,
            episode: episode,
            priorEvaluation: priorEvaluation,
            priorDayActivity: priorDayActivity,
            todayActivity: todayActivity,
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
    
    /// Builds the structured biometric status markdown table comparing nightly vitals against 14-day baselines.
    /// When `priorEvaluation` is non-nil, uses `priorEvaluation.rhrBaseline` and `priorEvaluation.hrvBaseline`
    /// (the uncontaminated pre-night rolling EMA baselines) to align with `DailyEvaluationEngine` scoring.
    public static func buildBiometricStatusTable(
        evaluation: DailyEvaluationRecord,
        episode: SleepEpisodeRecord?,
        priorEvaluation: DailyEvaluationRecord? = nil,
        priorDayActivity: DailyActivitySummary? = nil,
        todayActivity: DailyActivitySummary? = nil,
        useMetricDistance: Bool = false
    ) -> String {
        let missingEpisodeValue = "N/A (No sleep episode synced)"
        let unavailableDelta = "Unavailable"
        let baselineSource = priorEvaluation ?? evaluation

        let rhrBase = Int(round(baselineSource.rhrBaseline))
        let rhrLastNightStr: String
        let rhrDeltaStr: String
        if let episode, episode.lowestHeartRate > 0 {
            let rhrNight = episode.lowestHeartRate
            let rhrDelta = rhrNight - rhrBase
            rhrLastNightStr = "\(rhrNight) bpm"
            rhrDeltaStr = rhrDelta > 0 ? "Elevated (+\(rhrDelta) bpm)" : (rhrDelta < 0 ? "Favorable (\(rhrDelta) bpm)" : "Nominal (0 bpm)")
        } else {
            rhrLastNightStr = missingEpisodeValue
            rhrDeltaStr = unavailableDelta
        }

        let hrvBase = max(1.0, baselineSource.hrvBaseline)
        let hrvLastNightStr: String
        let hrvDeltaStr: String
        if let episode, episode.averageRmssd > 0 {
            let hrvNight = episode.averageRmssd
            let hrvPctDelta = ((hrvNight - hrvBase) / hrvBase) * 100.0
            hrvLastNightStr = "\(Int(round(hrvNight))) ms"
            if hrvPctDelta <= -15.0 {
                hrvDeltaStr = String(format: "Suppressed (%.1f%%)", hrvPctDelta)
            } else if hrvPctDelta >= 15.0 {
                hrvDeltaStr = String(format: "Elevated (+%.1f%%)", hrvPctDelta)
            } else {
                hrvDeltaStr = String(format: "Balanced (%.1f%%)", hrvPctDelta)
            }
        } else {
            hrvLastNightStr = missingEpisodeValue
            hrvDeltaStr = unavailableDelta
        }
        
        let durationValueStr: String
        let durationDeltaStr: String
        let efficiencyValueStr: String
        let efficiencyDeltaStr: String
        let deepValueStr: String
        let deepDeltaStr: String
        let remValueStr: String
        let remDeltaStr: String
        let tempValueStr: String
        let tempStatusStr: String
        
        if let episode {
            let durationSec = episode.durationSeconds
            let durHours = durationSec / 3600
            let durMins = (durationSec % 3600) / 60
            let targetDurSec = 25200 // 7 hours
            let durDeltaMin = (durationSec - targetDurSec) / 60
            durationValueStr = "\(durHours)h \(durMins)m"
            durationDeltaStr = durDeltaMin >= 0 ? "Optimal (+\(durDeltaMin)m)" : "Deficit (\(durDeltaMin)m)"
            
            let effPct = episode.efficiencyRatio * 100.0
            let effDeltaPct = effPct - 85.0
            efficiencyValueStr = String(format: "%.1f%%", effPct)
            efficiencyDeltaStr = effDeltaPct >= 0
                ? String(format: "Optimal (+%.1f%%)", effDeltaPct)
                : String(format: "Low (%.1f%%)", effDeltaPct)
            
            let deepMin = episode.deepSleepSeconds / 60
            let deepDeltaMin = deepMin - 90
            deepValueStr = "\(deepMin) min"
            deepDeltaStr = deepDeltaMin >= 0 ? "Optimal (+\(deepDeltaMin) min)" : "Low (\(deepDeltaMin) min)"
            
            let remMin = episode.remSleepSeconds / 60
            let remDeltaMin = remMin - 90
            remValueStr = "\(remMin) min"
            remDeltaStr = remDeltaMin >= 0 ? "Optimal (+\(remDeltaMin) min)" : "Low (\(remDeltaMin) min)"
            
            let tempDev = episode.temperatureDeviation
            tempValueStr = tempDev > 0 ? String(format: "+%.2f C", tempDev) : String(format: "%.2f C", tempDev)
            tempStatusStr = tempDev >= 0.50 ? "Elevated (Strain)" : (tempDev <= -0.50 ? "Suppressed" : "Optimal (Nominal)")
        } else {
            durationValueStr = missingEpisodeValue
            durationDeltaStr = unavailableDelta
            efficiencyValueStr = missingEpisodeValue
            efficiencyDeltaStr = unavailableDelta
            deepValueStr = missingEpisodeValue
            deepDeltaStr = unavailableDelta
            remValueStr = missingEpisodeValue
            remDeltaStr = unavailableDelta
            tempValueStr = missingEpisodeValue
            tempStatusStr = unavailableDelta
        }
        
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
        
        var table = """
        | Metric | Last Night | 14-Day Baseline | Status Delta |
        |---|---|---|---|
        | Resting Heart Rate (RHR) | \(rhrLastNightStr) | \(rhrBase) bpm | \(rhrDeltaStr) |
        | HRV (rMSSD) | \(hrvLastNightStr) | \(Int(round(hrvBase))) ms | \(hrvDeltaStr) |
        | Total Sleep Duration | \(durationValueStr) | 7h 00m (Target) | \(durationDeltaStr) |
        | Sleep Efficiency | \(efficiencyValueStr) | 85% (Target) | \(efficiencyDeltaStr) |
        | Deep Sleep Duration | \(deepValueStr) | 90 min (Target) | \(deepDeltaStr) |
        | REM Sleep Duration | \(remValueStr) | 90 min (Target) | \(remDeltaStr) |
        | Thermal Deviation | \(tempValueStr) | 0.00 C | \(tempStatusStr) |
        | Readiness Index | \(evaluation.readinessScore) / 100 | 85 / 100 | \(readinessTier) |
        | Sleep Score | \(evaluation.sleepScore) / 100 | 85 / 100 | \(sleepTier) |
        """

        if let recoveryHours = evaluation.recoveryIndexHours {
            let recoveryStatus = recoveryHours >= 6.0 ? "Optimal (Early HR Dip)" : (recoveryHours >= 3.0 ? "Moderate (Mid-Night Dip)" : "Late HR Dip")
            table += "\n| Recovery Index | \(String(format: "%.1f", recoveryHours)) h | >= 6.0 h (Target) | \(recoveryStatus) |"
        }

        if let sleepContrib = evaluation.sleepContributors {
            let latencyStatus = sleepContrib.latency >= 85 ? "Optimal" : (sleepContrib.latency >= 70 ? "Good" : "Suboptimal")
            let restfulnessStatus = sleepContrib.restfulness >= 85 ? "Calm" : (sleepContrib.restfulness >= 70 ? "Moderate Movement" : "Restless")
            table += "\n| Sleep Latency Score | \(sleepContrib.latency) / 100 | 85 / 100 | \(latencyStatus) |"
            table += "\n| Sleep Restfulness Score | \(sleepContrib.restfulness) / 100 | 85 / 100 | \(restfulnessStatus) |"
        }

        if let nightlyResp = evaluation.nocturnalRespiratoryRate {
            let respBase = priorEvaluation?.respiratoryRateBaseline ?? evaluation.respiratoryRateBaseline ?? nightlyResp
            let respDelta = nightlyResp - respBase
            let respStatus: String
            if abs(respDelta) <= 1.0 {
                respStatus = "Nominal"
            } else if respDelta > 1.0 {
                respStatus = String(format: "Elevated (+%.1f brpm)", respDelta)
            } else {
                respStatus = String(format: "Lower (%.1f brpm)", respDelta)
            }
            table += "\n| Respiratory Rate | \(String(format: "%.1f", nightlyResp)) brpm | \(String(format: "%.1f", respBase)) brpm | \(respStatus) |"
        }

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
            table += "\n| Yesterday's Steps & Distance | \(stepsStr) steps (\(distStr)) | \(goalStr) goal | \(loadStatus) |"
            table += "\n| Yesterday's Active Burn | \(Int(round(prior.activeCalories))) kcal (\(prior.totalActiveMinutes)m: \(prior.mediumActivityMinutes)m Med / \(prior.highActivityMinutes)m High) | Contextual Load | \(sourceLabel) |"
        }

        if let today = todayActivity, today.totalSteps >= 500 || today.activeCalories >= 50.0 {
            let todayStepsStr = Self.formatGroupedSteps(today.totalSteps)
            let todayGoalStr = Self.formatGroupedSteps(today.stepGoal)
            let todayDistStr = Self.formatActivityDistance(meters: today.estimatedDistanceMeters, useMetric: useMetricDistance)
            table += "\n| Today's Activity So Far | \(todayStepsStr) steps (\(todayDistStr)), \(Int(round(today.activeCalories))) kcal | \(todayGoalStr) goal | In Progress |"
        }

        return table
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
    /// and includes structured biometric tables plus FDA SaMD non-diagnostic constraints.
    public static func validatePromptStructure(_ prompt: String) -> Bool {
        guard prompt.contains("Computed Biometric Status:"),
              prompt.contains("Resting Heart Rate (RHR)"),
              prompt.contains("HRV (rMSSD)"),
              prompt.contains("Sleep Efficiency"),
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

