import Foundation

/// CSV as RFC 4180 has it: quoted fields with commas, quotes and line breaks in them, and lines that end with \n or \r\n.
public enum Csv {
    /// The rows under the header line, by column name (in small letters, without the spaces around it). Empty lines are left out.
    public static func parse(_ text: String) -> (headers: [String], rows: [[String: String]]) {
        var lines = records(text)
        guard !lines.isEmpty else { return ([], []) }
        let headers = lines.removeFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let rows = lines.map { fields in
            var row: [String: String] = [:]
            for (i, h) in headers.enumerated() where !h.isEmpty {
                row[h] = i < fields.count ? fields[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
            return row
        }
        return (headers, rows)
    }

    /// Every line's fields.
    public static func records(_ text: String) -> [[String]] {
        var out: [[String]] = [], fields: [String] = [], field = "", quoted = false
        func endLine() {
            fields.append(field)
            if fields.contains(where: { !$0.allSatisfy(\.isWhitespace) }) { out.append(fields) }
            fields = []
            field = ""
        }
        var chars = Array(text)[...]
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        while let c = chars.popFirst() { // "\r\n" is one Character
            if quoted {
                if c != "\"" { field.append(c) } else if chars.first == "\"" { field.append(chars.removeFirst()) } else { quoted = false }
            } else if c == "\"" { quoted = true } else if c == "," { fields.append(field); field = "" } else if c.isNewline { endLine() } else { field.append(c) }
        }
        endLine()
        return out
    }

    /// One line, with its line break: Csv.line(["a", "b, c"]) is a,"b, c"
    public static func line(_ fields: [String]) -> String {
        fields.map { f in
            f.contains { $0 == "," || $0 == "\"" || $0.isNewline } ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f
        }.joined(separator: ",") + "\n"
    }
}
