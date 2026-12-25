import SwiftUI
import OpenRingCore
import OpenRingStorage

/// MainActor-isolated ViewModel coordinating the Sleep Architecture View (Tab 2).
@MainActor
public final class SleepViewModel: ObservableObject {

    // MARK: - Published Properties

    @Published public private(set) var sleepScore: Int = 0
    @Published public private(set) var sleepTitle: String = "No Sleep Data"
    @Published public private(set) var sleepContributors: SleepContributors? = nil

    /// Qualitative DEC-024 score tier (85+ Optimal, 70–84 Good, 60–69 Fair, <60 Pay Attention).
    public var sleepTier: ScoreTier { ScoreTier(score: sleepScore) }

    /// Concise DEC-024 tier label for gauge badges.
    public var sleepTierLabel: String { hasSleepSession ? sleepTier.label : sleepTitle }
    @Published public private(set) var durationSeconds: Int = 0
    @Published public private(set) var durationString: String = "0h 0m"
    @Published public private(set) var efficiencyRatio: Double = 0.0
    @Published public private(set) var efficiencyPercentage: Int = 0

    @Published public private(set) var deepSleepSeconds: Int = 0
    @Published public private(set) var remSleepSeconds: Int = 0
    @Published public private(set) var lightSleepSeconds: Int = 0
    @Published public private(set) var awakeSeconds: Int = 0

    @Published public private(set) var lowestHeartRate: Int = 0
    @Published public private(set) var averageHeartRate: Double = 0.0
    @Published public private(set) var averageRmssd: Double = 0.0
    @Published public private(set) var temperatureDeviation: Double = 0.0

    // Overnight Blood Oxygen (SpO2) & Breathing Regularity (v0.9, DEC-005 Non-Diagnostic)
    @Published public private(set) var averageSpO2: Double? = nil
    @Published public private(set) var lowestSpO2: Double? = nil
    @Published public private(set) var highestSpO2: Double? = nil
    @Published public private(set) var spo2SampleCount: Int = 0
    @Published public private(set) var breathingRegularityTier: BreathingRegularityTier? = nil

    public var hasOvernightSpO2: Bool { averageSpO2 != nil }

    /// Raw signed nocturnal temperature offset in degrees Celsius when a sleep session is loaded.
    public var temperatureOffsetCelsius: Double? { hasSleepSession ? temperatureDeviation : nil }

    /// Formats the nocturnal temperature offset in the specified user unit.
    public func formattedTemperatureOffset(unit: TemperatureUnit) -> String {
        unit.formatDelta(temperatureDeviation)
    }

    @Published public private(set) var hypnogramEpochs: [HypnogramEpoch] = []
    @Published public private(set) var isUsingHardwareStages: Bool = false
    @Published public var selectedEpoch: HypnogramEpoch? = nil

    /// Convenience alias indicating whether the rendered hypnogram came directly from hardware stage packets (`0x4B`/`0x4E`/`0x5A`).
    public var usedHardwareHypnogram: Bool { isUsingHardwareStages }

    /// Overnight data source pill state aligned with `usedHardwareHypnogram`.
    public var overnightDataSource: OvernightDataSource? {
        hasSleepSession ? OvernightDataSource(isHardwareBurst: usedHardwareHypnogram) : nil
    }

    /// Total time in bed (sum of all 4 sleep stages, falling back to `durationSeconds`).
    public var totalTimeInBedSeconds: Int {
        let stageSum = deepSleepSeconds + remSleepSeconds + lightSleepSeconds + awakeSeconds
        return stageSum > 0 ? stageSum : durationSeconds
    }

    /// Percentage (`0...100`) of total time in bed spent in a given stage duration.
    public func stagePercentage(for stageSeconds: Int) -> Int {
        let total = totalTimeInBedSeconds
        guard total > 0, stageSeconds > 0 else { return 0 }
        return Int(round((Double(stageSeconds) / Double(total)) * 100.0))
    }

    public var deepSleepPercent: Int { stagePercentage(for: deepSleepSeconds) }
    public var remSleepPercent: Int { stagePercentage(for: remSleepSeconds) }
    public var lightSleepPercent: Int { stagePercentage(for: lightSleepSeconds) }
    public var awakePercent: Int { stagePercentage(for: awakeSeconds) }
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var hasSleepSession: Bool = false
    @Published public var lastErrorMessage: String? = nil

    // Historical Date Navigation
    @Published public var selectedDate: Date = Date()
    @Published public private(set) var selectedDateString: String
    @Published public private(set) var availableDates: [String] = []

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

    // MARK: - Dependencies

    private let database: DatabaseService
    private let diagnosticLogger: DiagnosticLogger
    private var loadGeneration: Int = 0
    private var loadedSessionId: String? = nil
    private var hasExplicitDateSelection: Bool = false

    // MARK: - Initialization

    public init(database: DatabaseService, diagnosticLogger: DiagnosticLogger = .shared) {
        self.database = database
        self.diagnosticLogger = diagnosticLogger
        self.selectedDateString = Self.formatDateString(Date())
    }

    // MARK: - Date Navigation

    public func selectDate(_ dateString: String) async {
        self.hasExplicitDateSelection = true
        self.selectedDateString = dateString
        if let parsed = Self.parseDateString(dateString) {
            self.selectedDate = parsed
        }
        await loadSleep(forDate: dateString)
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
            let nextIndex = idx + 1
            await selectDate(availableDates[nextIndex])
            if nextIndex == availableDates.count - 1 {
                self.hasExplicitDateSelection = false
            }
        } else if let next = availableDates.first(where: { $0 > selectedDateString }) {
            await selectDate(next)
            if next == availableDates.last {
                self.hasExplicitDateSelection = false
            }
        }
    }

    // MARK: - Data Loading

    /// Reloads the active sleep session and rebuilds the hypnogram timeline atomically.
    /// Preserves `selectedDateString` only when the user explicitly navigated to a historical date;
    /// otherwise follows newly synced `evaluationDate` (or the latest primary sleep episode).
    public func refresh(for evaluationDate: String? = nil) async {
        if hasExplicitDateSelection {
            await loadSleep(forDate: selectedDateString, fallbackToLatest: true)
        } else if let evaluationDate {
            await loadSleep(forDate: evaluationDate, fallbackToLatest: true)
        } else {
            await loadLatestSleep()
        }
    }

    public func loadLatestSleep() async {
        self.hasExplicitDateSelection = false
        await loadSleep(forDate: nil, fallbackToLatest: false)
    }

    public func loadSleep(forDate dateString: String?) async {
        await loadSleep(forDate: dateString, fallbackToLatest: false)
    }

    private func loadSleep(forDate dateString: String?, fallbackToLatest: Bool) async {
        loadGeneration &+= 1
        let generation = loadGeneration

        isLoading = true
        defer {
            if loadGeneration == generation {
                isLoading = false
            }
        }
        lastErrorMessage = nil

        do {
            // 1. Perform all SQLite fetches into local state BEFORE mutating any @Published properties.
            let allEpisodes = try await database.fetchAllSleepEpisodes()
            let uniqueDates = Set(allEpisodes.map { episode -> String in
                let wakeDate = Date(timeIntervalSince1970: Double(episode.endTime) / 1000.0)
                return Self.formatDateString(wakeDate)
            })
            let sortedDates = uniqueDates.sorted()

            var resolvedEpisode: SleepEpisodeRecord?
            var resolvedExplicitDate: String? = dateString
            if let dateString {
                resolvedEpisode = try await database.fetchSleepEpisode(forDate: dateString)
                if resolvedEpisode == nil && fallbackToLatest {
                    resolvedEpisode = try await database.fetchLatestSleepEpisode()
                    resolvedExplicitDate = nil
                }
            } else {
                resolvedEpisode = try await database.fetchLatestSleepEpisode()
            }

            if let episode = resolvedEpisode {
                let wakeDate = Date(timeIntervalSince1970: Double(episode.endTime) / 1000.0)
                let wakeDateStr = resolvedExplicitDate ?? Self.formatDateString(wakeDate)
                let parsedWakeDate = Self.parseDateString(wakeDateStr) ?? wakeDate
                let evaluation = try? await database.fetchDailyEvaluation(for: wakeDateStr)
                let hypnogramResult = await buildHypnogramData(for: episode)
                let spo2Samples = (try? await database.fetchSpO2Samples(from: episode.startTime, to: episode.endTime)) ?? []

                // Discard stale async completions if a newer load started while awaiting SQLite.
                guard loadGeneration == generation else { return }

                // Resolve overnight SpO2 & Breathing Regularity (preferring persisted episode fields + sample max).
                let resolvedAverageSpO2: Double?
                let resolvedLowestSpO2: Double?
                let resolvedHighestSpO2: Double?
                let resolvedSpO2Count: Int
                let resolvedRegularityTier: BreathingRegularityTier?
                if let epAvg = episode.averageSpO2 {
                    resolvedAverageSpO2 = epAvg
                    resolvedLowestSpO2 = episode.lowestSpO2 ?? spo2Samples.map(\.spo2Percent).min()
                    resolvedHighestSpO2 = spo2Samples.map(\.spo2Percent).max()
                    resolvedSpO2Count = episode.spo2SampleCount ?? spo2Samples.count
                    resolvedRegularityTier = episode.breathingRegularityTier
                } else if let computedSpO2 = SignalProcessor.computeSpO2Summary(
                    samples: spo2Samples.map { ($0.timestamp, $0.spo2Percent) },
                    sleepDurationHours: Double(max(episode.durationSeconds, 3600)) / 3600.0
                ) {
                    resolvedAverageSpO2 = computedSpO2.averageSpO2
                    resolvedLowestSpO2 = computedSpO2.lowestSpO2
                    resolvedHighestSpO2 = computedSpO2.highestSpO2
                    resolvedSpO2Count = computedSpO2.sampleCount
                    resolvedRegularityTier = computedSpO2.regularityTier
                } else {
                    resolvedAverageSpO2 = nil
                    resolvedLowestSpO2 = nil
                    resolvedHighestSpO2 = nil
                    resolvedSpO2Count = 0
                    resolvedRegularityTier = nil
                }

                // Compute final score BEFORE committing so ScoreGaugeView never flashes a transient score/color.
                let finalScore: Int
                let finalTitle: String
                let finalContributors: SleepContributors?
                if let evaluation {
                    finalContributors = evaluation.sleepContributors
                    if let contrib = evaluation.sleepContributors {
                        finalScore = contrib.compositeScore
                        finalTitle = Theme.sleepTierTitle(for: contrib.compositeScore)
                    } else if evaluation.sleepScore > 0 {
                        finalScore = evaluation.sleepScore
                        finalTitle = Theme.sleepTierTitle(for: evaluation.sleepScore)
                    } else {
                        let computed = SignalProcessor.computeSleepScore(
                            durationSeconds: episode.durationSeconds,
                            efficiencyRatio: episode.efficiencyRatio,
                            deepSleepSeconds: episode.deepSleepSeconds,
                            remSleepSeconds: episode.remSleepSeconds
                        )
                        finalScore = computed
                        finalTitle = Theme.sleepTierTitle(for: computed)
                    }
                } else {
                    finalContributors = nil
                    let computed = SignalProcessor.computeSleepScore(
                        durationSeconds: episode.durationSeconds,
                        efficiencyRatio: episode.efficiencyRatio,
                        deepSleepSeconds: episode.deepSleepSeconds,
                        remSleepSeconds: episode.remSleepSeconds
                    )
                    finalScore = computed
                    finalTitle = Theme.sleepTierTitle(for: computed)
                }

                // Clear stale chart scrub selection whenever switching episodes or if outside new window.
                if loadedSessionId != episode.sessionId {
                    self.selectedEpoch = nil
                } else if let selected = self.selectedEpoch {
                    let startSec = Double(episode.startTime) / 1000.0
                    let endSec = Double(episode.endTime) / 1000.0 + 300.0
                    let selSec = selected.timestamp.timeIntervalSince1970
                    if selSec < startSec || selSec > endSec {
                        self.selectedEpoch = nil
                    }
                }
                self.loadedSessionId = episode.sessionId

                // 2. Single atomic synchronous @MainActor commit (zero multi-frame flicker).
                self.availableDates = sortedDates
                self.selectedDateString = wakeDateStr
                self.selectedDate = parsedWakeDate
                self.durationSeconds = episode.durationSeconds
                let hours = episode.durationSeconds / 3600
                let minutes = (episode.durationSeconds % 3600) / 60
                self.durationString = "\(hours)h \(minutes)m"
                self.efficiencyRatio = episode.efficiencyRatio
                self.efficiencyPercentage = Int(round(episode.efficiencyRatio * 100.0))
                self.deepSleepSeconds = episode.deepSleepSeconds
                self.remSleepSeconds = episode.remSleepSeconds
                self.lightSleepSeconds = episode.lightSleepSeconds
                self.awakeSeconds = episode.awakeSeconds
                self.lowestHeartRate = episode.lowestHeartRate
                self.averageHeartRate = episode.averageHeartRate
                self.averageRmssd = episode.averageRmssd
                self.temperatureDeviation = episode.temperatureDeviation
                self.averageSpO2 = resolvedAverageSpO2
                self.lowestSpO2 = resolvedLowestSpO2
                self.highestSpO2 = resolvedHighestSpO2
                self.spo2SampleCount = resolvedSpO2Count
                self.breathingRegularityTier = resolvedRegularityTier
                self.sleepScore = finalScore
                self.sleepTitle = finalTitle
                self.sleepContributors = finalContributors
                self.hypnogramEpochs = hypnogramResult.epochs
                self.isUsingHardwareStages = hypnogramResult.isHardware
                self.hasSleepSession = true
            } else {
                guard loadGeneration == generation else { return }
                self.selectedEpoch = nil
                self.loadedSessionId = nil
                self.availableDates = sortedDates
                self.hasSleepSession = false
                self.sleepScore = 0
                self.sleepTitle = "Pair Ring to Begin"
                self.sleepContributors = nil
                self.averageSpO2 = nil
                self.lowestSpO2 = nil
                self.highestSpO2 = nil
                self.spo2SampleCount = 0
                self.breathingRegularityTier = nil
                self.hypnogramEpochs = []
                self.isUsingHardwareStages = false
            }
        } catch {
            guard loadGeneration == generation else { return }
            self.selectedEpoch = nil
            self.hasSleepSession = false
            self.averageSpO2 = nil
            self.lowestSpO2 = nil
            self.highestSpO2 = nil
            self.spo2SampleCount = 0
            self.breathingRegularityTier = nil
            self.lastErrorMessage = "Failed to load sleep data: \(error.localizedDescription)"
            diagnosticLogger.logAsync(.app, level: .error, "SleepViewModel.loadSleep failed: \(error.localizedDescription)")
        }
    }

    public func applyEpisode(_ episode: SleepEpisodeRecord) {
        self.durationSeconds = episode.durationSeconds
        let hours = episode.durationSeconds / 3600
        let minutes = (episode.durationSeconds % 3600) / 60
        self.durationString = "\(hours)h \(minutes)m"

        self.efficiencyRatio = episode.efficiencyRatio
        self.efficiencyPercentage = Int(round(episode.efficiencyRatio * 100.0))

        self.deepSleepSeconds = episode.deepSleepSeconds
        self.remSleepSeconds = episode.remSleepSeconds
        self.lightSleepSeconds = episode.lightSleepSeconds
        self.awakeSeconds = episode.awakeSeconds

        self.lowestHeartRate = episode.lowestHeartRate
        self.averageHeartRate = episode.averageHeartRate
        self.averageRmssd = episode.averageRmssd
        self.temperatureDeviation = episode.temperatureDeviation
        self.averageSpO2 = episode.averageSpO2
        self.lowestSpO2 = episode.lowestSpO2
        self.highestSpO2 = nil
        self.spo2SampleCount = episode.spo2SampleCount ?? 0
        self.breathingRegularityTier = episode.breathingRegularityTier

        // Calculate deterministic sleep score
        let score = SignalProcessor.computeSleepScore(
            durationSeconds: episode.durationSeconds,
            efficiencyRatio: episode.efficiencyRatio,
            deepSleepSeconds: episode.deepSleepSeconds,
            remSleepSeconds: episode.remSleepSeconds
        )
        self.sleepScore = score
        self.sleepTitle = Theme.sleepTierTitle(for: score)
    }

    private func buildHypnogramData(for episode: SleepEpisodeRecord) async -> (epochs: [HypnogramEpoch], isHardware: Bool) {
        // Render persisted 5-minute (300s) sleep stages directly when available.
        // Mark hardware status strictly from sessionId so Gen 3 synthesized heuristic sessions are labeled honestly.
        if let persistedStages = episode.sleepStages, !persistedStages.isEmpty {
            let startSeconds = Double(episode.startTime) / 1000.0
            let epochs = persistedStages.enumerated().map { index, stage in
                let timestamp = Date(timeIntervalSince1970: startSeconds + Double(index) * 300.0)
                return HypnogramEpoch(
                    id: "\(episode.sessionId)-\(index)",
                    timestamp: timestamp,
                    stage: stage
                )
            }
            return (epochs, !episode.sessionId.hasPrefix("heuristic_sleep_"))
        }

        // Fallback: heuristic stage classification when hardware sleep stages are absent/empty.
        do {
            let samples = try await database.fetchBiometrics(
                from: episode.startTime,
                to: episode.endTime
            )

            let baselineRhr = episode.averageHeartRate > 0 ? episode.averageHeartRate : 60.0
            var epochs: [HypnogramEpoch] = []
            epochs.reserveCapacity(samples.count)
            for (index, sample) in samples.enumerated() {
                let date = Date(timeIntervalSince1970: Double(sample.timestamp) / 1000.0)
                let stage = SignalProcessor.classifySleepStageHeuristic(
                    heartRateBpm: sample.heartRateBpm,
                    baselineRhr: baselineRhr,
                    motionIntensity: sample.motionIntensity
                )
                epochs.append(
                    HypnogramEpoch(
                        id: "\(episode.sessionId)-fallback-\(sample.timestamp)-\(index)",
                        timestamp: date,
                        stage: stage
                    )
                )
            }
            return (epochs, false)
        } catch {
            diagnosticLogger.logAsync(.app, level: .warning, "SleepViewModel.buildHypnogramData fallback query failed: \(error.localizedDescription)")
            return ([], false)
        }
    }

    public func setDirectEpochs(_ epochs: [HypnogramEpoch], isHardware: Bool = false) {
        self.hypnogramEpochs = epochs
        self.isUsingHardwareStages = isHardware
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
