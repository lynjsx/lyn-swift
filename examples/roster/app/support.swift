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
func formatShortDateTime(_ time: Int64) -> String { format(Date(timeIntervalSince1970: TimeInterval(time)), "MMM d, HH:mm") }
func daysFromToday(_ days: Int) -> String { formatDate(Date().addingTimeInterval(Double(days) * 86400)) }

func round2(_ value: Double) -> Double { (value * 100).rounded() / 100 }
func formatMoney2(_ value: Double) -> String { formatNumber(value, 2) }
