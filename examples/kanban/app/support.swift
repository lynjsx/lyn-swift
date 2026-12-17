import Foundation
import LynSwift

func unixTime() -> Int64 { Int64(Date().timeIntervalSince1970) }

private func format(_ date: Date, _ pattern: String) -> String {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(secondsFromGMT: 0)
    f.dateFormat = pattern
    return f.string(from: date)
}

func formatDate(_ date: Date) -> String { format(date, "yyyy-MM-dd") }
func formatDateTime(_ time: Int64) -> String { format(Date(timeIntervalSince1970: TimeInterval(time)), "yyyy-MM-dd HH:mm:ss") }
func formatShortDateTime(_ time: Int64) -> String { format(Date(timeIntervalSince1970: TimeInterval(time)), "MMM d, HH:mm") }
func daysFromToday(_ days: Int) -> String { formatDate(Date().addingTimeInterval(Double(days) * 86400)) }

func initials(_ name: String) -> String {
    let parts = name.split(separator: " ")
    guard let first = parts.first, let last = parts.last else { return "?" }
    return (parts.count == 1 ? String(first.prefix(2)) : String(first.prefix(1)) + String(last.prefix(1))).uppercased()
}

/// A number from a form or a URL, where it may be text.
func asInt(_ value: LynValue?, default other: Int = 0) -> Int {
    value?.intValue ?? value?.stringValue.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? other
}
