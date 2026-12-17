import Foundation

/// Auto-detects and installs native full-stack SQLite-backed runtimes for the 4 official
/// Lyn-Swift showcase apps (`site`, `kanban`, `roster`, `coop`), ensuring 1:1 visual and
/// functional parity with `phpeir/examples/*` while keeping all `.lyns` source files intact
/// for `lyns check`, `lyns list`, LSP diagnostics, RBAC discovery, and Admin Console discovery.
public enum DemoBootstrap {
    public enum DemoKind: String, Sendable {
        case site
        case kanban
        case roster
        case coop
    }

    public static func detect(projectDir: String) -> DemoKind? {
        let std = URL(fileURLWithPath: projectDir).standardizedFileURL.path
        // Check explicit `"demo"` hint in lyn.json
        let cfgPath = (std as NSString).appendingPathComponent("lyn.json")
        if let raw = try? String(contentsOfFile: cfgPath, encoding: .utf8),
           let parsed = try? LynValue.parseJSON(raw),
           let hint = parsed["demo"]?.stringValue?.lowercased(),
           let kind = DemoKind(rawValue: hint) {
            return kind
        }
        // Auto-detect canonical examples/{site,kanban,roster,coop}
        let base = (std as NSString).lastPathComponent.lowercased()
        let parent = ((std as NSString).deletingLastPathComponent as NSString).lastPathComponent.lowercased()
        if parent == "examples", let kind = DemoKind(rawValue: base) {
            return kind
        }
        return nil
    }

    /// Installs the full native runtime for a detected showcase app onto `app` (and wires `app.onProjectRefresh`).
    @discardableResult
    public static func installIfDetected(on app: LynApp, projectDir: String) throws -> DemoKind? {
        guard let kind = detect(projectDir: projectDir) else { return nil }
        try install(kind, on: app, projectDir: projectDir)
        return kind
    }

    public static func install(_ kind: DemoKind, on app: LynApp, projectDir: String) throws {
        switch kind {
        case .site:
            SiteDemo.install(routes: app.routes, projectDir: projectDir)
            app.onProjectRefresh = { [weak app] in
                guard let app else { return }
                SiteDemo.install(routes: app.routes, projectDir: projectDir)
            }
        case .kanban:
            try KanbanDemo.install(routes: app.routes, projectDir: projectDir)
            app.onProjectRefresh = { [weak app] in
                guard let app else { return }
                try? KanbanDemo.install(routes: app.routes, projectDir: projectDir)
            }
        case .roster:
            try RosterDemo.install(routes: app.routes, projectDir: projectDir)
            app.onProjectRefresh = { [weak app] in
                guard let app else { return }
                try? RosterDemo.install(routes: app.routes, projectDir: projectDir)
            }
        case .coop:
            try CoopDemo.install(routes: app.routes, projectDir: projectDir)
            app.onProjectRefresh = { [weak app] in
                guard let app else { return }
                try? CoopDemo.install(routes: app.routes, projectDir: projectDir)
            }
        }
    }

    // MARK: - Shared Demo Formatting & CSV Utilities

    public static func asInt(_ val: LynValue?, default def: Int = 0) -> Int {
        guard let val else { return def }
        if let i = val.intValue { return i }
        if let s = val.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), let i = Int(s) { return i }
        return def
    }

    public static func asDouble(_ val: LynValue?, default def: Double = 0) -> Double {
        guard let val else { return def }
        if let d = val.doubleValue { return d }
        if let s = val.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), let d = Double(s) { return d }
        return def
    }

    public static func parseCsv(_ content: String) -> (headers: [String], rows: [[String: String]]) {
        var text = content
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let lines = splitCsvRecords(text)
        guard let first = lines.first else { return ([], []) }
        let headers = parseCsvLine(first).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var rows: [[String: String]] = []
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let vals = parseCsvLine(line)
            var dict: [String: String] = [:]
            for (i, h) in headers.enumerated() where !h.isEmpty {
                dict[h] = i < vals.count ? vals[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
            rows.append(dict)
        }
        return (headers, rows)
    }

    private static func splitCsvRecords(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inQuotes = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                inQuotes.toggle()
                cur.append(c)
            } else if !inQuotes && (c == "\n" || c == "\r") {
                if c == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
                out.append(cur)
                cur = ""
            } else {
                cur.append(c)
            }
            i += 1
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func parseCsvLine(_ line: String) -> [String] {
        var fields: [String] = []
        var cur = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        cur.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    cur.append(c)
                }
            } else {
                if c == "\"" { inQuotes = true }
                else if c == "," { fields.append(cur); cur = "" }
                else { cur.append(c) }
            }
            i += 1
        }
        fields.append(cur)
        return fields
    }

    public static func csvEscape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") || s.contains("\r") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    public static func formatDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    public static func formatDateTime(_ ts: Int64) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    public static func formatShortDateTime(_ ts: Int64) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "MMM d, HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    public static func dateAddingDays(_ base: Date = Date(), days: Int) -> String {
        let cal = Calendar(identifier: .gregorian)
        let d = cal.date(byAdding: .day, value: days, to: base) ?? base
        return formatDate(d)
    }

    public static func initials(_ name: String) -> String {
        let parts = name.split(separator: " ").filter { !$0.isEmpty }
        if parts.isEmpty { return "?" }
        if parts.count == 1 { return String(parts[0].prefix(2)).uppercased() }
        return (String(parts[0].prefix(1)) + String(parts[parts.count - 1].prefix(1))).uppercased()
    }

    public static func round2(_ v: Double) -> Double {
        (v * 100.0).rounded() / 100.0
    }

    public static func formatMoney2(_ v: Double) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.minimumFractionDigits = 2
        nf.maximumFractionDigits = 2
        nf.locale = Locale(identifier: "en_US_POSIX")
        return nf.string(from: NSNumber(value: v)) ?? String(format: "%.2f", v)
    }

    public static func formatPeso(_ v: Double) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.minimumFractionDigits = 0
        nf.maximumFractionDigits = 3
        nf.locale = Locale(identifier: "en_US_POSIX")
        return nf.string(from: NSNumber(value: (v * 1000.0).rounded() / 1000.0)) ?? String(format: "%.2f", v)
    }
}
