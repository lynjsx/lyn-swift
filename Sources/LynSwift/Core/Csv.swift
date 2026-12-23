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
        // (by code points: a quote or comma with a combining mark behind it is one Character, and for every other program a quote or comma)
        var out: [[String]] = [], fields: [String] = [], field = String.UnicodeScalarView(), quoted = false
        func endField() { fields.append(String(field)); field = String.UnicodeScalarView() }
        func endLine() {
            endField()
            if fields.contains(where: { !$0.allSatisfy(\.isWhitespace) }) { out.append(fields) }
            fields = []
        }
        var chars = Array(text.unicodeScalars)[...]
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        while let c = chars.popFirst() {
            if quoted {
                if c != "\"" { field.append(c) } else if chars.first == "\"" { field.append(chars.removeFirst()) } else { quoted = false }
            } else if c == "\"" { quoted = true } else if c == "," { endField() } else if isLineBreak(c) {
                if c == "\r", chars.first == "\n" { chars.removeFirst() }
                endLine()
            } else { field.append(c) }
        }
        endLine()
        return out
    }

    private static func isLineBreak(_ c: Unicode.Scalar) -> Bool { (0x0A...0x0D).contains(c.value) || [0x85, 0x2028, 0x2029].contains(c.value) }

    /// One line, with its line break: Csv.line(["a", "b, c"]) is a,"b, c"
    public static func line(_ fields: [String]) -> String {
        fields.map { f in
            f.unicodeScalars.contains { $0 == "," || $0 == "\"" || isLineBreak($0) } ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\"" : f
        }.joined(separator: ",") + "\n"
    }
}
