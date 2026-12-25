import SwiftUI
import Charts
import OpenRingCore
import OpenRingStorage

/// Tab 1: Daily Readiness Dashboard View (DEC-018).
public struct ReadinessDashboardView: View {
    @ObservedObject public var viewModel: DashboardViewModel
    @AppStorage(TemperatureUnit.defaultsKey) private var temperatureUnitRaw: String = TemperatureUnit.fahrenheit.rawValue
    @AppStorage(DistanceUnit.defaultsKey) private var distanceUnitRaw: String = DistanceUnit.miles.rawValue
    @AppStorage(DailyStepGoalPreference.defaultsKey) private var dailyStepGoal: Int = DailyStepGoalPreference.defaultGoal
    private let observeBLE: Bool
    private let onNavigateToSettings: (() -> Void)?

    private var temperatureUnit: TemperatureUnit {
        TemperatureUnit(rawValue: temperatureUnitRaw) ?? .fahrenheit
    }

    private var distanceUnit: DistanceUnit {
        DistanceUnit(rawValue: distanceUnitRaw) ?? .miles
    }

    public init(
        viewModel: DashboardViewModel,
        observeBLE: Bool = true,
        onNavigateToSettings: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.observeBLE = observeBLE
        self.onNavigateToSettings = onNavigateToSettings
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Top BLE Ring Status, Quick Sync & Battery Banner
                    bleStatusBar

                    // Non-fatal database error banner
                    if let errorText = viewModel.lastErrorMessage {
                        errorBanner(errorText)
                    }

                    // Historical Date Stepper when multiple days exist
                    if viewModel.availableDates.count > 1 {
                        DateNavigationHeader(
                            selectedDateString: viewModel.selectedDateString,
                            availableDates: viewModel.availableDates,
                            canSelectPrevious: viewModel.canSelectPreviousDay,
                            canSelectNext: viewModel.canSelectNextDay,
                            previousAccessibilityLabel: "Previous day",
                            nextAccessibilityLabel: "Next day",
                            onSelectPrevious: { Task { await viewModel.selectPreviousDay() } },
                            onSelectNext: { Task { await viewModel.selectNextDay() } },
                            onSelectDate: { date in Task { await viewModel.selectDate(date) } }
                        )
                    }

                    let isSelectedDateToday = (viewModel.selectedDateString == DateNavigationHeader.formatDate(Date()))

                    if !viewModel.hasEvaluation {
                        if let activity = viewModel.dailyActivitySummary {
                            DailyStepsCard(summary: activity, distanceUnit: distanceUnit)
                        }
                        if let stress = viewModel.daytimeStressSummary, stress.validBucketCount > 0 || isSelectedDateToday {
                            DaytimeStressCard(summary: stress, isToday: isSelectedDateToday)
                        }
                        if viewModel.hasDaytimeTelemetry, let summary = viewModel.daytimeSummary {
                            daytimeVitalsCard(summary)
                        }
                        emptyStateCard
                    } else {
                        if let evalDate = viewModel.evaluationDate, viewModel.availableDates.count <= 1 {
                            HStack(spacing: 6) {
                                Image(systemName: "calendar")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                Text("Evaluation Date: \(evalDate)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }

                        // Central Radial Readiness Gauge
                        VStack(spacing: 10) {
                            ScoreGaugeView(
                                score: viewModel.readinessScore,
                                title: "Readiness",
                                subtitle: viewModel.readinessTierLabel,
                                size: 190,
                                lineWidth: 16
                            )

                            if let source = viewModel.overnightDataSource {
                                OvernightSourceBadge(source: source)
                            }
                        }
                        .padding(.top, 6)
                        .padding(.bottom, 12)

                        // 2x2 Grid of Physiological Metric Cards
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                            MetricDeltaCard(
                                title: "Resting HR",
                                iconName: "heart.fill",
                                valueString: "\(viewModel.rhrValue) bpm",
                                baselineString: "14d Base: \(viewModel.rhrBaseline) bpm",
                                deltaString: viewModel.rhrDeltaString,
                                status: viewModel.rhrStatus
                            )

                            MetricDeltaCard(
                                title: "HRV",
                                iconName: "waveform.path.ecg",
                                valueString: "\(viewModel.hrvValue) ms",
                                baselineString: "14d Base: \(viewModel.hrvBaseline) ms",
                                deltaString: viewModel.hrvDeltaString,
                                status: viewModel.hrvStatus
                            )

                            MetricDeltaCard(
                                title: "Temperature",
                                iconName: "thermometer.medium",
                                valueString: viewModel.formattedTemperatureDelta(unit: temperatureUnit),
                                baselineString: temperatureUnit.baselineZeroLabel,
                                deltaString: viewModel.tempStatusLabel,
                                status: viewModel.tempStatus
                            )

                            MetricDeltaCard(
                                title: "Sleep Efficiency",
                                iconName: "bed.double.fill",
                                valueString: "\(viewModel.sleepEfficiencyPct)%",
                                baselineString: "Target: ≥ 85%",
                                deltaString: viewModel.sleepEfficiencyDeltaLabel,
                                status: viewModel.sleepEfficiencyStatus
                            )
                        }

                        // Driver-Aware Autonomic Load Summary Card
                        autonomicSummaryCard

                        // DEC-024 Readiness Contributors Breakdown Card
                        if let contributors = viewModel.readinessContributors {
                            readinessContributorsCard(contributors)
                        }

                        // Daily Steps & Activity Summary (v0.7)
                        if let activity = viewModel.dailyActivitySummary {
                            DailyStepsCard(summary: activity, distanceUnit: distanceUnit)
                        }

                        // Stillness-Gated Daytime Stress Card (v0.9, DEC-005 Non-Diagnostic)
                        if let stress = viewModel.daytimeStressSummary, stress.validBucketCount > 0 || isSelectedDateToday {
                            DaytimeStressCard(summary: stress, isToday: isSelectedDateToday)
                        }

                        // Live Daytime Vitals (0x80 IBI & 0x46 Temp)
                        if viewModel.hasDaytimeTelemetry, let summary = viewModel.daytimeSummary {
                            daytimeVitalsCard(summary)
                        }

                        // Multi-Day Rolling Trend Charts (7d / 14d / 30d)
                        if !viewModel.trendEvaluations.isEmpty {
                            TrendChartsView(
                                evaluations: viewModel.trendEvaluations,
                                selectedRange: $viewModel.selectedTrendRange,
                                temperatureUnit: temperatureUnit,
                                activitySummaries: viewModel.trendActivitySummaries,
                                stressSummaries: viewModel.trendStressSummaries,
                                onRangeChanged: { newRange in
                                    Task { await viewModel.setTrendRange(newRange) }
                                }
                            )
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Readiness")
            .refreshable {
                await viewModel.refresh(for: viewModel.selectedDateString)
            }
            .task {
                if observeBLE {
                    viewModel.startObservingBLE()
                }
                await viewModel.refresh()
            }
            .onChange(of: dailyStepGoal) { _, newGoal in
                Task {
                    await viewModel.refreshDailyActivity(
                        forDate: viewModel.selectedDateString,
                        stepGoal: newGoal
                    )
                }
            }
        }
    }

    // MARK: - Subviews

    private var bleStatusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(bleStatusColor)
                .frame(width: 8, height: 8)

            Text(bleStatusTitle)
                .font(.caption)
                .fontWeight(.medium)
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            if viewModel.isConnected && viewModel.isRingCharging {
                HStack(spacing: 3) {
                    Image(systemName: viewModel.batteryPercent != nil ? "battery.100.bolt" : "bolt.fill")
                        .font(.caption2)
                        .foregroundColor(Theme.optimal)
                    Text(viewModel.batteryPercent.map { "\($0)% · Charging" } ?? "Charging")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(Theme.optimal)
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Theme.optimal.opacity(0.14))
                .cornerRadius(6)
                .fixedSize()
                .accessibilityLabel(viewModel.batteryPercent.map { "Battery \($0) percent, Charging" } ?? "Ring Charging")
            } else if let battery = viewModel.batteryPercent {
                HStack(spacing: 3) {
                    Image(systemName: batteryIcon(for: battery))
                        .font(.caption2)
                        .foregroundColor(battery > 20 ? .secondary : Theme.critical)
                    Text("\(battery)%")
                        .font(.caption2)
                        .fontWeight(.medium)
                        .foregroundColor(battery > 20 ? .secondary : Theme.critical)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Theme.tertiaryBackground)
                .cornerRadius(6)
                .fixedSize()
            }

            Spacer(minLength: 4)

            if viewModel.isConnected {
                Button {
                    Task { await viewModel.triggerSync() }
                } label: {
                    HStack(spacing: 4) {
                        if viewModel.isSyncing {
                            ProgressView()
                                .scaleEffect(0.65)
                            Text(viewModel.syncProgressText ?? "Syncing...")
                                .monospacedDigit()
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("Sync")
                        }
                    }
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.nominal.opacity(0.14))
                    .foregroundColor(Theme.nominal)
                    .clipShape(Capsule())
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isSyncing)
                .accessibilityLabel("Sync ring data and battery")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.secondaryBackground)
        .cornerRadius(10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ring connection status")
        .accessibilityValue(bleAccessibilityValue)
    }

    private func daytimeVitalsCard(_ summary: DaytimeBiometricsSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "sun.max.fill")
                    .foregroundColor(Theme.strain)
                Text("Live Daytime Vitals")
                    .font(.headline)
                    .foregroundColor(.primary)
                Spacer()
                Text(summary.dateString)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 12) {
                if let latestHR = summary.latestHeartRateBpm {
                    daytimeMetricTile(
                        title: "Latest HR",
                        value: "\(Int(round(latestHR))) bpm",
                        subtitle: "\(summary.sampleCount) samples"
                    )
                }

                if let avgHR = summary.averageHeartRateBpm {
                    daytimeMetricTile(
                        title: "Avg HR",
                        value: "\(Int(round(avgHR))) bpm",
                        subtitle: hrRangeSubtitle(summary)
                    )
                }

                if let temp = summary.latestTemperatureCelsius {
                    daytimeMetricTile(
                        title: "Skin Temp",
                        value: temperatureUnit.formatAbsolute(temp),
                        subtitle: "\(summary.temperatureSampleCount) readings"
                    )
                }
            }

            let sortedSamples = summary.samples.sorted { $0.timestamp < $1.timestamp }
            if sortedSamples.count >= 2 {
                Chart(sortedSamples) { sample in
                    let sampleDate = Date(timeIntervalSince1970: Double(sample.timestamp) / 1000.0)
                    LineMark(
                        x: .value("Time", sampleDate),
                        y: .value("HR", sample.heartRateBpm)
                    )
                    .foregroundStyle(Theme.critical)
                    .interpolationMethod(.monotone)

                    AreaMark(
                        x: .value("Time", sampleDate),
                        y: .value("HR", sample.heartRateBpm)
                    )
                    .foregroundStyle(Theme.critical.opacity(0.12))
                    .interpolationMethod(.monotone)
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisValueLabel {
                            if let date = value.as(Date.self) {
                                Text(date, format: .dateTime.hour().minute())
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .frame(height: 95)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Daytime heart rate timeline")
                .accessibilityValue("\(summary.sampleCount) heart rate samples")
            }
        }
        .padding(16)
        .background(Theme.secondaryBackground)
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
    }

    private func daytimeMetricTile(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.subheadline)
                .fontWeight(.bold)
                .foregroundColor(.primary)
            Text(subtitle)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.tertiaryBackground)
        .cornerRadius(10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue("\(value), \(subtitle)")
    }

    private func hrRangeSubtitle(_ summary: DaytimeBiometricsSummary) -> String {
        if let minHR = summary.minHeartRateBpm, let maxHR = summary.maxHeartRateBpm {
            return "\(Int(round(minHR)))–\(Int(round(maxHR))) bpm"
        }
        return "\(summary.sampleCount) samples"
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(Theme.critical)
            Text(message)
                .font(.footnote)
                .foregroundColor(Theme.critical)
            Spacer()
        }
        .padding(12)
        .background(Theme.critical.opacity(0.12))
        .cornerRadius(10)
    }

    private var emptyStateCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 44))
                .foregroundColor(.secondary)

            Text(viewModel.hasDaytimeTelemetry ? "Overnight Sleep Pending" : "No Telemetry Synced Yet")
                .font(.headline)
                .foregroundColor(.primary)

            Text(emptyStateDescription)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)

            if viewModel.isConnected {
                Button {
                    Task { await viewModel.triggerSync() }
                } label: {
                    HStack(spacing: 8) {
                        if viewModel.isSyncing {
                            ProgressView()
                                .tint(.white)
                            Text(viewModel.syncProgressText ?? "Syncing...")
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("Sync Latest Data")
                        }
                    }
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(viewModel.isSyncing ? Theme.nominal.opacity(0.6) : Theme.nominal)
                    .foregroundColor(.white)
                    .cornerRadius(10)
                }
                .disabled(viewModel.isSyncing)
                .padding(.top, 4)
            } else if let onNavigateToSettings {
                Button {
                    onNavigateToSettings()
                } label: {
                    Label("Connect Ring in Settings", systemImage: "gearshape.fill")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Theme.nominal)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240)
        .padding(20)
        .background(Theme.secondaryBackground)
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
    }

    private var emptyStateDescription: String {
        if viewModel.hasDaytimeTelemetry {
            return "Daytime vitals are syncing above. Wear your Oura Ring overnight (≥ 3 hours) to compute your Readiness score and 14-day baselines."
        }
        if viewModel.isConnected {
            return "Your Oura Ring is connected. Sync your ring history to load biometrics and compute your Readiness score."
        }
        return "Connect your Oura Ring in Settings to sync biometrics and compute your Readiness score."
    }

    private var autonomicSummaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "bolt.heart")
                    .foregroundColor(tierColor(for: viewModel.readinessTier))
                Text("Autonomic Balance")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
            }

            Text(viewModel.autonomicSummaryText(unit: temperatureUnit))
                .font(.footnote)
                .foregroundColor(.secondary)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.secondaryBackground)
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
    }

    private func readinessContributorsCard(_ contributors: ReadinessContributors) -> some View {
        let recHours = viewModel.recoveryIndexHours ?? contributors.recoveryIndexHours
        let recDetail = recHours.map { Self.formatHoursAndMinutes($0) }

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Readiness Contributors")
                    .font(.headline)
                    .foregroundColor(.primary)
                Spacer()
                Text(contributors.tier.label)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(tierColor(for: contributors.tier))
                    .lineLimit(1)
            }

            VStack(spacing: 12) {
                contributorRow(title: "HRV Balance", score: contributors.hrvBalanceScore)
                contributorRow(title: "Resting HR", score: contributors.rhrScore)
                contributorRow(title: "Recovery Index", detail: recDetail, score: contributors.recoveryIndexScore)
                contributorRow(title: "Previous Night", score: contributors.previousNightSleepScore)
                contributorRow(title: "Sleep Balance", score: contributors.sleepBalanceScore)
                contributorRow(title: "Body Temp", score: contributors.temperatureScore)
                if let respScore = contributors.respiratoryRateScore {
                    contributorRow(title: "Respiratory Rate", score: respScore)
                }
            }
        }
        .padding(16)
        .background(Theme.secondaryBackground)
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Theme.cardBorder, lineWidth: 1)
        )
    }

    private func contributorRow(
        title: String,
        detail: String? = nil,
        score: Int
    ) -> some View {
        let clamped = min(max(score, 0), 100)
        let tier = ScoreTier(score: clamped)
        let color = tierColor(for: tier)
        let fraction = Double(clamped) / 100.0

        return VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if let detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(tier.label)
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.12))
                    .clipShape(Capsule())

                Text("\(clamped)")
                    .font(.subheadline)
                    .fontWeight(.bold)
                    .monospacedDigit()
                    .foregroundColor(.primary)
                    .frame(minWidth: 28, alignment: .trailing)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(color.opacity(0.18))
                        .frame(height: 6)
                    Capsule()
                        .fill(color)
                        .frame(width: geo.size.width * CGFloat(fraction), height: 6)
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue("\(clamped) out of 100, \(tier.label)\(detail.map { ", \($0)" } ?? "")")
    }

    private func tierColor(for tier: ScoreTier) -> Color {
        switch tier {
        case .optimal: return Theme.optimal
        case .good: return Theme.nominal
        case .fair: return Theme.strain
        case .payAttention: return Theme.critical
        }
    }

    private static func formatHoursAndMinutes(_ hours: Double) -> String {
        let totalMinutes = max(0, Int(round(hours * 60.0)))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    // MARK: - Computed Status Helpers

    private var bleStatusColor: Color {
        switch viewModel.bleState {
        case .connected(let authenticated): return authenticated ? Theme.optimal : Theme.strain
        case .connecting, .authenticating, .discoveringServices, .scanning: return Theme.strain
        case .error, .unauthorized, .unsupported, .poweredOff: return Theme.critical
        case .disconnected: return .secondary
        }
    }

    private var bleStatusTitle: String {
        switch viewModel.bleState {
        case .connected(let authenticated): return authenticated ? "Oura Ring Connected" : "Ring Connected (Unauthenticated)"
        case .connecting: return "Connecting to Ring..."
        case .authenticating: return "Authenticating Session..."
        case .discoveringServices: return "Discovering Services..."
        case .scanning: return "Scanning for Ring..."
        case .poweredOff: return "Bluetooth Powered Off"
        case .unauthorized: return "Bluetooth Unauthorized"
        case .unsupported: return "Bluetooth LE Unsupported"
        case .error(let msg): return "Error: \(msg)"
        case .disconnected: return "Ring Disconnected"
        }
    }

    private var bleAccessibilityValue: String {
        var parts = [bleStatusTitle]
        if let battery = viewModel.batteryPercent {
            parts.append("Battery \(battery) percent")
        }
        if viewModel.isConnected && viewModel.isRingCharging {
            parts.append("Charging")
        }
        if let progress = viewModel.syncProgressText {
            parts.append(progress)
        }
        return parts.joined(separator: ", ")
    }

    private func batteryIcon(for level: Int) -> String {
        switch level {
        case 75...100: return "battery.100"
        case 50..<75: return "battery.75"
        case 25..<50: return "battery.50"
        default: return "battery.25"
        }
    }
}
