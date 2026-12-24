import Foundation
import OpenRingCore

/// Read-only diagnostic report comparing OpenRing's computed sleep episodes and scores
/// against raw Gen 3 firmware sleep summaries (`0x49`, `0x4C`, `0x4F`, `0x58`, `0x76`),
/// raw 30-second `0x5A` hypnograms (pre-5-minute downsampling), and raw 30-second
/// `0x72`/`0x6A` nocturnal motion telemetry archived in `raw_ingestion_log`.
public struct SleepFirmwareAuditReport: Sendable, Equatable {
    public let formattedText: String
    public let nightCount: Int
    public let firmwareSummaryCount: Int
    public let rawPhaseBurstCount: Int

    public init(
        formattedText: String,
        nightCount: Int,
        firmwareSummaryCount: Int,
        rawPhaseBurstCount: Int
    ) {
        self.formattedText = formattedText
        self.nightCount = nightCount
        self.firmwareSummaryCount = firmwareSummaryCount
        self.rawPhaseBurstCount = rawPhaseBurstCount
    }
}

/// Builds a read-only `.txt` sleep accuracy and firmware comparison audit directly
/// from persisted `sleep_episodes`, `daily_evaluations`, `biometric_samples`, and
/// lossless `raw_ingestion_log` records without modifying any database state.
public enum SleepFirmwareAuditBuilder {
    private static let auditTags: [UInt8] = [0x42, 0x49, 0x4C, 0x4F, 0x58, 0x5A, 0x6A, 0x72, 0x76]
    private static let pageSize = 2000
    private static let phaseSummaryGroupingWindowMs: Int64 = 60_000
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private struct TimeSyncAnchor: Sendable {
        let id: Int64
        let ringDecisec: UInt32
        let unixSeconds: UInt32
    }

    private struct AnchoredMotionSample: Sendable {
        let timestampMs: Int64
        let intensity: Double
    }

    private struct FirmwareSummaryEntry: Sendable {
        let id: Int64
        let tag: UInt8
        let timestampMs: Int64
        let isAnchored: Bool
        let summaryLine: String
        let rawHex: String
    }

    private struct MutablePhaseBurst {
        let firstRecordId: Int64
        var summaryTimestampMs: Int64
        var isAnchored: Bool
        var chunksByIndex: [UInt8: SleepPhaseDataChunk] = [:]
        var bedtimeStartMs: Int64?
        var bedtimeEndMs: Int64?
    }

    private struct AnalyzedPhaseBurst {
        let summaryTimestampMs: Int64
        let isAnchored: Bool
        let chunkCount: Int
        let bedtimeStartMs: Int64?
        let bedtimeEndMs: Int64?
        let preBedtimeCapSlotCount: Int
        let slotCount: Int
        let deepSeconds: Int
        let remSeconds: Int
        let lightSeconds: Int
        let awakeSeconds: Int
        let unknownSeconds: Int
        let efficiencyPct: Double
        let latencyMinutes30s: Double?
        let wasoMinutes30s: Double
        let wakeTransitions30s: Int
        let wakeTransitionsPerHour30s: Double
        let briefAwakenings30s: Int
        let latencyMinutes5m: Double?
        let wakeTransitions5m: Int
        let wakeTransitionsPerHour5m: Double
    }

    /// Generates a complete read-only Sleep Firmware Audit report from `database`.
    public static func generateReport(
        from database: DatabaseService,
        timeZone: TimeZone = .current
    ) async throws -> SleepFirmwareAuditReport {
        // 1. Load persisted episodes & evaluations
        let episodes = try await database.fetchAllSleepEpisodes().sorted { $0.startTime < $1.startTime }
        let evaluations = try await database.fetchAllDailyEvaluations()
        var evaluationsByDate: [String: DailyEvaluationRecord] = [:]
        for eval in evaluations {
            evaluationsByDate[eval.evaluationDate] = eval
        }

        // Determine primary episode sessionId per wake date (matches DatabaseService precedence)
        var primarySessionByWakeDate: [String: String] = [:]
        let groupedByWakeDate = Dictionary(grouping: episodes) {
            DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: $0.endTime, timeZone: timeZone)
        }
        for (wakeDate, dateEpisodes) in groupedByWakeDate {
            let best = dateEpisodes.sorted { lhs, rhs in
                let lhsHeuristic = lhs.sessionId.hasPrefix("heuristic_sleep_")
                let rhsHeuristic = rhs.sessionId.hasPrefix("heuristic_sleep_")
                if lhsHeuristic != rhsHeuristic { return !lhsHeuristic }
                if lhs.durationSeconds != rhs.durationSeconds { return lhs.durationSeconds > rhs.durationSeconds }
                return lhs.endTime > rhs.endTime
            }.first
            if let best {
                primarySessionByWakeDate[wakeDate] = best.sessionId
            }
        }

        // 2. Collect all 0x42 time_sync anchors chronologically (so packets preceding first 0x42 can anchor to it)
        var anchors: [TimeSyncAnchor] = []
        var anchorAfterId: Int64 = 0
        while true {
            let page = try await database.fetchRawPacketsForReprocessing(tags: [0x42], afterId: anchorAfterId, limit: pageSize)
            guard !page.isEmpty else { break }
            for record in page {
                anchorAfterId = record.id
                guard let ringTs = record.ringTimestampDecisec else { continue }
                let (_, payload) = RingEvent.decodeEventBody(tag: 0x42, body: record.framePayload)
                if case .timeSync(let unixSeconds) = payload, unixSeconds > 0 {
                    anchors.append(TimeSyncAnchor(
                        id: record.id,
                        ringDecisec: UInt32(clamping: ringTs),
                        unixSeconds: unixSeconds
                    ))
                }
            }
            if page.count < pageSize { break }
        }

        // 3. Stream raw audit tags in ascending id order
        var firmwareEntries: [FirmwareSummaryEntry] = []
        var phaseBursts: [MutablePhaseBurst] = []
        var recentBedtimes: [(summaryTimestampMs: Int64, startMs: Int64, endMs: Int64)] = []
        var rawAcmMotion: [AnchoredMotionSample] = []
        var rawPeriodMotion: [AnchoredMotionSample] = []

        var activeAnchorIdx = 0
        var scanAfterId: Int64 = 0

        let dateTimeFormatter = makeFormatter(format: "yyyy-MM-dd HH:mm:ss", timeZone: timeZone)
        let shortDateTimeFormatter = makeFormatter(format: "yyyy-MM-dd HH:mm", timeZone: timeZone)

        while true {
            let page = try await database.fetchRawPacketsForReprocessing(
                tags: auditTags,
                afterId: scanAfterId,
                limit: pageSize
            )
            guard !page.isEmpty else { break }

            for record in page {
                scanAfterId = record.id

                // Advance anchor pointer to the latest 0x42 with id <= record.id (or anchors[0] if record precedes first 0x42)
                if !anchors.isEmpty {
                    while activeAnchorIdx + 1 < anchors.count && anchors[activeAnchorIdx + 1].id <= record.id {
                        activeAnchorIdx += 1
                    }
                }
                let anchor: TimeSyncAnchor? = anchors.isEmpty ? nil : anchors[activeAnchorIdx]
                let (resolvedMs, isAnchored) = resolveTimestampMs(record: record, anchor: anchor)

                let (_, payload) = RingEvent.decodeEventBody(tag: record.packetType, body: record.framePayload)
                let rawHex = formatFullHex(record.framePayload)

                switch record.packetType {
                case 0x42:
                    break

                case 0x49:
                    let summaryLine: String
                    if case .sleepSummary1(let s1) = payload {
                        let asleepMin = Double(s1.asleepEpochs30s) * 0.5
                        let awakeMin = Double(s1.awakeEpochs30s) * 0.5
                        let totalMin = Double(s1.totalSeconds) / 60.0
                        let effPct = s1.efficiencyRatio * 100.0
                        summaryLine = fmt(
                            "0x49 sleep_summary_1 | asleep=%u×30s (%.1fm / %@) | awake=%u×30s (%.1fm / %@) | total=%.1fm | eff=%.1f%%",
                            s1.asleepEpochs30s, asleepMin, formatMinutesHM(asleepMin),
                            s1.awakeEpochs30s, awakeMin, formatMinutesHM(awakeMin),
                            totalMin, effPct
                        )
                    } else {
                        summaryLine = "0x49 sleep_summary_1 [raw fallback, \(record.framePayload.count)B]"
                    }
                    firmwareEntries.append(FirmwareSummaryEntry(
                        id: record.id,
                        tag: 0x49,
                        timestampMs: resolvedMs,
                        isAnchored: isAnchored,
                        summaryLine: summaryLine,
                        rawHex: rawHex
                    ))

                case 0x4C:
                    let summaryLine: String
                    if case .sleepSummary2(let s2) = payload {
                        let stageDesc = s2.stageEpochs30s.enumerated().map { idx, count in
                            fmt("s%d=%u (%.1fm)", idx, count, Double(count) * 0.5)
                        }.joined(separator: ", ")
                        let bedHM = formatMinutesHM(Double(s2.totalBedMinutes))
                        summaryLine = fmt(
                            "0x4C sleep_summary_2 | stages30s=[%@] | totalBed=%um (%@) | lowestHR=%u bpm | effScore=%u | flags=0x%02X (%u) | avgRmssd=%u ms",
                            stageDesc,
                            s2.totalBedMinutes,
                            bedHM,
                            s2.lowestHeartRateBpm,
                            s2.efficiencyScore,
                            s2.flags,
                            s2.flags,
                            s2.averageRmssdMs
                        )
                    } else {
                        summaryLine = "0x4C sleep_summary_2 [raw fallback, \(record.framePayload.count)B]"
                    }
                    firmwareEntries.append(FirmwareSummaryEntry(
                        id: record.id,
                        tag: 0x4C,
                        timestampMs: resolvedMs,
                        isAnchored: isAnchored,
                        summaryLine: summaryLine,
                        rawHex: rawHex
                    ))

                case 0x4F:
                    let summaryLine: String
                    if case .sleepSummary3(let s3) = payload {
                        let byteList = s3.byteValues.map { fmt("0x%02X", $0) }.joined(separator: ", ")
                        summaryLine = "0x4F sleep_summary_3 | bytes=[\(byteList)]"
                    } else {
                        summaryLine = "0x4F sleep_summary_3 [raw fallback, \(record.framePayload.count)B]"
                    }
                    firmwareEntries.append(FirmwareSummaryEntry(
                        id: record.id,
                        tag: 0x4F,
                        timestampMs: resolvedMs,
                        isAnchored: isAnchored,
                        summaryLine: summaryLine,
                        rawHex: rawHex
                    ))

                case 0x58:
                    let summaryLine: String
                    if case .sleepSummaryContributors(let contrib) = payload {
                        let scoresStr = contrib.rawScores.map(String.init).joined(separator: ", ")
                        let mean = contrib.rawScores.isEmpty
                            ? 0.0
                            : Double(contrib.rawScores.reduce(0) { $0 + Int($1) }) / Double(contrib.rawScores.count)
                        summaryLine = fmt(
                            "0x58 sleep_summary_4 | contributors=[%@] | unweightedMean=%.1f",
                            scoresStr,
                            mean
                        )
                    } else {
                        summaryLine = "0x58 sleep_summary_4 [raw fallback, \(record.framePayload.count)B]"
                    }
                    firmwareEntries.append(FirmwareSummaryEntry(
                        id: record.id,
                        tag: 0x58,
                        timestampMs: resolvedMs,
                        isAnchored: isAnchored,
                        summaryLine: summaryLine,
                        rawHex: rawHex
                    ))

                case 0x76:
                    let summaryLine: String
                    if case .bedtimePeriod(let bedtime) = payload {
                        let startMs: Int64
                        let endMs: Int64
                        if let anchor, record.ringTimestampDecisec != nil {
                            startMs = anchorRingDecisec(bedtime.startRingDeciseconds, anchor: anchor)
                            endMs = anchorRingDecisec(bedtime.endRingDeciseconds, anchor: anchor)
                        } else {
                            endMs = resolvedMs
                            startMs = resolvedMs - Int64(bedtime.durationSeconds * 1000.0)
                        }

                        if endMs > startMs {
                            recentBedtimes.append((summaryTimestampMs: resolvedMs, startMs: startMs, endMs: endMs))
                            if let burstIdx = phaseBursts.lastIndex(where: {
                                abs($0.summaryTimestampMs - resolvedMs) <= phaseSummaryGroupingWindowMs
                            }) {
                                phaseBursts[burstIdx].bedtimeStartMs = startMs
                                phaseBursts[burstIdx].bedtimeEndMs = endMs
                            }
                        }

                        let durMin = bedtime.durationSeconds / 60.0
                        let startStr = shortDateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(startMs) / 1000.0))
                        let endStr = shortDateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(endMs) / 1000.0))
                        summaryLine = fmt(
                            "0x76 bedtime_period  | window=%@ -> %@ | duration=%.1fm (%@) | ringDs=[%u..%u]",
                            startStr,
                            endStr,
                            durMin,
                            formatMinutesHM(durMin),
                            bedtime.startRingDeciseconds,
                            bedtime.endRingDeciseconds
                        )
                    } else {
                        summaryLine = "0x76 bedtime_period [raw fallback, \(record.framePayload.count)B]"
                    }
                    firmwareEntries.append(FirmwareSummaryEntry(
                        id: record.id,
                        tag: 0x76,
                        timestampMs: resolvedMs,
                        isAnchored: isAnchored,
                        summaryLine: summaryLine,
                        rawHex: rawHex
                    ))

                case 0x5A:
                    if case .sleepPhaseDataChunk(let chunk) = payload {
                        if let existingIdx = phaseBursts.lastIndex(where: {
                            abs($0.summaryTimestampMs - resolvedMs) <= phaseSummaryGroupingWindowMs
                                && $0.chunksByIndex[chunk.packetIndex] == nil
                        }) {
                            phaseBursts[existingIdx].chunksByIndex[chunk.packetIndex] = chunk
                            if phaseBursts[existingIdx].bedtimeStartMs == nil,
                               let matchingBedtime = recentBedtimes.last(where: {
                                   abs($0.summaryTimestampMs - resolvedMs) <= phaseSummaryGroupingWindowMs
                               }) {
                                phaseBursts[existingIdx].bedtimeStartMs = matchingBedtime.startMs
                                phaseBursts[existingIdx].bedtimeEndMs = matchingBedtime.endMs
                            }
                        } else {
                            var burst = MutablePhaseBurst(
                                firstRecordId: record.id,
                                summaryTimestampMs: resolvedMs,
                                isAnchored: isAnchored
                            )
                            burst.chunksByIndex[chunk.packetIndex] = chunk
                            if let matchingBedtime = recentBedtimes.last(where: {
                                abs($0.summaryTimestampMs - resolvedMs) <= phaseSummaryGroupingWindowMs
                            }) {
                                burst.bedtimeStartMs = matchingBedtime.startMs
                                burst.bedtimeEndMs = matchingBedtime.endMs
                            }
                            phaseBursts.append(burst)
                        }
                    }

                case 0x72:
                    if case .sleepAcmPeriod(let acm) = payload {
                        rawAcmMotion.append(AnchoredMotionSample(
                            timestampMs: resolvedMs,
                            intensity: acm.normalizedMotionIntensity
                        ))
                    }

                case 0x6A:
                    if case .sleepPeriodInfo(let info) = payload {
                        let motion = min(1.0, max(0.0, Double(info.motionCount) / 30.0))
                        rawPeriodMotion.append(AnchoredMotionSample(
                            timestampMs: resolvedMs,
                            intensity: motion
                        ))
                    }

                default:
                    break
                }
            }

            if page.count < pageSize { break }
        }

        // Sort firmware summaries chronologically (tie-break by DB id)
        firmwareEntries.sort {
            if $0.timestampMs != $1.timestampMs { return $0.timestampMs < $1.timestampMs }
            return $0.id < $1.id
        }

        // 4. Analyze reassembled raw 30-second 0x5A hypnograms (pre-5-min downsampling)
        let analyzedBursts: [AnalyzedPhaseBurst] = phaseBursts
            .sorted {
                if $0.summaryTimestampMs != $1.summaryTimestampMs {
                    return $0.summaryTimestampMs < $1.summaryTimestampMs
                }
                return $0.firstRecordId < $1.firstRecordId
            }
            .compactMap { analyzePhaseBurst($0) }

        // 5. Render formatted text report
        var lines: [String] = []
        lines.append("========================================================================")
        lines.append("OpenRing Sleep Firmware Audit Report")
        lines.append("========================================================================")
        lines.append("Generated: \(dateTimeFormatter.string(from: Date())) (\(timeZone.identifier))")
        lines.append("App Version: OpenRing v0.7.6")
        lines.append("Summary Counts: episodes=\(episodes.count), evaluations=\(evaluations.count), firmwareSummaries=\(firmwareEntries.count), raw0x5ABursts=\(analyzedBursts.count), timeSyncAnchors=\(anchors.count)")
        lines.append("Raw Motion Packets Archived: 0x72(sleep_acm_period)=\(rawAcmMotion.count), 0x6A(sleep_period_info)=\(rawPeriodMotion.count)")
        lines.append("")

        // Section 1: OpenRing Computed Nights
        lines.append("------------------------------------------------------------------------")
        lines.append("SECTION 1: OpenRing Computed Nights (sleep_episodes + daily_evaluations)")
        lines.append("------------------------------------------------------------------------")
        if episodes.isEmpty {
            lines.append("(No sleep episodes persisted.)")
        } else {
            for (idx, ep) in episodes.enumerated() {
                let wakeDate = DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: ep.endTime, timeZone: timeZone)
                let isPrimaryForDate = primarySessionByWakeDate[wakeDate] == ep.sessionId
                let eval = isPrimaryForDate ? evaluationsByDate[wakeDate] : nil
                let sourceLabel = ep.sessionId.hasPrefix("heuristic_sleep_") ? "Raw Sensors" : "Ring Burst"
                let roleNote = isPrimaryForDate ? "" : " [secondary/nap]"

                let startStr = shortDateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(ep.startTime) / 1000.0))
                let endStr = shortDateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(ep.endTime) / 1000.0))

                let tibMin = Double(ep.durationSeconds) / 60.0
                let asleepFromStages = ep.deepSleepSeconds + ep.remSleepSeconds + ep.lightSleepSeconds
                let tstSec = asleepFromStages > 0 ? asleepFromStages : max(0, ep.durationSeconds - ep.awakeSeconds)
                let tstMin = Double(tstSec) / 60.0
                let awakeMin = Double(ep.awakeSeconds) / 60.0
                let effPct = ep.efficiencyRatio * 100.0

                let deepMin = Double(ep.deepSleepSeconds) / 60.0
                let remMin = Double(ep.remSleepSeconds) / 60.0
                let lightMin = Double(ep.lightSleepSeconds) / 60.0
                let deepPct = tstSec > 0 ? (Double(ep.deepSleepSeconds) / Double(tstSec)) * 100.0 : 0.0
                let remPct = tstSec > 0 ? (Double(ep.remSleepSeconds) / Double(tstSec)) * 100.0 : 0.0
                let lightPct = tstSec > 0 ? (Double(ep.lightSleepSeconds) / Double(tstSec)) * 100.0 : 0.0
                let awakePct = ep.durationSeconds > 0 ? (Double(ep.awakeSeconds) / Double(ep.durationSeconds)) * 100.0 : 0.0

                let respStr = ep.averageRespiratoryRate.map { fmt("%.1f brpm", $0) } ?? "n/a"

                lines.append("[\(idx + 1)] Date: \(wakeDate) | Session: \(ep.sessionId) (\(sourceLabel))\(roleNote)")
                lines.append("    Window: \(startStr) -> \(endStr)")
                lines.append(fmt(
                    "    Duration: TIB=%.1fm (%@) | TST=%.1fm (%@) | Awake=%.1fm | Eff=%.1f%%",
                    tibMin, formatMinutesHM(tibMin),
                    tstMin, formatMinutesHM(tstMin),
                    awakeMin,
                    effPct
                ))
                lines.append(fmt(
                    "    Stages: Deep=%.1fm (%.1f%%) | REM=%.1fm (%.1f%%) | Light=%.1fm (%.1f%%) | Awake=%.1fm (%.1f%% TIB)",
                    deepMin, deepPct,
                    remMin, remPct,
                    lightMin, lightPct,
                    awakeMin, awakePct
                ))
                lines.append(fmt(
                    "    Vitals: lowestHR=%d bpm | avgHR=%.1f bpm | avgRmssd=%.1f ms | respRate=%@",
                    ep.lowestHeartRate,
                    ep.averageHeartRate,
                    ep.averageRmssd,
                    respStr
                ))

                if let eval {
                    if let c = eval.sleepContributors {
                        lines.append(
                            "    Scores: Sleep=\(eval.sleepScore) [tot=\(c.totalSleep), eff=\(c.efficiency), deep=\(c.deepSleep), rem=\(c.remSleep), lat=\(c.latency), tim=\(c.timing), rest=\(c.restfulness)] | Readiness=\(eval.readinessScore)"
                        )
                    } else {
                        lines.append("    Scores: Sleep=\(eval.sleepScore) [contributors=n/a] | Readiness=\(eval.readinessScore)")
                    }
                } else {
                    lines.append("    Scores: (no daily_evaluation linked)")
                }

                if let stages5m = ep.sleepStages, !stages5m.isEmpty {
                    let lat5m = SignalProcessor.computeSleepLatencyMinutes(stages: stages5m, epochSeconds: 300.0)
                    let wakePerHr5m = SignalProcessor.computeWakeTransitionsPerHour(
                        stages: stages5m,
                        totalSleepSeconds: Double(tstSec)
                    )
                    let wakeCount5m = countWakeTransitions(in: stages5m)
                    let latStr = lat5m.map { fmt("%.1fm", $0) } ?? "n/a"
                    lines.append(fmt(
                        "    5-Min Stored Stages (%d bins): wakeTrans=%d (%.2f/hr) | latency=%@",
                        stages5m.count,
                        wakeCount5m,
                        wakePerHr5m,
                        latStr
                    ))
                } else {
                    lines.append("    5-Min Stored Stages: none")
                }

                // Motion comparison: stored biometric_samples vs raw 30s 0x72/0x6A in [ep.startTime, ep.endTime]
                let biometrics = try await database.fetchBiometrics(from: ep.startTime, to: ep.endTime)
                let storedTotal = biometrics.count
                let storedHigh30 = biometrics.filter { $0.motionIntensity > 0.30 }.count
                let storedRatio30 = storedTotal > 0 ? (Double(storedHigh30) / Double(storedTotal)) * 100.0 : 0.0
                let storedMax = biometrics.map(\.motionIntensity).max() ?? 0.0

                let windowAcm = rawAcmMotion.filter { $0.timestampMs >= ep.startTime && $0.timestampMs <= ep.endTime }
                let windowPeriod = rawPeriodMotion.filter { $0.timestampMs >= ep.startTime && $0.timestampMs <= ep.endTime }

                lines.append(fmt(
                    "    Motion (stored biometric_samples, n=%d): >0.30=%d/%d (%.1f%%) | max=%.3f",
                    storedTotal, storedHigh30, storedTotal, storedRatio30, storedMax
                ))
                lines.append("    Motion (raw 30s in window): 0x72=\(formatMotionStats(windowAcm)) | 0x6A=\(formatMotionStats(windowPeriod))")
                lines.append("")
            }
        }

        // Section 2: Gen 3 Firmware Sleep Summaries
        lines.append("------------------------------------------------------------------------")
        lines.append("SECTION 2: Gen 3 Firmware Sleep Summaries (0x49, 0x4C, 0x4F, 0x58, 0x76)")
        lines.append("------------------------------------------------------------------------")
        if firmwareEntries.isEmpty {
            lines.append("(No firmware sleep summary packets archived in raw_ingestion_log.)")
            lines.append("")
        } else {
            for entry in firmwareEntries {
                let tsStr = dateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(entry.timestampMs) / 1000.0))
                let anchorTag = entry.isAnchored ? "" : " [unanchored]"
                lines.append("[\(tsStr)\(anchorTag)] \(entry.summaryLine)")
                lines.append("    rawHex: \(entry.rawHex)")
            }
            lines.append("")
        }

        // Section 3: Raw 30-Second 0x5A Hypnogram Analysis (Pre-5-Min Downsampling)
        lines.append("------------------------------------------------------------------------")
        lines.append("SECTION 3: Raw 30-Second 0x5A Hypnogram Analysis (Pre-5-Min Downsampling)")
        lines.append("------------------------------------------------------------------------")
        if analyzedBursts.isEmpty {
            lines.append("(No 0x5A sleep phase bursts archived in raw_ingestion_log.)")
            lines.append("")
        } else {
            for (idx, burst) in analyzedBursts.enumerated() {
                let tsStr = dateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(burst.summaryTimestampMs) / 1000.0))
                let anchorTag = burst.isAnchored ? "" : " [unanchored]"
                let totalMin = Double(burst.slotCount) * 0.5
                let deepMin = Double(burst.deepSeconds) / 60.0
                let remMin = Double(burst.remSeconds) / 60.0
                let lightMin = Double(burst.lightSeconds) / 60.0
                let awakeMin = Double(burst.awakeSeconds) / 60.0
                let lat30Str = burst.latencyMinutes30s.map { fmt("%.1fm", $0) } ?? "n/a"
                let lat5mStr = burst.latencyMinutes5m.map { fmt("%.1fm", $0) } ?? "n/a"
                let wakeRateDelta = burst.wakeTransitionsPerHour5m - burst.wakeTransitionsPerHour30s
                let wakeCountDelta = burst.wakeTransitions5m - burst.wakeTransitions30s

                lines.append("[\(idx + 1)] Burst @ \(tsStr)\(anchorTag) | chunks=\(burst.chunkCount) | slots30s=\(burst.slotCount) (\(fmt("%.1fm", totalMin)) / \(formatMinutesHM(totalMin)))")
                if let bStart = burst.bedtimeStartMs, let bEnd = burst.bedtimeEndMs {
                    let bStartStr = shortDateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(bStart) / 1000.0))
                    let bEndStr = shortDateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(bEnd) / 1000.0))
                    let capNote = burst.preBedtimeCapSlotCount > burst.slotCount
                        ? " (capped from \(burst.preBedtimeCapSlotCount) slots)"
                        : ""
                    lines.append("    Matched 0x76 Bedtime: \(bStartStr) -> \(bEndStr)\(capNote)")
                }
                let unkNote = burst.unknownSeconds > 0
                    ? fmt(" | Unknown=%.1fm", Double(burst.unknownSeconds) / 60.0)
                    : ""
                lines.append(fmt(
                    "    30s Stages: Deep=%.1fm | REM=%.1fm | Light=%.1fm | Awake=%.1fm%@ | Eff=%.1f%%",
                    deepMin, remMin, lightMin, awakeMin, unkNote, burst.efficiencyPct
                ))
                lines.append(fmt(
                    "    30s Fragmentation: latency=%@ (vs 5m=%@) | WASO=%.1fm | briefAwakenings(0.5-2.5m)=%d",
                    lat30Str, lat5mStr, burst.wasoMinutes30s, burst.briefAwakenings30s
                ))
                lines.append(fmt(
                    "    Wake Transitions: raw30s=%d (%.2f/hr) vs 5m-downsampled=%d (%.2f/hr) | delta=%+d (%+.2f/hr)",
                    burst.wakeTransitions30s,
                    burst.wakeTransitionsPerHour30s,
                    burst.wakeTransitions5m,
                    burst.wakeTransitionsPerHour5m,
                    wakeCountDelta,
                    wakeRateDelta
                ))
                lines.append("")
            }
        }

        let formattedText = lines.joined(separator: "\n")
        return SleepFirmwareAuditReport(
            formattedText: formattedText,
            nightCount: episodes.count,
            firmwareSummaryCount: firmwareEntries.count,
            rawPhaseBurstCount: analyzedBursts.count
        )
    }

    // MARK: - Helpers

    private static func resolveTimestampMs(
        record: RawIngestionRecord,
        anchor: TimeSyncAnchor?
    ) -> (timestampMs: Int64, isAnchored: Bool) {
        if let anchor, let ringTs = record.ringTimestampDecisec {
            let ms = anchorRingDecisec(UInt32(clamping: ringTs), anchor: anchor)
            return (ms, true)
        }
        return (record.receivedTimestampMs, false)
    }

    private static func anchorRingDecisec(_ ringDecisec: UInt32, anchor: TimeSyncAnchor) -> Int64 {
        Int64(anchor.unixSeconds) * 1000 + (Int64(ringDecisec) - Int64(anchor.ringDecisec)) * 100
    }

    private static func analyzePhaseBurst(_ burst: MutablePhaseBurst) -> AnalyzedPhaseBurst? {
        guard !burst.chunksByIndex.isEmpty else { return nil }
        let orderedPacketIndices = burst.chunksByIndex.keys.sorted()
        var assembled30s: [SleepStage] = []
        assembled30s.reserveCapacity(orderedPacketIndices.count * 52)

        for (pos, pktIdx) in orderedPacketIndices.enumerated() {
            guard let chunk = burst.chunksByIndex[pktIdx] else { continue }
            let isFinalChunk = (pos == orderedPacketIndices.count - 1)
            if isFinalChunk && chunk.trailingPaddingSlots > 0 {
                let usableCount = max(0, chunk.stages30s.count - chunk.trailingPaddingSlots)
                assembled30s.append(contentsOf: chunk.stages30s.prefix(usableCount))
            } else {
                assembled30s.append(contentsOf: chunk.stages30s)
            }
        }

        guard !assembled30s.isEmpty else { return nil }

        let preCapCount = assembled30s.count
        if let bedtimeStart = burst.bedtimeStartMs,
           let bedtimeEnd = burst.bedtimeEndMs,
           bedtimeEnd > bedtimeStart {
            let maxSlots = max(1, Int((bedtimeEnd - bedtimeStart) / 30_000))
            if assembled30s.count > maxSlots {
                assembled30s = Array(assembled30s.prefix(maxSlots))
            }
        }

        var deepSec = 0
        var remSec = 0
        var lightSec = 0
        var awakeSec = 0
        var unknownSec = 0
        for stage in assembled30s {
            switch stage {
            case .deep: deepSec += 30
            case .rem: remSec += 30
            case .light: lightSec += 30
            case .awake: awakeSec += 30
            case .unknown: unknownSec += 30
            }
        }

        let totalSec = assembled30s.count * 30
        let asleepSec = deepSec + remSec + lightSec + unknownSec
        let efficiencyPct = totalSec > 0 ? (Double(asleepSec) / Double(totalSec)) * 100.0 : 0.0

        let latencyMinutes30s = SignalProcessor.computeSleepLatencyMinutes(stages: assembled30s, epochSeconds: 30.0)
        let wasoMinutes30s = computeWasoMinutes(stages30s: assembled30s)
        let wakeTransitions30s = countWakeTransitions(in: assembled30s)
        let wakeTransitionsPerHour30s = SignalProcessor.computeWakeTransitionsPerHour(
            stages: assembled30s,
            totalSleepSeconds: Double(asleepSec)
        )
        let briefAwakenings30s = countBriefAwakenings(stages30s: assembled30s)

        let stages5Min = SyncCoordinator.downsample30sStagesTo5Min(assembled30s)
        let latencyMinutes5m = SignalProcessor.computeSleepLatencyMinutes(stages: stages5Min, epochSeconds: 300.0)
        let wakeTransitions5m = countWakeTransitions(in: stages5Min)
        let wakeTransitionsPerHour5m = SignalProcessor.computeWakeTransitionsPerHour(
            stages: stages5Min,
            totalSleepSeconds: Double(asleepSec)
        )

        return AnalyzedPhaseBurst(
            summaryTimestampMs: burst.summaryTimestampMs,
            isAnchored: burst.isAnchored,
            chunkCount: orderedPacketIndices.count,
            bedtimeStartMs: burst.bedtimeStartMs,
            bedtimeEndMs: burst.bedtimeEndMs,
            preBedtimeCapSlotCount: preCapCount,
            slotCount: assembled30s.count,
            deepSeconds: deepSec,
            remSeconds: remSec,
            lightSeconds: lightSec,
            awakeSeconds: awakeSec,
            unknownSeconds: unknownSec,
            efficiencyPct: efficiencyPct,
            latencyMinutes30s: latencyMinutes30s,
            wasoMinutes30s: wasoMinutes30s,
            wakeTransitions30s: wakeTransitions30s,
            wakeTransitionsPerHour30s: wakeTransitionsPerHour30s,
            briefAwakenings30s: briefAwakenings30s,
            latencyMinutes5m: latencyMinutes5m,
            wakeTransitions5m: wakeTransitions5m,
            wakeTransitionsPerHour5m: wakeTransitionsPerHour5m
        )
    }

    private static func isAsleep(_ stage: SleepStage) -> Bool {
        stage == .deep || stage == .light || stage == .rem
    }

    /// Counts asleep -> awake transitions in a stage array (matches `SignalProcessor.computeWakeTransitionsPerHour`).
    private static func countWakeTransitions(in stages: [SleepStage]) -> Int {
        guard stages.count >= 2 else { return 0 }
        var transitions = 0
        for i in 0..<(stages.count - 1) {
            if isAsleep(stages[i]) && stages[i + 1] == .awake {
                transitions += 1
            }
        }
        return transitions
    }

    /// Computes Wake After Sleep Onset (WASO) in minutes: `.awake` 30-second slots strictly between
    /// the first asleep 30-second slot and the last asleep 30-second slot.
    private static func computeWasoMinutes(stages30s: [SleepStage]) -> Double {
        guard let firstAsleep = stages30s.firstIndex(where: { isAsleep($0) }),
              let lastAsleep = stages30s.lastIndex(where: { isAsleep($0) }),
              lastAsleep > firstAsleep + 1 else {
            return 0.0
        }
        var awakeSlots = 0
        for i in (firstAsleep + 1)..<lastAsleep where stages30s[i] == .awake {
            awakeSlots += 1
        }
        return Double(awakeSlots) * 0.5
    }

    /// Counts brief awakenings (`1...5` consecutive 30-second `.awake` slots = `0.5...2.5 min`)
    /// preceded by an asleep epoch (excludes pre-sleep onset latency).
    private static func countBriefAwakenings(stages30s: [SleepStage]) -> Int {
        var briefCount = 0
        var idx = 0
        while idx < stages30s.count {
            guard stages30s[idx] == .awake else {
                idx += 1
                continue
            }
            let runStart = idx
            while idx < stages30s.count && stages30s[idx] == .awake {
                idx += 1
            }
            let runLength = idx - runStart
            if runStart > 0 && isAsleep(stages30s[runStart - 1]) && (1...5).contains(runLength) {
                briefCount += 1
            }
        }
        return briefCount
    }

    private static func formatMotionStats(_ samples: [AnchoredMotionSample]) -> String {
        guard !samples.isEmpty else { return "none" }
        let total = samples.count
        let high30 = samples.filter { $0.intensity > 0.30 }.count
        let high15 = samples.filter { $0.intensity > 0.15 }.count
        let pct30 = (Double(high30) / Double(total)) * 100.0
        let pct15 = (Double(high15) / Double(total)) * 100.0
        let maxVal = samples.map(\.intensity).max() ?? 0.0
        return fmt(
            "n=%d [>0.30:%d (%.1f%%), >0.15:%d (%.1f%%), max=%.3f]",
            total, high30, pct30, high15, pct15, maxVal
        )
    }

    private static func formatFullHex(_ data: Data) -> String {
        guard !data.isEmpty else { return "(empty)" }
        return data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    private static func formatMinutesHM(_ minutes: Double) -> String {
        let totalMinutes = Int(round(max(0.0, minutes)))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        return fmt("%dh %02dm", h, m)
    }

    private static func makeFormatter(format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = posixLocale
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    private static func fmt(_ format: String, _ args: CVarArg...) -> String {
        String(format: format, locale: posixLocale, arguments: args)
    }
}
