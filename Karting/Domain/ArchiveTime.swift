import Foundation

enum ArchiveTime {
    static let moscow = TimeZone(identifier: "Europe/Moscow")!

    static let archiveDate = Date.FormatStyle(date: .numeric, time: .omitted, locale: Locale(identifier: "ru_RU"),
                                              timeZone: ArchiveTime.moscow)
    static let archiveClock = Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(identifier: "ru_RU"),
                                               timeZone: ArchiveTime.moscow)
    static let displayDate = Date.FormatStyle(date: .numeric, time: .omitted, timeZone: moscow)
    static let displayClock = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: moscow)

    static func displayDate(_ archiveDate: String) -> String {
        date(archiveDate, format: "dd.MM.yyyy")?.formatted(displayDate) ?? archiveDate
    }

    static func day(containing date: Date) -> ClosedRange<Date>? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = moscow
        return calendar.dateInterval(of: .day, for: date).map { $0.start...$0.end }
    }

    static func milliseconds(_ text: String?) -> Int? {
        guard let text else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let value = Double(part), value.isFinite, value >= 0 else { return nil }
            seconds = seconds * 60 + value
        }
        guard seconds > 0 else { return nil }
        return Int(exactly: (seconds * 1000).rounded())
    }

    static func formatted(_ milliseconds: Int) -> String {
        let seconds = milliseconds / 1000
        let remainder = milliseconds % 1000
        if seconds < 60 { return String(format: "%d.%03d", seconds, remainder) }
        if seconds < 3600 { return String(format: "%d:%02d.%03d", seconds / 60, seconds % 60, remainder) }
        return String(format: "%d:%02d:%02d.%03d", seconds / 3600, seconds / 60 % 60, seconds % 60, remainder)
    }

    static func date(_ text: String?, format: String) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = moscow
        formatter.dateFormat = format
        return formatter.date(from: text)
    }
}
