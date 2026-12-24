import Foundation
import SwiftUI
import OpenRingAI

/// Structured section extracted from on-device or simulated recovery coaching output.
public struct CoachingSection: Equatable, Sendable {
    public let title: String?
    public let body: String

    public init(title: String?, body: String) {
        self.title = title
        self.body = body
    }
}

/// Formatted synthesis card with structured section rendering, live typewriter streaming, and non-diagnostic disclaimers.
public struct TypewriterTextCard: View {
    public let text: String
    public let isStreaming: Bool
    public let modelTag: String
    public let isSimulated: Bool
    public let performanceMetrics: InferencePerformanceMetrics?
    public let liveMemoryFootprint: String?

    public init(
        text: String,
        isStreaming: Bool = false,
        modelTag: String = "Offline AI",
        isSimulated: Bool = false,
        performanceMetrics: InferencePerformanceMetrics? = nil,
        liveMemoryFootprint: String? = nil
    ) {
        self.text = text
        self.isStreaming = isStreaming
        self.modelTag = modelTag
        self.isSimulated = isSimulated
        self.performanceMetrics = performanceMetrics
        self.liveMemoryFootprint = liveMemoryFootprint
    }

    public var body: some View {
        let accentColor = isSimulated ? Theme.strain : Theme.optimal
        let sections = Self.parseCoachingSections(from: text)

        VStack(alignment: .leading, spacing: 14) {
            // Header: Model badge + runtime status
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: isSimulated ? "flask" : "cpu")
                        .font(.caption)
                        .foregroundColor(accentColor)
                    Text(modelTag.isEmpty ? "Offline AI" : modelTag)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(accentColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(accentColor.opacity(0.12))
                .clipShape(Capsule())

                Spacer(minLength: 4)

                if isStreaming {
                    HStack(spacing: 5) {
                        ProgressView()
                            .scaleEffect(0.7)
                        Text(isSimulated ? "Synthesizing..." : "Streaming...")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .fixedSize()
                    }
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: isSimulated ? "exclamationmark.circle" : "lock.shield.fill")
                            .font(.caption2)
                            .foregroundColor(isSimulated ? Theme.strain : Theme.optimal)
                        Text(isSimulated ? "Simulated · Offline" : "Metal GPU · Offline")
                            .font(.caption2)
                            .fontWeight(.medium)
                            .foregroundColor(isSimulated ? Theme.strain : Theme.optimal)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }

            // Text Body
            if sections.isEmpty && isStreaming {
                VStack(spacing: 10) {
                    ProgressView()
                        .scaleEffect(1.1)
                    Text(isSimulated ? "Synthesizing offline recovery coaching..." : "Loading Qwen3 onto Metal GPU...")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                    Text(isSimulated ? "Generating structured physiological guidance locally." : "Warming on-device weights for local coaching synthesis.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
                .padding(.vertical, 8)
            } else if sections.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.title2)
                        .foregroundColor(.secondary)
                    Text("No recovery synthesis generated yet today.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Text("Tap 'Synthesize Morning Recovery' to run local recovery analysis.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
                .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                        let isLast = (index == sections.count - 1)
                        sectionView(section, showCursor: isStreaming && isLast)

                        if !isLast {
                            Divider()
                                .background(Theme.cardBorder.opacity(0.6))
                        }
                    }
                }
            }

            // Compact Live Edge AI Performance & Memory Indicator
            if performanceMetrics != nil || (liveMemoryFootprint?.isEmpty == false) {
                performanceIndicatorStrip
            }

            Divider()
                .background(Theme.cardBorder)

            // Mandatory FDA SaMD & App Store 1.4.1 Disclaimer Footer
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.top, 1)

                Text("OpenRing provides athletic recovery and sleep hygiene coaching exclusively for general wellness. It does not provide medical diagnoses or replace clinical care.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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

    // MARK: - Live Performance Indicator

    @ViewBuilder
    private var performanceIndicatorStrip: some View {
        if let metrics = performanceMetrics {
            let statusColor = metrics.meetsLatencyTarget ? Theme.optimal : Theme.strain
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)

                    Text(metrics.meetsLatencyTarget ? "Latency < 5s" : "Latency > 5s")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(statusColor)

                    Text(String(format: "· %.2fs", metrics.totalDurationSeconds))
                        .font(.caption2)
                        .fontWeight(.medium)
                        .monospacedDigit()
                        .foregroundColor(.secondary)

                    if metrics.wasPreloaded && metrics.modelLoadSeconds < 0.005 {
                        Text("Warm")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundColor(Theme.optimal)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Theme.optimal.opacity(0.14))
                            .clipShape(Capsule())
                    }

                    Spacer(minLength: 4)

                    if let liveMemoryFootprint, !liveMemoryFootprint.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "memorychip")
                                .font(.caption2)
                            Text("Now \(liveMemoryFootprint)")
                                .font(.caption2)
                                .monospacedDigit()
                        }
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.background.opacity(0.85))
                        .clipShape(Capsule())
                    }
                }

                // Step-by-step latency breakdown: Load -> Prefill -> Decode
                HStack(spacing: 6) {
                    performanceStepTile(
                        title: "Load",
                        value: (metrics.wasPreloaded && metrics.modelLoadSeconds < 0.005)
                            ? "Warm"
                            : String(format: "%.2fs", metrics.modelLoadSeconds),
                        detail: metrics.isSimulated
                            ? "Simulated"
                            : (metrics.wasPreloaded ? "Preloaded" : "Cold start")
                    )

                    performanceStepTile(
                        title: "Prefill",
                        value: String(format: "%.2fs", metrics.prefillSeconds),
                        detail: (metrics.cachedPrefixTokens > 0 && metrics.totalPromptTokens > 0)
                            ? "KV \(metrics.cachedPrefixTokens)/\(metrics.totalPromptTokens)"
                            : "Prompt"
                    )

                    performanceStepTile(
                        title: "Decode",
                        value: String(format: "%.2fs", metrics.decodeSeconds),
                        detail: String(format: "%.1f tok/s", metrics.decodeTokensPerSecond)
                    )
                }

                let footerSummary: String = {
                    let base = "\(metrics.tokensGenerated) tok · Peak \(metrics.peakMemoryFormatted)"
                    if let postUnload = metrics.postUnloadMemoryFormatted {
                        return "\(base) · Unloaded \(postUnload)"
                    }
                    return base
                }()

                Text(footerSummary)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(statusColor.opacity(0.08))
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(statusColor.opacity(0.22), lineWidth: 1)
            )
        } else if let liveMemoryFootprint, !liveMemoryFootprint.isEmpty {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "memorychip")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text("Memory: \(liveMemoryFootprint)")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.background.opacity(0.7))
                .clipShape(Capsule())

                Spacer(minLength: 0)
            }
        }
    }

    private func performanceStepTile(title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.caption)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(detail)
                .font(.caption2)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Theme.background.opacity(0.75))
        .cornerRadius(8)
    }

    // MARK: - Section Rendering

    @ViewBuilder
    private func sectionView(_ section: CoachingSection, showCursor: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = section.title, !title.isEmpty {
                let style = Self.sectionStyle(for: title)
                HStack(spacing: 6) {
                    Image(systemName: style.icon)
                        .font(.caption)
                        .foregroundColor(style.color)
                    Text(title)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.primary)
                }
            }

            if !section.body.isEmpty || showCursor {
                renderedText(section.body, showCursor: showCursor)
                    .font(.callout)
                    .lineSpacing(4)
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func renderedText(_ raw: String, showCursor: Bool) -> Text {
        let formatted = Self.formattedAttributedText(for: raw)
        if showCursor {
            var cursor = AttributedString(raw.isEmpty ? "▎" : " ▎")
            cursor.foregroundColor = isSimulated ? Theme.strain : Theme.optimal
            return Text(formatted + cursor)
        }
        return Text(formatted)
    }

    private nonisolated static func sectionStyle(for title: String) -> (icon: String, color: Color) {
        let lowered = title.lowercased()
        if lowered.contains("autonomic") || lowered.contains("heart") || lowered.contains("hrv") || lowered.contains("load") {
            return ("heart.text.square.fill", Theme.critical)
        }
        if lowered.contains("sleep") || lowered.contains("rest") || lowered.contains("architecture") || lowered.contains("hypnogram") {
            return ("bed.double.fill", Theme.deepSleep)
        }
        if lowered.contains("protocol") || lowered.contains("action") || lowered.contains("training") || lowered.contains("recovery") || lowered.contains("plan") {
            return ("figure.run", Theme.optimal)
        }
        return ("sparkles", Theme.nominal)
    }

    // MARK: - Section & Markdown Parsing

    /// Splits inline or multi-line LLM coaching responses into structured titled sections
    /// (handling inline `**Heading:**`, `**Heading**:`, standalone `**Heading**`, `### Heading`, and `\n\n` paragraphs).
    public nonisolated static func parseCoachingSections(from text: String) -> [CoachingSection] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        // Matches:
        // 1. Markdown ATX headings: `### Autonomic Load`
        // 2. Bold heading with colon inside or right after `**`: `**Autonomic Load:**` or `**Autonomic Load**:` (optionally prefixed with `1. `)
        // 3. Standalone bold heading line: `**Autonomic Load**` followed by newline/EOF
        let pattern = #"(?m)(?:^[ \t]*#{1,4}[ \t]+([^\n]+?)[ \t]*$|(?<=^|[\s])(?:\d+\.\s*)?\*\*([^*\n]{2,48}?):\*\*[ \t]*|(?<=^|[\s])(?:\d+\.\s*)?\*\*([^*\n]{2,48}?)\*\*:[ \t]*|^[ \t]*(?:\d+\.\s*)?\*\*([^*\n]{2,48}?)\*\*[ \t]*(?=\n|$))"#

        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return fallbackParagraphSections(from: normalized)
        }

        let nsText = normalized as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: normalized, options: [], range: fullRange)

        guard !matches.isEmpty else {
            return fallbackParagraphSections(from: normalized)
        }

        var sections: [CoachingSection] = []

        // Capture any preamble before the first heading
        let firstRange = matches[0].range
        if firstRange.location > 0 {
            let preamble = nsText.substring(with: NSRange(location: 0, length: firstRange.location))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !preamble.isEmpty {
                sections.append(CoachingSection(title: nil, body: preamble))
            }
        }

        for (index, match) in matches.enumerated() {
            let rawTitle: String = (1...4).compactMap { groupIndex -> String? in
                let r = match.range(at: groupIndex)
                guard r.location != NSNotFound else { return nil }
                return nsText.substring(with: r)
            }.first ?? ""

            let cleanedTitle = cleanSectionTitle(rawTitle)
            let bodyStart = match.range.location + match.range.length
            let bodyEnd = (index + 1 < matches.count) ? matches[index + 1].range.location : nsText.length
            let bodyLength = max(0, bodyEnd - bodyStart)
            let body = nsText.substring(with: NSRange(location: bodyStart, length: bodyLength))
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if !cleanedTitle.isEmpty || !body.isEmpty {
                sections.append(CoachingSection(title: cleanedTitle.isEmpty ? nil : cleanedTitle, body: body))
            }
        }

        return sections.isEmpty ? fallbackParagraphSections(from: normalized) : sections
    }

    private nonisolated static func cleanSectionTitle(_ raw: String) -> String {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading list index like "1. " or "2) "
        if let range = title.range(of: #"^\d+[\.\)]\s*"#, options: .regularExpression) {
            title.removeSubrange(range)
        }
        // Strip surrounding Markdown bold markers or trailing colons
        title = title.replacingOccurrences(of: "**", with: "")
        while title.hasSuffix(":") || title.hasSuffix(" ") {
            title.removeLast()
        }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func fallbackParagraphSections(from normalized: String) -> [CoachingSection] {
        let paragraphs = normalized
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if paragraphs.isEmpty {
            return [CoachingSection(title: nil, body: normalized)]
        }
        return paragraphs.map { CoachingSection(title: nil, body: $0) }
    }

    /// Parses inline Markdown (`**bold**`, `*italic*`, `` `code` ``) while preserving paragraph breaks,
    /// falling back safely to plain text if partial mid-stream syntax cannot be parsed.
    public nonisolated static func formattedAttributedText(for raw: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let parsed = try? AttributedString(markdown: raw, options: options) {
            return parsed
        }
        return AttributedString(raw)
    }
}
