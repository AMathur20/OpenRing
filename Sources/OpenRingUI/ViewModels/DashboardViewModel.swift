import SwiftUI
import OpenRingCore
import OpenRingStorage

/// Selectable rolling window for multi-day biometric trend charts.
public enum TrendRange: Int, CaseIterable, Identifiable, Sendable {
    case sevenDays = 7
    case fourteenDays = 14
    case thirtyDays = 30

    public var id: Int { rawValue }
    public var days: Int { rawValue }

    public var label: String {
        switch self {
        case .sevenDays: return "7d"
        case .fourteenDays: return "14d"
        case .thirtyDays: return "30d"
        }
    }

    public var windowTitle: String {
        "Last \(days) days"
    }

    public var xAxisStrideDays: Int {
        switch self {
        case .sevenDays: return 2
        case .fourteenDays: return 3
        case .thirtyDays: return 7
        }
    }

    /// Computes an explicit calendar date domain spanning `days` ending on `endDate`.
    public func dateDomain(endingAt endDate: Date, calendar: Calendar = .current) -> ClosedRange<Date> {
        let endDay = calendar.startOfDay(for: endDate)
        let startDay = calendar.date(byAdding: .day, value: -(days - 1), to: endDay) ?? endDay
        let endBound = calendar.date(byAdding: .hour, value: 12, to: endDay) ?? endDay
        return startDay...endBound
    }
}

/// MainActor-isolated ViewModel coordinating the Readiness Dashboard (Tab 1).
@MainActor
public final class DashboardViewModel: ObservableObject {

    // MARK: - Published Properties

    @Published public private(set) var readinessScore: Int = 0
    @Published public private(set) var readinessTitle: String = "No Data"
    @Published public private(set) var evaluationDate: String? = nil
    @Published public private(set) var readinessContributors: ReadinessContributors? = nil
    @Published public private(set) var recoveryIndexHours: Double? = nil
    @Published public private(set) var isHardwareSleepBurst: Bool? = nil

    /// Convenience overnight data source enum derived from the evaluated sleep session's `sessionId`.
    public var overnightDataSource: OvernightDataSource? {
        isHardwareSleepBurst.map { OvernightDataSource(isHardwareBurst: $0) }
    }

    /// Qualitative DEC-024 score tier (85+ Optimal, 70–84 Good, 60–69 Fair, <60 Pay Attention).
    public var readinessTier: ScoreTier { ScoreTier(score: readinessScore) }

    /// Concise DEC-024 tier label for gauge badges.
    public var readinessTierLabel: String { hasEvaluation ? readinessTier.label : readinessTitle }

    @Published public private(set) var rhrValue: Int = 0
    @Published public private(set) var rhrBaseline: Int = 0
    @Published public private(set) var rhrDeltaString: String = "0 bpm"
    @Published public private(set) var rhrStatus: MetricDeltaStatus = .nominal

    @Published public private(set) var hrvValue: Int = 0
    @Published public private(set) var hrvBaseline: Int = 0
    @Published public private(set) var hrvDeltaString: String = "0%"
    @Published public private(set) var hrvStatus: MetricDeltaStatus = .nominal

    @Published public private(set) var sleepEfficiencyPct: Int = 0
    @Published public private(set) var sleepEfficiencyStatus: MetricDeltaStatus = .nominal
    @Published public private(set) var sleepEfficiencyDeltaLabel: String = "Nominal"

    @Published public private(set) var tempDeviation: Double = 0.0
    @Published public private(set) var tempDeltaString: String = TemperatureUnit.current.formatDelta(0.0)
    @Published public private(set) var tempStatus: MetricDeltaStatus = .nominal
    @Published public private(set) var tempStatusLabel: String = "Normal"

    @Published public private(set) var bleState: BLEConnectionState = .disconnected
    @Published public private(set) var ringBattery: Int?
    @Published public private(set) var isRingCharging: Bool = false
    @Published public var isSyncing: Bool = false
    @Published public var syncProgressText: String? = nil
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var hasEvaluation: Bool = false
    @Published public var lastErrorMessage: String? = nil

    // Historical Date Navigation & Rolling Trends
    @Published public var selectedDate: Date = Date()
    @Published public private(set) var selectedDateString: String
    @Published public private(set) var availableDates: [String] = []
    @Published public var trendEvaluations: [DailyEvaluationRecord] = []
    @Published public var selectedTrendRange: TrendRange = .fourteenDays

    // Live Daytime Telemetry (0x80 IBI & 0x46 Temperature), Daily Steps (0x50 / 0x47) & Daytime Stress (v0.9)
    @Published public var daytimeSummary: DaytimeBiometricsSummary? = nil
    @Published public private(set) var dailyActivitySummary: DailyActivitySummary? = nil
    @Published public private(set) var trendActivitySummaries: [DailyActivitySummary] = []
    @Published public private(set) var daytimeStressSummary: DaytimeStressSummary? = nil
    @Published public private(set) var trendStressSummaries: [DaytimeStressSummary] = []

    /// Whether daily step/activity intervals exist for the selected date.
    public var hasDailyActivity: Bool { dailyActivitySummary != nil }

    /// Whether stillness-gated daytime stress buckets exist for the selected date.
    public var hasDaytimeStress: Bool { (daytimeStressSummary?.validBucketCount ?? 0) > 0 }

    /// Convenience alias for `ringBattery`.
    public var batteryPercent: Int? { ringBattery }

    /// Convenience alias for `sleepEfficiencyPct`.
    public var sleepEfficiency: Int { sleepEfficiencyPct }

    /// Raw signed nocturnal skin temperature deviation in degrees Celsius when an evaluation is loaded.
    public var temperatureDeltaCelsius: Double? { hasEvaluation ? tempDeviation : nil }

    /// Convenience alias for formatted temperature delta in the active user temperature unit.
    public var temperatureDeltaString: String { formattedTemperatureDelta(unit: .current) }

    /// Formats the nocturnal temperature deviation in the specified unit.
    public func formattedTemperatureDelta(unit: TemperatureUnit) -> String {
        unit.formatDelta(tempDeviation)
    }

    /// Whether the ring currently has an active BLE connection.
    public var isConnected: Bool {
        if case .connected = bleState {
            return true
        }
        return false
    }

    /// Whether daytime HR/HRV or temperature telemetry exists for the selected date.
    public var hasDaytimeTelemetry: Bool {
        guard let summary = daytimeSummary else { return false }
        return summary.sampleCount > 0 || summary.temperatureSampleCount > 0
    }

    public var canSelectPreviousDay: Bool {
        guard let idx = availableDates.firstIndex(of: selectedDateString) else {
            return availableDates.contains { $0 < selectedDateString }
        }
        return idx > 0
    }

    public var canSelectNextDay: Bool {
        guard let idx = availableDates.firstIndex(of: selectedDateString) else {
            return availableDates.contains { $0 > selectedDateString }
        }
        return idx < availableDates.count - 1
    }

    /// Driver-aware autonomic balance explanation referencing actual deltas vs 14-day baselines.
    public var autonomicSummaryText: String {
        autonomicSummaryText(unit: .current)
    }

    /// Driver-aware autonomic balance explanation formatted using the specified temperature unit.
    public func autonomicSummaryText(unit: TemperatureUnit) -> String {
        guard hasEvaluation else {
            return "Sync overnight telemetry to analyze autonomic balance against your 14-day rolling baselines."
        }

        var drivers: [String] = []

        if rhrValue > 0 && rhrBaseline > 0 {
            let rhrDiff = rhrValue - rhrBaseline
            if rhrDiff > 4 {
                drivers.append("resting HR is elevated (+\(rhrDiff) bpm above your \(rhrBaseline) bpm 14-day baseline)")
            } else if rhrDiff <= -2 {
                drivers.append("resting HR is strong (\(rhrDiff) bpm below your \(rhrBaseline) bpm baseline)")
            }
        }

        if hrvValue > 0 && hrvBaseline > 0 {
            let hrvPct = Int(round(((Double(hrvValue) - Double(hrvBaseline)) / Double(hrvBaseline)) * 100.0))
            if hrvPct <= -15 {
                drivers.append("HRV is suppressed (\(hrvPct)% vs \(hrvBaseline) ms baseline)")
            } else if hrvPct >= 15 {
                drivers.append("HRV is elevated (+\(hrvPct)% above \(hrvBaseline) ms baseline)")
            }
        }

        if tempDeviation >= 0.50 {
            drivers.append("skin temperature is elevated (\(unit.formatDelta(tempDeviation)))")
        } else if tempDeviation <= -0.50 {
            drivers.append("skin temperature is cooler (\(unit.formatDelta(tempDeviation)))")
        }

        if sleepEfficiencyPct > 0 && sleepEfficiencyPct < 75 {
            drivers.append("sleep efficiency dipped to \(sleepEfficiencyPct)%")
        }

        if !drivers.isEmpty {
            let joined = drivers.joined(separator: "; ")
            let capitalized = joined.prefix(1).uppercased() + joined.dropFirst()
            switch readinessScore {
            case 85...100:
                return "\(capitalized). Autonomic recovery is primed for full training capacity."
            case 70...84:
                return "\(capitalized). Overall recovery remains within nominal equilibrium for standard daily activity."
            case 55...69:
                return "\(capitalized). Consider moderating high-intensity strain and prioritizing hydration and sleep."
            default:
                return "\(capitalized). Prioritize passive recovery, hydration, and earlier rest today."
            }
        }

        switch readinessScore {
        case 85...100:
            return "Resting HR (\(rhrValue) bpm), HRV (\(hrvValue) ms), and thermal offset (\(unit.formatDelta(tempDeviation))) are aligned with strong parasympathetic recovery."
        case 70...84:
            return "Resting HR (\(rhrValue) bpm) and HRV (\(hrvValue) ms) sit close to your 14-day baselines, supporting steady daily training."
        case 55...69:
            return "Mild autonomic load detected across your nocturnal metrics. Balance exertion with recovery work today."
        default:
            return "Marked recovery deficit detected. Prioritize passive recovery, hydration, and sleep hygiene today."
        }
    }

    // MARK: - Dependencies

    private let database: DatabaseService
    private let bleEngine: BLEEngine?
    private let diagnosticLogger: DiagnosticLogger
    private var bleObservationTasks: [Task<Void, Never>] = []

    // MARK: - Initialization

    public init(
        database: DatabaseService,
        bleEngine: BLEEngine? = nil,
        diagnosticLogger: DiagnosticLogger = .shared
    ) {
        self.database = database
        self.bleEngine = bleEngine
        self.diagnosticLogger = diagnosticLogger
        self.selectedDateString = Self.formatDateString(Date())
    }

    deinit {
        for task in bleObservationTasks {
            task.cancel()
        }
    }

    // MARK: - BLE Observation

    /// Subscribes to `bleEngine.states`, `bleEngine.telemetry`, and `bleEngine.syncStatuses` in cancellable MainActor tasks.
    /// Safe to call multiple times; subsequent calls are no-ops while already observing.
    public func startObservingBLE() {
        guard bleObservationTasks.isEmpty, let engine = bleEngine else { return }

        let stateTask = Task { [weak self] in
            let initialState = await engine.state
            self?.updateBLEState(initialState)
            for await state in engine.states {
                guard !Task.isCancelled else { break }
                self?.updateBLEState(state)
            }
        }
        let telemetryTask = Task { [weak self] in
            let initialTelemetry = await engine.currentTelemetry()
            self?.updateTelemetry(initialTelemetry)
            for await telemetry in engine.telemetry {
                guard !Task.isCancelled else { break }
                self?.updateTelemetry(telemetry)
            }
        }
        let syncStatusTask = Task { [weak self] in
            let initialSyncStatus = await engine.currentSyncStatus()
            self?.updateSyncStatus(initialSyncStatus)
            for await syncStatus in engine.syncStatuses {
                guard !Task.isCancelled else { break }
                self?.updateSyncStatus(syncStatus)
            }
        }
        let chargingTask = Task { [weak self] in
            let initialCharging = await engine.isRingCharging
            self?.updateChargingState(initialCharging)
            for await isCharging in engine.chargingStates {
                guard !Task.isCancelled else { break }
                self?.updateChargingState(isCharging)
            }
        }
        bleObservationTasks = [stateTask, telemetryTask, syncStatusTask, chargingTask]
    }

    /// Cancels active BLE stream subscriptions.
    public func stopObservingBLE() {
        for task in bleObservationTasks {
            task.cancel()
        }
        bleObservationTasks.removeAll()
    }

    // MARK: - Sync Actions

    public func updateSyncStatus(_ status: HistorySyncStatus) {
        self.isSyncing = status.isSyncing
        if status.isSyncing {
            if let pct = status.progressPercent {
                self.syncProgressText = "Syncing \(pct)%"
            } else {
                self.syncProgressText = "Syncing..."
            }
        } else {
            self.syncProgressText = nil
        }
    }

    /// Triggers an incremental data + battery sync directly from the Readiness tab.
    public func triggerSync() async {
        guard !isSyncing, let engine = bleEngine else { return }
        isSyncing = true
        syncProgressText = "Syncing..."
        await diagnosticLogger.log(.app, level: .info, "User triggered quick data & battery sync from Readiness tab")
        await engine.syncDataAndTelemetry()
        let currentStatus = await engine.currentSyncStatus()
        updateSyncStatus(currentStatus)
    }

    // MARK: - Historical Date & Trend Navigation

    public func selectDate(_ dateString: String) async {
        self.selectedDateString = dateString
        if let parsed = Self.parseDateString(dateString) {
            self.selectedDate = parsed
        }
        await refresh(for: dateString)
    }

    public func selectPreviousDay() async {
        if let idx = availableDates.firstIndex(of: selectedDateString), idx > 0 {
            await selectDate(availableDates[idx - 1])
        } else if let prev = availableDates.last(where: { $0 < selectedDateString }) {
            await selectDate(prev)
        }
    }

    public func selectNextDay() async {
        if let idx = availableDates.firstIndex(of: selectedDateString), idx + 1 < availableDates.count {
            await selectDate(availableDates[idx + 1])
        } else if let next = availableDates.first(where: { $0 > selectedDateString }) {
            await selectDate(next)
        }
    }

    public func setTrendRange(_ range: TrendRange) async {
        selectedTrendRange = range
        await loadTrends(endingOn: evaluationDate ?? selectedDateString)
    }

    /// Reloads daily steps summary and multi-day step trend summaries (e.g. when the user updates Daily Step Goal).
    public func refreshDailyActivity(
        forDate dateString: String? = nil,
        stepGoal: Int = DailyStepGoalPreference.current
    ) async {
        let targetDate = dateString ?? evaluationDate ?? selectedDateString
        self.dailyActivitySummary = try? await database.fetchDailyActivitySummary(
            forDate: targetDate,
            stepGoal: stepGoal
        )
        let endDate = Self.parseDateString(targetDate) ?? Date()
        let startDate = Calendar.current.date(byAdding: .day, value: -(selectedTrendRange.days - 1), to: endDate) ?? endDate
        let startDateString = Self.formatDateString(startDate)
        self.trendActivitySummaries = (try? await database.fetchDailyActivitySummaries(
            from: startDateString,
            to: targetDate,
            stepGoal: stepGoal
        )) ?? []
    }

    // MARK: - Actions & Refresh

    public func refresh(for date: String? = nil) async {
        isLoading = true
        defer { isLoading = false }
        lastErrorMessage = nil

        let targetDate = date ?? defaultEvaluationDate()

        do {
            let allEvaluations = try await database.fetchAllDailyEvaluations()
            let sortedDates = allEvaluations.map(\.evaluationDate).sorted()
            self.availableDates = sortedDates

            let resolvedEval: DailyEvaluationRecord?
            if let exact = try await database.fetchDailyEvaluation(for: targetDate) {
                resolvedEval = exact
            } else if date == nil, let latest = try await database.fetchLatestDailyEvaluation(before: nil) {
                resolvedEval = latest
            } else if let latest = try await database.fetchLatestDailyEvaluation(before: nil), sortedDates.isEmpty {
                resolvedEval = latest
            } else {
                resolvedEval = nil
            }

            let activeDate = resolvedEval?.evaluationDate ?? targetDate
            self.selectedDateString = activeDate
            if let parsed = Self.parseDateString(activeDate) {
                self.selectedDate = parsed
            }

            // Always load daytime vitals (0x80 IBI & 0x46 temperature), daily steps (0x50 / 0x47), and daytime stress (v0.9) even before overnight sleep.
            self.daytimeSummary = try await database.fetchDaytimeBiometricsSummary(forDate: activeDate)
            let stepGoal = DailyStepGoalPreference.current
            self.dailyActivitySummary = try? await database.fetchDailyActivitySummary(
                forDate: activeDate,
                stepGoal: stepGoal
            )
            self.daytimeStressSummary = try? await database.fetchDaytimeStressSummary(forDate: activeDate)

            // Load rolling multi-day trend evaluations, step summaries, and daytime stress summaries for the selected range.
            await loadTrends(endingOn: activeDate, stepGoal: stepGoal)

            guard let eval = resolvedEval else {
                hasEvaluation = false
                evaluationDate = nil
                readinessScore = 0
                readinessTitle = "Pair Ring to Begin"
                readinessContributors = nil
                recoveryIndexHours = nil
                isHardwareSleepBurst = nil
                return
            }

            // Fetch the date-matched SleepEpisodeRecord so real synced vitals render instead of zeros.
            let matchedEpisode = try await database.fetchSleepEpisode(forDate: eval.evaluationDate)
            let resolvedEpisode: SleepEpisodeRecord?
            if let matchedEpisode {
                resolvedEpisode = matchedEpisode
            } else {
                resolvedEpisode = try await database.fetchLatestSleepEpisode()
            }

            if let episode = resolvedEpisode {
                applyEpisodeVitals(episode)
                self.isHardwareSleepBurst = !episode.sessionId.hasPrefix("heuristic_sleep_")
            } else {
                self.isHardwareSleepBurst = nil
            }

            evaluationDate = eval.evaluationDate
            applyEvaluation(eval)
            hasEvaluation = true
        } catch {
            hasEvaluation = false
            lastErrorMessage = "Failed to load readiness data: \(error.localizedDescription)"
            diagnosticLogger.logAsync(.app, level: .error, "DashboardViewModel.refresh failed: \(error.localizedDescription)")
        }
    }

    private func loadTrends(
        endingOn endDateString: String,
        stepGoal: Int = DailyStepGoalPreference.current
    ) async {
        let endDate = Self.parseDateString(endDateString) ?? Date()
        let startDate = Calendar.current.date(byAdding: .day, value: -(selectedTrendRange.days - 1), to: endDate) ?? endDate
        let startDateString = Self.formatDateString(startDate)

        do {
            self.trendEvaluations = try await database.fetchDailyEvaluations(from: startDateString, to: endDateString)
        } catch {
            self.trendEvaluations = []
            diagnosticLogger.logAsync(.app, level: .warning, "DashboardViewModel.loadTrends failed: \(error.localizedDescription)")
        }

        self.trendActivitySummaries = (try? await database.fetchDailyActivitySummaries(
            from: startDateString,
            to: endDateString,
            stepGoal: stepGoal
        )) ?? []

        self.trendStressSummaries = (try? await database.fetchDaytimeStressSummaries(
            from: startDateString,
            to: endDateString
        )) ?? []
    }

    private func applyEpisodeVitals(_ episode: SleepEpisodeRecord) {
        let computedRhr: Int
        if episode.lowestHeartRate > 0 {
            computedRhr = episode.lowestHeartRate
        } else if episode.averageHeartRate > 0 {
            computedRhr = Int(round(episode.averageHeartRate))
        } else {
            computedRhr = 0
        }

        self.rhrValue = computedRhr
        self.hrvValue = episode.averageRmssd > 0 ? Int(round(episode.averageRmssd)) : 0
        self.sleepEfficiencyPct = Int(round(episode.efficiencyRatio * 100.0))
        self.tempDeviation = episode.temperatureDeviation
    }

    private func applyEvaluation(_ eval: DailyEvaluationRecord) {
        self.readinessScore = eval.readinessScore
        self.readinessTitle = Theme.scoreTierTitle(for: eval.readinessScore)
        self.readinessContributors = eval.readinessContributors
        self.recoveryIndexHours = eval.recoveryIndexHours ?? eval.readinessContributors?.recoveryIndexHours
        self.rhrBaseline = Int(round(eval.rhrBaseline))
        self.hrvBaseline = Int(round(eval.hrvBaseline))

        // Calculate status and delta strings against 14-day baselines
        let rhrDiff = rhrValue > 0 ? (rhrValue - rhrBaseline) : 0
        if rhrDiff > 4 {
            rhrDeltaString = "+\(rhrDiff) bpm"
            rhrStatus = .warning
        } else if rhrDiff < 0 {
            rhrDeltaString = "\(rhrDiff) bpm"
            rhrStatus = .optimal
        } else if rhrDiff > 0 {
            rhrDeltaString = "+\(rhrDiff) bpm"
            rhrStatus = .nominal
        } else {
            rhrDeltaString = "Nominal"
            rhrStatus = .nominal
        }

        if hrvBaseline > 0 && hrvValue > 0 {
            let hrvPct = ((Double(hrvValue) - Double(hrvBaseline)) / Double(hrvBaseline)) * 100.0
            if hrvPct <= -15.0 {
                hrvDeltaString = String(format: "%.0f%%", hrvPct)
                hrvStatus = .warning
            } else if hrvPct >= 15.0 {
                hrvDeltaString = String(format: "+%.0f%%", hrvPct)
                hrvStatus = .optimal
            } else {
                hrvDeltaString = "Balanced"
                hrvStatus = .nominal
            }
        } else {
            hrvDeltaString = "Nominal"
            hrvStatus = .nominal
        }

        tempDeltaString = TemperatureUnit.current.formatDelta(tempDeviation)
        if tempDeviation >= 0.50 {
            tempStatus = .warning
            tempStatusLabel = "Elevated"
        } else if tempDeviation <= -0.50 {
            tempStatus = .warning
            tempStatusLabel = "Cooler"
        } else {
            tempStatus = .nominal
            tempStatusLabel = "Normal"
        }

        if sleepEfficiencyPct >= 85 {
            sleepEfficiencyStatus = .optimal
            sleepEfficiencyDeltaLabel = "Optimal"
        } else if sleepEfficiencyPct >= 75 {
            sleepEfficiencyStatus = .nominal
            sleepEfficiencyDeltaLabel = "Fair"
        } else {
            sleepEfficiencyStatus = .warning
            sleepEfficiencyDeltaLabel = "Below Target"
        }
    }

    public func updateVitals(rhr: Int, hrv: Int, efficiency: Int, temp: Double) {
        self.rhrValue = rhr
        self.hrvValue = hrv
        self.sleepEfficiencyPct = efficiency
        self.tempDeviation = temp
    }

    public func updateBLEState(_ state: BLEConnectionState, battery: Int? = nil) {
        self.bleState = state
        if let battery = battery {
            self.ringBattery = battery
        }
        if !isConnected {
            self.isRingCharging = false
        }
        if state == .disconnected {
            self.isSyncing = false
            self.syncProgressText = nil
        }
    }

    public func updateChargingState(_ isCharging: Bool) {
        self.isRingCharging = isConnected ? isCharging : false
    }

    public func updateTelemetry(_ telemetry: RingTelemetry) {
        if let battery = telemetry.batteryPercent {
            self.ringBattery = battery
        }
    }

    private func defaultEvaluationDate() -> String {
        Self.formatDateString(Date())
    }

    private static func formatDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    private static func parseDateString(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return formatter.date(from: string)
    }
}
