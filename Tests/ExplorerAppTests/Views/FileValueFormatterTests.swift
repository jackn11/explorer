import Foundation
import Testing
@testable import ExplorerApp

/// How dates are written in the list view's columns: Finder's forms, the longest that fits.
extension UITests {
    @Suite struct FileValueFormatterTests {
        private let zone = TimeZone(identifier: "Europe/Lisbon") ?? .gmt

        private func make(relative: Bool = false) -> FileValueFormatter {
            FileValueFormatter(usesRelativeDates: relative, locale: Locale(identifier: "en_US"), timeZone: zone)
        }

        /// The system writes a narrow space before AM and PM: read as a plain one here.
        private func plain(_ text: String) -> String {
            text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
        }

        private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)) ?? Date(timeIntervalSince1970: 0)
        }

        @Test func aDateHasFindersFiveForms() {
            let formatter = make()
            let when = date(2026, 9, 3, 3, 34)
            #expect(plain(formatter.date(when, style: .full)) == "Thursday, September 3, 2026 at 3:34 AM")
            #expect(plain(formatter.date(when, style: .long)) == "September 3, 2026 at 3:34 AM")
            #expect(plain(formatter.date(when, style: .medium)) == "Sep 3, 2026 at 3:34 AM")
            #expect(plain(formatter.date(when)) == "Sep 3, 2026 at 3:34 AM")
            // What a Finder window showed in a 181-point column at 17-point text.
            #expect(plain(formatter.date(when, style: .short)) == "9/3/26, 3:34 AM")
            #expect(plain(formatter.date(when, style: .dateOnly)) == "9/3/26")
            #expect(formatter.date(nil, style: .short) == "--")
        }

        @Test func relativeDatesKeepTheFormOfTheirColumn() {
            let formatter = make(relative: true)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let noonToday = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
            let yesterday = calendar.date(byAdding: .day, value: -1, to: noonToday) ?? noonToday
            #expect(plain(formatter.date(yesterday, style: .medium)) == "Yesterday at 12:00 PM")
            // Finder's "Yesterday, 5:16 PM" in the short form.
            #expect(plain(formatter.date(yesterday, style: .short)) == "Yesterday, 12:00 PM")
            #expect(plain(formatter.date(yesterday, style: .dateOnly)) == "Yesterday")
            #expect(plain(formatter.date(noonToday, style: .short)) == "Today, 12:00 PM")
            // Without the setting every date is written out.
            #expect(!plain(make().date(yesterday, style: .short)).contains("Yesterday"))
        }

        @Test func aColumnTakesTheLongestFormWhoseWidestDateFits() {
            let formatter = make(relative: true)
            // The dates a column is measured against are written out, with the longest names and two digits
            // everywhere.
            #expect(plain(formatter.widestDate(in: .full)) == "Wednesday, September 27, 2028 at 10:38 PM")
            #expect(plain(formatter.widestDate(in: .long)) == "September 27, 2028 at 10:38 PM")
            #expect(plain(formatter.widestDate(in: .medium)) == "Sep 27, 2028 at 10:38 PM")
            #expect(plain(formatter.widestDate(in: .short)) == "9/27/28, 10:38 PM")
            #expect(plain(formatter.widestDate(in: .dateOnly)) == "9/27/28")
            // Measured here by counting characters: 41, 30, 24, 17 and 7.
            func style(_ width: CGFloat) -> FileValueFormatter.DateStyle {
                formatter.dateStyle(fitting: width) { CGFloat($0.count) }
            }
            #expect(style(500) == .full)
            #expect(style(41) == .full)
            #expect(style(40) == .long)
            #expect(style(30) == .long)
            #expect(style(29) == .medium)
            #expect(style(24) == .medium)
            #expect(style(23) == .short)
            #expect(style(17) == .short)
            #expect(style(16) == .dateOnly)
            // Narrower than any form: still the shortest.
            #expect(style(2) == .dateOnly)
        }
    }
}
