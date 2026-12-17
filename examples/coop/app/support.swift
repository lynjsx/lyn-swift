import Foundation
import LynSwift

func now() -> String { ISO8601DateFormatter().string(from: Date()) }

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(secondsFromGMT: 0)!
    return c
}()

private func dayFormat() -> DateFormatter {
    let f = DateFormatter()
    f.calendar = utc
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = utc.timeZone
    f.dateFormat = "yyyy-MM-dd"
    return f
}

func today() -> String { dayFormat().string(from: Date()) }

/// The day some months after one: addMonths("2026-01-31", 1) is 2026-02-28
func addMonths(_ day: String, _ months: Int) -> String {
    let f = dayFormat()
    let from = f.date(from: day) ?? Date()
    return f.string(from: utc.date(byAdding: .month, value: months, to: from) ?? from)
}

func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
func peso(_ v: Double) -> String { "₱" + formatNumber(v, 2) }

/// A number from a query.
func asInt(_ value: LynValue?, default other: Int = 0) -> Int { value?.intValue ?? other }
