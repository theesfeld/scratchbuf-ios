// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import SwiftUI
#if canImport(EventKit)
import EventKit
#endif
#if canImport(EventKitUI)
import EventKitUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Pre-filled calendar event draft parsed lazily from a selected note or line.
///
/// Privacy contract: Parsing runs strictly on-device and ONLY on explicit user tap.
/// Presentation uses Apple's out-of-process `EKEventEditViewController`, which never
/// requests read access to the user's calendars and never saves directly from `*scratch*`.
public struct ScratchbufCalendarDraft: Sendable, Equatable {
    public static let fallbackTitle = "*scratch* Note"
    public static let maxTitleLength = 140
    public static let defaultDuration: TimeInterval = 3600

    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool
    public let notes: String

    public init(
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        notes: String
    ) {
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.notes = notes
    }

    /// Lazily parses `rawText` into a pre-filled calendar event draft.
    public static func parse(from rawText: String, referenceDate: Date = Date()) -> ScratchbufCalendarDraft {
        let trimmedNotes = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = extractCleanTitle(from: trimmedNotes)

        if !trimmedNotes.isEmpty {
            // 1. Structured Org timestamps (`<YYYY-MM-DD ...>` active, then `[YYYY-MM-DD ...]` inactive).
            if let parsed = parseOrgTimestamp(in: trimmedNotes, activeOnly: true)
                ?? parseOrgTimestamp(in: trimmedNotes, activeOnly: false) {
                return ScratchbufCalendarDraft(
                    title: title,
                    startDate: parsed.startDate,
                    endDate: parsed.endDate,
                    isAllDay: parsed.isAllDay,
                    notes: trimmedNotes
                )
            }

            // 2. Lazy `NSDataDetector` date detection (invoked only on explicit user action).
            if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
                let nsRange = NSRange(location: 0, length: (trimmedNotes as NSString).length)
                if let match = detector.firstMatch(in: trimmedNotes, options: [], range: nsRange),
                   let detectedStart = match.date {
                    let duration = match.duration > 0 ? match.duration : defaultDuration
                    return ScratchbufCalendarDraft(
                        title: title,
                        startDate: detectedStart,
                        endDate: detectedStart.addingTimeInterval(duration),
                        isAllDay: false,
                        notes: trimmedNotes
                    )
                }
            }
        }

        // 3. Fallback: next top-of-hour after `referenceDate`, 1-hour duration.
        let fallbackStart = nextTopOfHour(after: referenceDate)
        return ScratchbufCalendarDraft(
            title: title,
            startDate: fallbackStart,
            endDate: fallbackStart.addingTimeInterval(defaultDuration),
            isAllDay: false,
            notes: trimmedNotes
        )
    }

    // MARK: - Title Normalization

    private static func extractCleanTitle(from trimmedText: String) -> String {
        guard !trimmedText.isEmpty else { return fallbackTitle }
        guard let firstLine = trimmedText
            .components(separatedBy: .newlines)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) else {
            return fallbackTitle
        }

        var working = firstLine
        working = stripLeadingMarkdownOrOrgPrefix(working)
        working = working.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !working.isEmpty else { return fallbackTitle }
        if working.count > maxTitleLength {
            let truncated = String(working.prefix(maxTitleLength))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return truncated.isEmpty ? fallbackTitle : truncated
        }
        return working
    }

    private static func stripLeadingMarkdownOrOrgPrefix(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)

        // Markdown headings: `# ` through `###### `
        if let range = text.range(of: #"^#{1,6}[ \t]+"#, options: .regularExpression) {
            text.removeSubrange(range)
            return text.trimmingCharacters(in: .whitespaces)
        }

        // Org headings & bullet lines starting with `*`: `* TODO `, `* DONE `, `* [ ] `, `* `
        if let range = text.range(of: #"^\*+[ \t]+"#, options: .regularExpression) {
            text.removeSubrange(range)
            text = stripOptionalTaskOrCheckboxPrefix(text)
            return text.trimmingCharacters(in: .whitespaces)
        }

        // Markdown/Org list items (`- `, `+ `) with optional checkbox (`[ ] `, `[x] `, `[X] `, `[-] `)
        if let range = text.range(of: #"^[-+][ \t]+"#, options: .regularExpression) {
            text.removeSubrange(range)
            text = stripOptionalCheckboxPrefix(text)
            return text.trimmingCharacters(in: .whitespaces)
        }

        // Standalone leading checkbox (`[ ] `, `[x] `, `[X] `, `[-] `)
        text = stripOptionalCheckboxPrefix(text)
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func stripOptionalTaskOrCheckboxPrefix(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        if let range = text.range(of: #"^(?:TODO|DONE)[ \t]+"#, options: .regularExpression) {
            text.removeSubrange(range)
            return text.trimmingCharacters(in: .whitespaces)
        }
        return stripOptionalCheckboxPrefix(text)
    }

    private static func stripOptionalCheckboxPrefix(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        if let range = text.range(of: #"^\[[ xX\-]\](?:[ \t]+|$)"#, options: .regularExpression) {
            text.removeSubrange(range)
            return text.trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    // MARK: - Org Timestamp & Fallback Date Helpers

    private struct ParsedOrgDate {
        let startDate: Date
        let endDate: Date
        let isAllDay: Bool
    }

    private static func parseOrgTimestamp(in text: String, activeOnly: Bool) -> ParsedOrgDate? {
        let pattern: String = activeOnly
            ? #"<(\d{4})-(\d{2})-(\d{2})(?:[ \t]+[A-Za-z]{2,9}\.?)?(?:[ \t]+(\d{1,2}):(\d{2})(?:-(\d{1,2}):(\d{2}))?)?[^>]*>"#
            : #"\[(\d{4})-(\d{2})-(\d{2})(?:[ \t]+[A-Za-z]{2,9}\.?)?(?:[ \t]+(\d{1,2}):(\d{2})(?:-(\d{1,2}):(\d{2}))?)?[^\]]*\]"#

        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        let calendar = Calendar.current

        for match in matches {
            guard let year = intCapture(in: nsText, match: match, group: 1),
                  let month = intCapture(in: nsText, match: match, group: 2),
                  let day = intCapture(in: nsText, match: match, group: 3),
                  (1...12).contains(month),
                  (1...31).contains(day) else {
                continue
            }

            if let startHour = intCapture(in: nsText, match: match, group: 4),
               let startMinute = intCapture(in: nsText, match: match, group: 5) {
                guard (0...23).contains(startHour), (0...59).contains(startMinute) else {
                    continue
                }
                var startComps = DateComponents()
                startComps.year = year
                startComps.month = month
                startComps.day = day
                startComps.hour = startHour
                startComps.minute = startMinute
                startComps.second = 0

                guard let startDate = calendar.date(from: startComps),
                      isExactCalendarDate(startDate, year: year, month: month, day: day, calendar: calendar) else {
                    continue
                }

                var endDate = startDate.addingTimeInterval(defaultDuration)
                if let endHour = intCapture(in: nsText, match: match, group: 6),
                   let endMinute = intCapture(in: nsText, match: match, group: 7),
                   (0...23).contains(endHour),
                   (0...59).contains(endMinute) {
                    var endComps = DateComponents()
                    endComps.year = year
                    endComps.month = month
                    endComps.day = day
                    endComps.hour = endHour
                    endComps.minute = endMinute
                    endComps.second = 0
                    if let candidateEnd = calendar.date(from: endComps) {
                        if candidateEnd > startDate {
                            endDate = candidateEnd
                        } else if candidateEnd < startDate,
                                  let nextDayEnd = calendar.date(byAdding: .day, value: 1, to: candidateEnd) {
                            endDate = nextDayEnd
                        }
                    }
                }

                return ParsedOrgDate(startDate: startDate, endDate: endDate, isAllDay: false)
            } else {
                var dayComps = DateComponents()
                dayComps.year = year
                dayComps.month = month
                dayComps.day = day
                dayComps.hour = 0
                dayComps.minute = 0
                dayComps.second = 0

                guard let startOfDay = calendar.date(from: dayComps),
                      isExactCalendarDate(startOfDay, year: year, month: month, day: day, calendar: calendar) else {
                    continue
                }

                return ParsedOrgDate(startDate: startOfDay, endDate: startOfDay, isAllDay: true)
            }
        }

        return nil
    }

    private static func intCapture(
        in text: NSString,
        match: NSTextCheckingResult,
        group: Int
    ) -> Int? {
        guard group < match.numberOfRanges else { return nil }
        let range = match.range(at: group)
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        return Int(text.substring(with: range))
    }

    private static func isExactCalendarDate(
        _ date: Date,
        year: Int,
        month: Int,
        day: Int,
        calendar: Calendar
    ) -> Bool {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return comps.year == year && comps.month == month && comps.day == day
    }

    private static func nextTopOfHour(after referenceDate: Date) -> Date {
        let calendar = Calendar.current
        let truncatedComps = calendar.dateComponents([.year, .month, .day, .hour], from: referenceDate)
        guard let currentHour = calendar.date(from: truncatedComps),
              let nextHour = calendar.date(byAdding: .hour, value: 1, to: currentHour) else {
            return referenceDate.addingTimeInterval(defaultDuration)
        }
        return nextHour
    }
}

#if canImport(EventKit) && canImport(EventKitUI) && canImport(UIKit)
/// Out-of-process Apple Calendar event creation sheet (`EKEventEditViewController`).
///
/// Privacy contract: Never calls `requestWriteOnlyAccessToEvents`, `requestFullAccessToEvents`,
/// `defaultCalendarForNewEvents`, or `eventStore.save`. The user explicitly saves or cancels
/// inside Apple's system sheet.
public struct CalendarEventEditSheet: UIViewControllerRepresentable {
    public let draft: ScratchbufCalendarDraft
    public let onFinished: @MainActor (EKEventEditViewAction) -> Void

    public init(
        draft: ScratchbufCalendarDraft,
        onFinished: @escaping @MainActor (EKEventEditViewAction) -> Void
    ) {
        self.draft = draft
        self.onFinished = onFinished
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onFinished: onFinished)
    }

    public func makeUIViewController(context: Context) -> EKEventEditViewController {
        let eventStore = EKEventStore()
        let event = EKEvent(eventStore: eventStore)
        event.title = draft.title
        event.startDate = draft.startDate
        event.endDate = draft.endDate
        event.isAllDay = draft.isAllDay
        event.notes = draft.notes

        let controller = EKEventEditViewController()
        controller.eventStore = eventStore
        controller.event = event
        controller.editViewDelegate = context.coordinator
        return controller
    }

    public func updateUIViewController(
        _ uiViewController: EKEventEditViewController,
        context: Context
    ) {
        context.coordinator.onFinished = onFinished
    }

    @MainActor
    public final class Coordinator: NSObject, EKEventEditViewDelegate {
        var onFinished: @MainActor (EKEventEditViewAction) -> Void

        init(onFinished: @escaping @MainActor (EKEventEditViewAction) -> Void) {
            self.onFinished = onFinished
        }

        nonisolated public func eventEditViewController(
            _ controller: EKEventEditViewController,
            didCompleteWith action: EKEventEditViewAction
        ) {
            Task { @MainActor in
                self.onFinished(action)
            }
        }
    }
}
#endif
