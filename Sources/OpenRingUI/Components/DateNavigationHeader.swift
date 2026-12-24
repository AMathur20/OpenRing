import Foundation
import SwiftUI

/// Reusable historical date navigation bar with quick-step chevrons and a tappable mini graphical calendar picker.
/// Shared across Readiness, Sleep, Recovery, and future Workout Tracking tabs (DEC-018).
public struct DateNavigationHeader: View {
    public let selectedDateString: String
    public let availableDates: [String]
    public let canSelectPrevious: Bool
    public let canSelectNext: Bool
    public let previousAccessibilityLabel: String
    public let nextAccessibilityLabel: String
    public let onSelectPrevious: () -> Void
    public let onSelectNext: () -> Void
    public let onSelectDate: (String) -> Void

    @State private var showingCalendar: Bool = false
    @State private var draftDate: Date = Date()
    @State private var missingDateNotice: String? = nil

    public init(
        selectedDateString: String,
        availableDates: [String],
        canSelectPrevious: Bool,
        canSelectNext: Bool,
        previousAccessibilityLabel: String = "Previous day",
        nextAccessibilityLabel: String = "Next day",
        onSelectPrevious: @escaping () -> Void,
        onSelectNext: @escaping () -> Void,
        onSelectDate: @escaping (String) -> Void
    ) {
        self.selectedDateString = selectedDateString
        self.availableDates = availableDates
        self.canSelectPrevious = canSelectPrevious
        self.canSelectNext = canSelectNext
        self.previousAccessibilityLabel = previousAccessibilityLabel
        self.nextAccessibilityLabel = nextAccessibilityLabel
        self.onSelectPrevious = onSelectPrevious
        self.onSelectNext = onSelectNext
        self.onSelectDate = onSelectDate
    }

    private var selectableDateRange: ClosedRange<Date> {
        Self.availableDateRange(from: availableDates, fallbackDate: draftDate)
    }

    private var latestAvailableDate: String? {
        availableDates.sorted().last
    }

    public var body: some View {
        HStack {
            Button(action: onSelectPrevious) {
                Image(systemName: "chevron.left.circle.fill")
                    .font(.title3)
                    .foregroundColor(canSelectPrevious ? Theme.nominal : .secondary.opacity(0.35))
            }
            .disabled(!canSelectPrevious)
            .accessibilityLabel(previousAccessibilityLabel)

            Spacer()

            Button {
                draftDate = Self.parseDate(selectedDateString) ?? selectableDateRange.upperBound
                missingDateNotice = nil
                showingCalendar = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(selectedDateString)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundColor(.primary)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Select date")
            .accessibilityValue(selectedDateString)
            .accessibilityHint("Opens mini calendar picker")

            Spacer()

            Button(action: onSelectNext) {
                Image(systemName: "chevron.right.circle.fill")
                    .font(.title3)
                    .foregroundColor(canSelectNext ? Theme.nominal : .secondary.opacity(0.35))
            }
            .disabled(!canSelectNext)
            .accessibilityLabel(nextAccessibilityLabel)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.secondaryBackground)
        .cornerRadius(10)
        .sheet(isPresented: $showingCalendar) {
            calendarSheetContent
        }
    }

    private var calendarSheetContent: some View {
        VStack(spacing: 8) {
            HStack {
                if let latest = latestAvailableDate {
                    Button("Latest") {
                        onSelectDate(latest)
                        showingCalendar = false
                    }
                    .font(.subheadline)
                    .foregroundColor(latest == selectedDateString ? .secondary : Theme.nominal)
                    .disabled(latest == selectedDateString)
                } else {
                    Color.clear.frame(width: 44, height: 1)
                }

                Spacer()

                Text("Select Date")
                    .font(.headline)
                    .foregroundColor(.primary)

                Spacer()

                Button("Done") {
                    showingCalendar = false
                }
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(Theme.nominal)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            DatePicker(
                "Select Date",
                selection: $draftDate,
                in: selectableDateRange,
                displayedComponents: .date
            )
            .datePickerStyle(.graphical)
            .labelsHidden()
            .tint(Theme.nominal)
            .padding(.horizontal, 12)
            .onChange(of: draftDate) { _, newValue in
                guard showingCalendar else { return }
                let pickedISO = Self.formatDate(newValue)
                if let resolved = Self.resolveSelection(for: newValue, availableDates: availableDates) {
                    if resolved == pickedISO {
                        missingDateNotice = nil
                        onSelectDate(resolved)
                        showingCalendar = false
                    } else {
                        missingDateNotice = "No synced data for \(pickedISO) — jumping to nearest (\(resolved))."
                        onSelectDate(resolved)
                        showingCalendar = false
                    }
                } else {
                    missingDateNotice = "No synced data available for \(pickedISO)."
                }
            }

            if let notice = missingDateNotice {
                Text(notice)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 20)
            }

            Spacer(minLength: 0)
        }
        #if os(iOS)
        .presentationDetents([.height(420), .medium])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 320, minHeight: 380)
        #endif
    }

    // MARK: - Date Helpers

    /// Parses an ISO `"yyyy-MM-dd"` date string into a local `Date`.
    public nonisolated static func parseDate(
        _ dateString: String,
        calendar: Calendar = .current
    ) -> Date? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = calendar.timeZone
        parser.dateFormat = "yyyy-MM-dd"
        return parser.date(from: dateString)
    }

    /// Formats a `Date` into an ISO `"yyyy-MM-dd"` string in the given calendar's timezone.
    public nonisolated static func formatDate(
        _ date: Date,
        calendar: Calendar = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// Returns the `[earliest...latest]` closed `Date` range across `availableDates` for constraining the graphical calendar.
    public nonisolated static func availableDateRange(
        from availableDates: [String],
        fallbackDate: Date = Date(),
        calendar: Calendar = .current
    ) -> ClosedRange<Date> {
        let parsed = availableDates.compactMap { parseDate($0, calendar: calendar) }.sorted()
        guard let first = parsed.first, let last = parsed.last else {
            let startOfDay = calendar.startOfDay(for: fallbackDate)
            return startOfDay...startOfDay
        }
        return first...last
    }

    /// Resolves a calendar tap to an exact match in `availableDates`, or snaps deterministically
    /// to the nearest available synced date (preferring the earlier date on exact ties).
    public nonisolated static func resolveSelection(
        for pickedDate: Date,
        availableDates: [String],
        calendar: Calendar = .current
    ) -> String? {
        guard !availableDates.isEmpty else { return nil }
        let pickedISO = formatDate(pickedDate, calendar: calendar)
        if availableDates.contains(pickedISO) {
            return pickedISO
        }

        let targetDay = calendar.startOfDay(for: pickedDate)
        let sortedDates = availableDates.sorted()
        var bestString: String? = nil
        var bestDistance: TimeInterval = .infinity

        for candidate in sortedDates {
            guard let candidateDate = parseDate(candidate, calendar: calendar) else { continue }
            let dist = abs(candidateDate.timeIntervalSince(targetDay))
            if dist < bestDistance {
                bestDistance = dist
                bestString = candidate
            }
        }
        return bestString
    }

    /// Formats an ISO `"yyyy-MM-dd"` date string for relative display labels,
    /// annotating `"Today"` and `"Yesterday"` and falling back safely on malformed input.
    public nonisolated static func menuLabel(
        for dateString: String,
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        guard let parsed = parseDate(dateString, calendar: calendar) else {
            return dateString
        }

        let displayFormatter = DateFormatter()
        displayFormatter.locale = Locale(identifier: "en_US")
        displayFormatter.timeZone = calendar.timeZone

        if calendar.isDate(parsed, inSameDayAs: today) {
            displayFormatter.dateFormat = "MMM d, yyyy"
            return "\(displayFormatter.string(from: parsed)) · Today"
        }

        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
           calendar.isDate(parsed, inSameDayAs: yesterday) {
            displayFormatter.dateFormat = "MMM d, yyyy"
            return "\(displayFormatter.string(from: parsed)) · Yesterday"
        }

        displayFormatter.dateFormat = "EEE, MMM d, yyyy"
        return displayFormatter.string(from: parsed)
    }
}
