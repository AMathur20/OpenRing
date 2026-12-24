import Foundation
import SwiftUI
import OpenRingCore
import OpenRingStorage
import OpenRingAI
#if canImport(UIKit)
import UIKit
#endif

/// MainActor-isolated ViewModel coordinating Tab 3: Live Workout Tracking (`0x22`/`0x73`) & Workout History (`v0.8`).
@MainActor
public final class WorkoutViewModel: ObservableObject {

    // MARK: - BLE & Stream State

    @Published public private(set) var bleState: BLEConnectionState = .disconnected
    @Published public private(set) var ringBattery: Int? = nil
    @Published public private(set) var isRingCharging: Bool = false
    @Published public private(set) var workoutStreamState: WorkoutStreamState = .idle

    public var isConnectedAndAuthenticated: Bool {
        bleState == .connected(authenticated: true)
    }

    public var isConnected: Bool {
        if case .connected = bleState { return true }
        return false
    }

    // MARK: - Live Session State

    @Published public var selectedActivityType: WorkoutActivityType = .running
    @Published public private(set) var activeSession: WorkoutSessionRecord? = nil
    @Published public private(set) var liveSamples: [WorkoutHRSampleRecord] = []
    @Published public private(set) var currentBpm: Int? = nil
    @Published public private(set) var currentZone: HeartRateZone? = nil
    @Published public private(set) var lastSampleTimestamp: Date? = nil
    @Published public private(set) var elapsedActiveSeconds: Int = 0
    @Published public private(set) var liveAverageHeartRate: Double = 0.0
    @Published public private(set) var liveMaxHeartRate: Int = 0
    @Published public private(set) var liveMinHeartRate: Int = 0
    @Published public private(set) var liveZoneBreakdown: HRZoneBreakdown = .zero
    @Published public private(set) var liveEstimatedCalories: Double = 0.0
    @Published public private(set) var activeMaxHeartRateUsed: Int = HeartRateZonePreference.effectiveMaxHeartRate
    @Published public private(set) var isStartingWorkout: Bool = false
    @Published public var keepScreenAwake: Bool = false {
        didSet { syncIdleTimer() }
    }
    @Published public var errorMessage: String? = nil

    public var isWorkoutActive: Bool {
        guard let session = activeSession else { return false }
        return session.status != .completed
    }

    public var isPaused: Bool {
        activeSession?.status == .paused
    }

    public var isReconnecting: Bool {
        isWorkoutActive && workoutStreamState == .reconnecting
    }

    public var isShortSession: Bool {
        elapsedActiveSeconds < 60
    }

    // MARK: - Crash Recovery State

    @Published public private(set) var recoverableSession: WorkoutSessionRecord? = nil

    // MARK: - Historical Workouts & Date Navigation

    @Published public private(set) var workoutsForSelectedDate: [WorkoutSessionRecord] = []
    @Published public private(set) var recentWorkouts: [WorkoutSessionRecord] = []
    @Published public private(set) var availableDates: [String] = []
    @Published public private(set) var selectedDateString: String
    @Published public private(set) var isLoadingHistory: Bool = false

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

    // MARK: - Dependencies & Internal Timers

    private let database: DatabaseService
    private let bleEngine: BLEEngine?
    private let inferenceService: LLMInferenceService?
    private let diagnosticLogger: DiagnosticLogger

    private var pendingCheckpointSamples: [WorkoutHRSampleRecord] = []
    private var lastCheckpointDate: Date = .distantPast
    private var tickTask: Task<Void, Never>?
    private var isForeground: Bool = true
    private var isWorkoutsTabVisible: Bool = false
    private var hasExplicitDateSelection: Bool = false
    private var restingHeartRateForCalories: Double = 60.0

    // MARK: - Initialization

    public init(
        database: DatabaseService,
        bleEngine: BLEEngine? = nil,
        inferenceService: LLMInferenceService? = nil,
        diagnosticLogger: DiagnosticLogger = .shared
    ) {
        self.database = database
        self.bleEngine = bleEngine
        self.inferenceService = inferenceService
        self.diagnosticLogger = diagnosticLogger
        self.selectedDateString = DateNavigationHeader.formatDate(Date())
    }

    deinit {
        tickTask?.cancel()
        #if canImport(UIKit)
        Task { @MainActor in
            UIApplication.shared.isIdleTimerDisabled = false
        }
        #endif
    }

    // MARK: - BLE Fan-Out Updates (Called by MainTabView)

    public func updateBLEState(_ state: BLEConnectionState, battery: Int? = nil) {
        let wasConnected = isConnected
        self.bleState = state
        if let battery {
            self.ringBattery = battery
        }
        if !isConnected {
            self.isRingCharging = false
            if wasConnected && isWorkoutActive {
                Task { [weak self] in
                    await self?.checkpointNow()
                }
            }
        }
    }

    public func updateTelemetry(_ telemetry: RingTelemetry) {
        if let battery = telemetry.batteryPercent {
            self.ringBattery = battery
        }
    }

    public func updateChargingState(_ isCharging: Bool) {
        self.isRingCharging = isConnected ? isCharging : false
    }

    public func updateWorkoutStreamState(_ state: WorkoutStreamState) {
        self.workoutStreamState = state
        if case .failed(let message) = state, isWorkoutActive {
            self.errorMessage = "Workout stream issue: \(message)"
        }
    }

    // MARK: - Lifecycle & Screen-Awake Guard

    public func setWorkoutsTabVisible(_ visible: Bool) {
        self.isWorkoutsTabVisible = visible
        syncIdleTimer()
    }

    public func handleScenePhaseChanged(isForeground: Bool) async {
        self.isForeground = isForeground
        syncIdleTimer()
        if !isForeground && isWorkoutActive {
            await checkpointNow()
        }
    }

    private func syncIdleTimer() {
        #if canImport(UIKit)
        let shouldKeepAwake = isForeground && isWorkoutsTabVisible && isWorkoutActive && !isPaused && keepScreenAwake
        UIApplication.shared.isIdleTimerDisabled = shouldKeepAwake
        #endif
    }

    // MARK: - Live Workout Lifecycle

    /// Starts a new live workout session using Gen 3 `0x22` Exercise HR streaming.
    public func startWorkout(
        activityType: WorkoutActivityType? = nil,
        maxHeartRate: Int? = nil
    ) async {
        guard !isWorkoutActive, !isStartingWorkout else { return }

        let chosenType = activityType ?? selectedActivityType
        self.selectedActivityType = chosenType
        self.errorMessage = nil

        if let engine = bleEngine {
            guard isConnectedAndAuthenticated else {
                self.errorMessage = "Connect and authenticate your Oura Ring in Settings to start a live workout."
                return
            }
            self.isStartingWorkout = true
            do {
                try await engine.startWorkoutHRStream()
            } catch {
                self.isStartingWorkout = false
                self.errorMessage = error.localizedDescription
                return
            }
            self.isStartingWorkout = false
        }

        let resolvedMaxHr = maxHeartRate ?? HeartRateZonePreference.effectiveMaxHeartRate
        self.activeMaxHeartRateUsed = resolvedMaxHr
        if let latestEval = try? await database.fetchLatestDailyEvaluation(before: nil), latestEval.rhrBaseline > 35.0 {
            self.restingHeartRateForCalories = latestEval.rhrBaseline
        } else {
            self.restingHeartRateForCalories = 60.0
        }

        let now = Date()
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let session = WorkoutSessionRecord(
            sessionId: "workout_\(nowMs)",
            activityType: chosenType,
            status: .active,
            startTime: nowMs,
            endTime: nil,
            activeDurationSeconds: 0,
            pausedDurationSeconds: 0,
            pauseIntervals: [],
            maxHrUsed: resolvedMaxHr,
            averageHeartRate: 0.0,
            maxHeartRate: 0,
            minHeartRate: 0,
            sampleCount: 0,
            zoneBreakdown: .zero,
            estimatedCalories: 0.0,
            source: bleEngine != nil ? "live_0x22" : "mock_0x22",
            notes: nil,
            lastCheckpointedAt: nowMs
        )

        do {
            try await database.saveWorkoutSession(session)
        } catch {
            if let engine = bleEngine {
                await engine.stopWorkoutHRStream()
            }
            self.errorMessage = "Failed to initialize workout storage: \(error.localizedDescription)"
            return
        }

        self.activeSession = session
        self.recoverableSession = nil
        self.liveSamples = []
        self.pendingCheckpointSamples = []
        self.currentBpm = nil
        self.currentZone = nil
        self.lastSampleTimestamp = nil
        self.elapsedActiveSeconds = 0
        self.liveAverageHeartRate = 0.0
        self.liveMaxHeartRate = 0
        self.liveMinHeartRate = 0
        self.liveZoneBreakdown = .zero
        self.liveEstimatedCalories = 0.0
        self.lastCheckpointDate = now

        await inferenceService?.setWorkoutActive(true)
        syncIdleTimer()
        startTickTimer()

        diagnosticLogger.logAsync(
            .app,
            level: .info,
            "Started live workout sessionId=\(session.sessionId) type=\(chosenType.rawValue) maxHR=\(resolvedMaxHr)"
        )
    }

    /// Consumes a live heart rate sample from `BLEEngine.liveHeartRateSamples` (or unit tests).
    public func ingestLiveSample(_ sample: LiveHeartRateSample) {
        guard let session = activeSession, session.status == .active else { return }
        guard sample.bpm > 0 else { return }

        let zone = SignalProcessor.classifyHeartRateZone(bpm: sample.bpm, maxHeartRate: activeMaxHeartRateUsed)
        let tsMs = Int64((sample.timestamp.timeIntervalSince1970 * 1000.0).rounded())
        let record = WorkoutHRSampleRecord(
            sessionId: session.sessionId,
            timestampMs: tsMs,
            heartRateBpm: Double(sample.bpm),
            ibiMs: sample.ibiMs.map { Int($0) },
            signalQuality: sample.signalQuality,
            hrZone: zone.rawValue
        )

        self.liveSamples.append(record)
        self.pendingCheckpointSamples.append(record)
        self.currentBpm = sample.bpm
        self.currentZone = zone
        self.lastSampleTimestamp = sample.timestamp

        recomputeLiveMetrics(at: Date())

        if pendingCheckpointSamples.count >= 15 {
            Task { [weak self] in
                await self?.checkpointNow()
            }
        }
    }

    /// Pauses the active workout and flushes an immediate WAL checkpoint.
    public func pauseWorkout() async {
        guard let session = activeSession, session.status == .active else { return }
        let now = Date()
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        var intervals = session.pauseIntervals
        intervals.append(WorkoutPauseInterval(pausedAtMs: nowMs, resumedAtMs: nil))

        self.activeSession = buildSnapshot(
            from: session,
            status: .paused,
            pauseIntervals: intervals,
            referenceMs: nowMs,
            endTime: nil
        )
        recomputeLiveMetrics(at: now)
        syncIdleTimer()
        await checkpointNow()
    }

    /// Resumes a paused workout and flushes an immediate WAL checkpoint.
    public func resumeWorkout() async {
        guard let session = activeSession, session.status == .paused else { return }
        let now = Date()
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        var intervals = session.pauseIntervals
        if let last = intervals.last, last.resumedAtMs == nil {
            intervals[intervals.count - 1] = WorkoutPauseInterval(
                pausedAtMs: last.pausedAtMs,
                resumedAtMs: max(last.pausedAtMs, nowMs)
            )
        }

        self.activeSession = buildSnapshot(
            from: session,
            status: .active,
            pauseIntervals: intervals,
            referenceMs: nowMs,
            endTime: nil
        )
        recomputeLiveMetrics(at: now)
        syncIdleTimer()
        await checkpointNow()
    }

    /// Completes or discards the active workout, turning off the ring's green LED (`2F 03 22 03 00`).
    @discardableResult
    public func finishWorkout(discard: Bool = false) async -> WorkoutSessionRecord? {
        guard let session = activeSession else { return nil }

        tickTask?.cancel()
        tickTask = nil
        keepScreenAwake = false
        syncIdleTimer()

        if let engine = bleEngine {
            await engine.stopWorkoutHRStream()
        }
        await inferenceService?.setWorkoutActive(false)

        if discard {
            try? await database.deleteWorkoutSession(sessionId: session.sessionId)
            clearActiveSessionState()
            await refreshHistory()
            diagnosticLogger.logAsync(.app, level: .info, "Discarded workout sessionId=\(session.sessionId)")
            return nil
        }

        let now = Date()
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        var intervals = session.pauseIntervals
        if let last = intervals.last, last.resumedAtMs == nil {
            intervals[intervals.count - 1] = WorkoutPauseInterval(
                pausedAtMs: last.pausedAtMs,
                resumedAtMs: max(last.pausedAtMs, nowMs)
            )
        }

        let finalSession = buildSnapshot(
            from: session,
            status: .completed,
            pauseIntervals: intervals,
            referenceMs: nowMs,
            endTime: nowMs
        )

        let samplesToFlush = pendingCheckpointSamples
        do {
            try await database.checkpointWorkoutSession(finalSession, newSamples: samplesToFlush)
        } catch {
            self.errorMessage = "Failed to save completed workout: \(error.localizedDescription)"
            diagnosticLogger.logAsync(.app, level: .error, "finishWorkout save failed: \(error.localizedDescription)")
        }

        let completedDateStr = DateNavigationHeader.formatDate(
            Date(timeIntervalSince1970: Double(finalSession.startTime) / 1000.0)
        )
        clearActiveSessionState()
        self.hasExplicitDateSelection = true
        await refreshHistory(forDate: completedDateStr)
        diagnosticLogger.logAsync(
            .app,
            level: .info,
            "Completed workout sessionId=\(finalSession.sessionId) activeSec=\(finalSession.activeDurationSeconds) avgHR=\(Int(round(finalSession.averageHeartRate))) kcal=\(Int(round(finalSession.estimatedCalories)))"
        )
        return finalSession
    }

    /// Flushes buffered HR samples and updated summary statistics atomically into SQLite WAL.
    public func checkpointNow() async {
        guard let session = activeSession, session.status != .completed else { return }
        let now = Date()
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let snapshot = buildSnapshot(
            from: session,
            status: session.status,
            pauseIntervals: session.pauseIntervals,
            referenceMs: nowMs,
            endTime: nil
        )
        self.activeSession = snapshot
        let samplesToFlush = pendingCheckpointSamples
        do {
            try await database.checkpointWorkoutSession(snapshot, newSamples: samplesToFlush)
            if samplesToFlush.count <= pendingCheckpointSamples.count {
                pendingCheckpointSamples.removeFirst(samplesToFlush.count)
            } else {
                pendingCheckpointSamples.removeAll()
            }
            lastCheckpointDate = now
        } catch {
            diagnosticLogger.logAsync(.app, level: .warning, "Workout checkpoint failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Crash / Unfinished Session Recovery

    /// Queries SQLite for any unfinished (`active`/`paused`) workout left over from a prior termination.
    public func checkForRecoverableSession() async {
        guard !isWorkoutActive else {
            self.recoverableSession = nil
            return
        }
        do {
            self.recoverableSession = try await database.fetchActiveWorkoutSession()
        } catch {
            diagnosticLogger.logAsync(.app, level: .warning, "checkForRecoverableSession failed: \(error.localizedDescription)")
        }
    }

    /// Resumes an unfinished workout recovered from SQLite after app relaunch.
    public func resumeRecoveredSession() async {
        guard let recovered = recoverableSession else { return }
        self.errorMessage = nil

        if let engine = bleEngine, isConnectedAndAuthenticated {
            do {
                try await engine.startWorkoutHRStream()
            } catch {
                self.errorMessage = "Resumed locally — live stream warning: \(error.localizedDescription)"
            }
        }

        let loadedSamples = (try? await database.fetchWorkoutHRSamples(sessionId: recovered.sessionId)) ?? []
        self.activeSession = recovered
        self.selectedActivityType = recovered.activityType
        self.activeMaxHeartRateUsed = recovered.maxHrUsed
        self.liveSamples = loadedSamples
        self.pendingCheckpointSamples = []
        if let lastSample = loadedSamples.last {
            self.currentBpm = Int(round(lastSample.heartRateBpm))
            self.currentZone = SignalProcessor.classifyHeartRateZone(
                bpm: Int(round(lastSample.heartRateBpm)),
                maxHeartRate: recovered.maxHrUsed
            )
            self.lastSampleTimestamp = Date(timeIntervalSince1970: Double(lastSample.timestampMs) / 1000.0)
        }
        self.recoverableSession = nil
        recomputeLiveMetrics(at: Date())

        await inferenceService?.setWorkoutActive(true)
        syncIdleTimer()
        startTickTimer()
    }

    /// Finalizes an unfinished recovered workout capped at its last checkpoint / HR sample timestamp
    /// so offline termination time is never inflated into workout duration.
    public func saveRecoveredSessionAsCompleted() async {
        guard let recovered = recoverableSession else { return }
        let loadedSamples = (try? await database.fetchWorkoutHRSamples(sessionId: recovered.sessionId)) ?? []
        let lastSampleMs = loadedSamples.last?.timestampMs ?? recovered.startTime
        let cappedEndMs = max(recovered.startTime, max(recovered.lastCheckpointedAt, lastSampleMs))

        var intervals = recovered.pauseIntervals
        if let last = intervals.last, last.resumedAtMs == nil {
            intervals[intervals.count - 1] = WorkoutPauseInterval(
                pausedAtMs: last.pausedAtMs,
                resumedAtMs: max(last.pausedAtMs, cappedEndMs)
            )
        }

        let durations = Self.computeDurations(
            startTimeMs: recovered.startTime,
            referenceMs: cappedEndMs,
            pauseIntervals: intervals
        )
        let summary = Self.computeSampleMetrics(
            samples: loadedSamples,
            maxHeartRate: recovered.maxHrUsed,
            activeDurationSeconds: durations.activeSeconds,
            restingHeartRate: restingHeartRateForCalories,
            fallbackMet: recovered.activityType.fallbackMet
        )

        let finalized = WorkoutSessionRecord(
            sessionId: recovered.sessionId,
            activityType: recovered.activityType,
            status: .completed,
            startTime: recovered.startTime,
            endTime: cappedEndMs,
            activeDurationSeconds: durations.activeSeconds,
            pausedDurationSeconds: durations.pausedSeconds,
            pauseIntervals: intervals,
            maxHrUsed: recovered.maxHrUsed,
            averageHeartRate: summary.avgHr,
            maxHeartRate: summary.maxHr,
            minHeartRate: summary.minHr,
            sampleCount: loadedSamples.count,
            zoneBreakdown: summary.zones,
            estimatedCalories: summary.calories,
            source: recovered.source,
            notes: recovered.notes,
            lastCheckpointedAt: cappedEndMs
        )

        do {
            try await database.saveWorkoutSession(finalized)
        } catch {
            self.errorMessage = "Failed to finalize recovered workout: \(error.localizedDescription)"
        }
        await bleEngine?.ensureExerciseHRStopped()
        self.recoverableSession = nil
        await refreshHistory()
    }

    /// Discards an unfinished recovered workout and sends defensive LED-off to the ring.
    public func discardRecoveredSession() async {
        guard let recovered = recoverableSession else { return }
        try? await database.deleteWorkoutSession(sessionId: recovered.sessionId)
        await bleEngine?.ensureExerciseHRStopped()
        self.recoverableSession = nil
        await refreshHistory()
    }

    // MARK: - Historical Browsing & Detail Loading

    public func refreshHistory(forDate dateString: String? = nil) async {
        isLoadingHistory = true
        defer { isLoadingHistory = false }

        do {
            let dates = try await database.fetchWorkoutAvailableDates()
            let allCompleted = try await database.fetchAllWorkoutSessions(includeIncomplete: false)
            self.availableDates = dates
            self.recentWorkouts = allCompleted

            let resolvedDate: String
            if let explicit = dateString {
                resolvedDate = explicit
            } else if hasExplicitDateSelection && dates.contains(selectedDateString) {
                resolvedDate = selectedDateString
            } else if let latest = dates.last {
                resolvedDate = latest
            } else {
                resolvedDate = DateNavigationHeader.formatDate(Date())
            }

            self.selectedDateString = resolvedDate
            self.workoutsForSelectedDate = try await database.fetchWorkoutSessions(
                forDate: resolvedDate,
                includeIncomplete: false
            )
        } catch {
            self.errorMessage = "Failed to load workouts: \(error.localizedDescription)"
            diagnosticLogger.logAsync(.app, level: .error, "WorkoutViewModel.refreshHistory failed: \(error.localizedDescription)")
        }
    }

    public func selectDate(_ dateString: String) async {
        self.hasExplicitDateSelection = true
        self.selectedDateString = dateString
        await refreshHistory(forDate: dateString)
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

    public func fetchSamples(for sessionId: String) async -> [WorkoutHRSampleRecord] {
        (try? await database.fetchWorkoutHRSamples(sessionId: sessionId)) ?? []
    }

    public func deleteWorkout(sessionId: String) async {
        do {
            try await database.deleteWorkoutSession(sessionId: sessionId)
            await refreshHistory()
        } catch {
            self.errorMessage = "Failed to delete workout: \(error.localizedDescription)"
        }
    }

    // MARK: - Internal Helpers

    private func startTickTimer() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { break }
                guard self.isWorkoutActive else { break }
                let now = Date()
                self.recomputeLiveMetrics(at: now)
                if now.timeIntervalSince(self.lastCheckpointDate) >= 15.0 {
                    await self.checkpointNow()
                }
            }
        }
    }

    private func clearActiveSessionState() {
        self.activeSession = nil
        self.liveSamples = []
        self.pendingCheckpointSamples = []
        self.currentBpm = nil
        self.currentZone = nil
        self.lastSampleTimestamp = nil
        self.elapsedActiveSeconds = 0
        self.liveAverageHeartRate = 0.0
        self.liveMaxHeartRate = 0
        self.liveMinHeartRate = 0
        self.liveZoneBreakdown = .zero
        self.liveEstimatedCalories = 0.0
    }

    private func recomputeLiveMetrics(at now: Date) {
        guard let session = activeSession else { return }
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let durations = Self.computeDurations(
            startTimeMs: session.startTime,
            referenceMs: nowMs,
            pauseIntervals: session.pauseIntervals
        )
        let metrics = Self.computeSampleMetrics(
            samples: liveSamples,
            maxHeartRate: activeMaxHeartRateUsed,
            activeDurationSeconds: durations.activeSeconds,
            restingHeartRate: restingHeartRateForCalories,
            fallbackMet: session.activityType.fallbackMet
        )
        self.elapsedActiveSeconds = durations.activeSeconds
        self.liveAverageHeartRate = metrics.avgHr
        self.liveMaxHeartRate = metrics.maxHr
        self.liveMinHeartRate = metrics.minHr
        self.liveZoneBreakdown = metrics.zones
        self.liveEstimatedCalories = metrics.calories
    }

    private func buildSnapshot(
        from session: WorkoutSessionRecord,
        status: WorkoutSessionStatus,
        pauseIntervals: [WorkoutPauseInterval],
        referenceMs: Int64,
        endTime: Int64?
    ) -> WorkoutSessionRecord {
        let durations = Self.computeDurations(
            startTimeMs: session.startTime,
            referenceMs: referenceMs,
            pauseIntervals: pauseIntervals
        )
        let metrics = Self.computeSampleMetrics(
            samples: liveSamples,
            maxHeartRate: activeMaxHeartRateUsed,
            activeDurationSeconds: durations.activeSeconds,
            restingHeartRate: restingHeartRateForCalories,
            fallbackMet: session.activityType.fallbackMet
        )
        return WorkoutSessionRecord(
            sessionId: session.sessionId,
            activityType: session.activityType,
            status: status,
            startTime: session.startTime,
            endTime: endTime,
            activeDurationSeconds: durations.activeSeconds,
            pausedDurationSeconds: durations.pausedSeconds,
            pauseIntervals: pauseIntervals,
            maxHrUsed: activeMaxHeartRateUsed,
            averageHeartRate: metrics.avgHr,
            maxHeartRate: metrics.maxHr,
            minHeartRate: metrics.minHr,
            sampleCount: liveSamples.count,
            zoneBreakdown: metrics.zones,
            estimatedCalories: metrics.calories,
            source: session.source,
            notes: session.notes,
            lastCheckpointedAt: referenceMs
        )
    }

    private static func computeDurations(
        startTimeMs: Int64,
        referenceMs: Int64,
        pauseIntervals: [WorkoutPauseInterval]
    ) -> (activeSeconds: Int, pausedSeconds: Int) {
        let totalElapsedMs = max(0, referenceMs - startTimeMs)
        var pausedMs: Int64 = 0
        for interval in pauseIntervals {
            let endMs = interval.resumedAtMs ?? referenceMs
            pausedMs += max(0, endMs - interval.pausedAtMs)
        }
        let clampedPausedMs = min(totalElapsedMs, pausedMs)
        let activeMs = max(0, totalElapsedMs - clampedPausedMs)
        return (Int(activeMs / 1000), Int(clampedPausedMs / 1000))
    }

    private static func computeSampleMetrics(
        samples: [WorkoutHRSampleRecord],
        maxHeartRate: Int,
        activeDurationSeconds: Int,
        restingHeartRate: Double,
        fallbackMet: Double
    ) -> (avgHr: Double, maxHr: Int, minHr: Int, zones: HRZoneBreakdown, calories: Double) {
        let validBpm = samples.map { Int(round($0.heartRateBpm)) }.filter { $0 > 0 }
        let avgHr = validBpm.isEmpty ? 0.0 : Double(validBpm.reduce(0, +)) / Double(validBpm.count)
        let maxHr = validBpm.max() ?? 0
        let minHr = validBpm.min() ?? 0

        let dist = SignalProcessor.accumulateHRZones(
            samples: samples.map { ($0.timestampMs, Int(round($0.heartRateBpm))) },
            maxHeartRate: maxHeartRate
        )
        let zones = HRZoneBreakdown(
            zone1Seconds: dist.zone1Seconds,
            zone2Seconds: dist.zone2Seconds,
            zone3Seconds: dist.zone3Seconds,
            zone4Seconds: dist.zone4Seconds,
            zone5Seconds: dist.zone5Seconds
        )
        let calories = SignalProcessor.estimateWorkoutActiveCalories(
            averageBpm: avgHr,
            durationSeconds: activeDurationSeconds,
            restingHeartRate: restingHeartRate,
            maxHeartRate: maxHeartRate,
            activityFallbackMet: fallbackMet
        )
        return (avgHr, maxHr, minHr, zones, calories)
    }

    // MARK: - Formatting Helpers

    public nonisolated static func formatElapsed(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let seconds = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    public nonisolated static func formatShortDuration(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        if clamped < 60 {
            return "\(clamped)s"
        }
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m"
    }
}
