import Foundation

/// Where browser code comes from. The compiler marks the statements it writes with their place in the `.lyns` file;
/// `strip` takes the marks out, and `script` makes a source map of them, for `lyns serve` only.
///
/// A mark is `\u{2}`, the file, `|`, the offset, `\u{2}`. An empty one only says that a new line starts here. (A string in
/// the JavaScript has no such character: it is escaped there.)
enum SourceMap {
    private static let sign: Character = "\u{2}"
    static let line = "\u{2}\u{2}"

    static func mark(_ src: Src, _ at: Int) -> String { "\(sign)\(src.file)|\(at)\(sign)" }

    /// The code as it goes to visitors.
    static func strip(_ js: String) -> String {
        guard js.contains(sign) else { return js }
        return js.split(separator: sign, omittingEmptySubsequences: false).enumerated().filter { $0.offset % 2 == 0 }.map { String($0.element) }.joined()
    }

    /// The parts of a file that its browser code was made of: event handlers, and the functions they call.
    struct Shown { let src: Src; var ranges: [Range<Int>] }

    /// Code with a line for each marked statement, and the map of these lines to the `.lyns` files.
    ///
    /// Of the text of those files, the map has the event handlers, which are in the page anyway: the rest can be code of
    /// the server, and others may get to the pages of `lyns serve`. An editor has the files themselves.
    static func script(_ marked: String, name: String, file: String, shown: [String: Shown], path: (String) -> String) -> (code: String, map: String) {
        var lines: [(text: String, at: (file: String, offset: Int)?)] = [("", nil)]
        for (i, part) in marked.split(separator: sign, omittingEmptySubsequences: false).enumerated() {
            if i % 2 == 1 {
                if lines.last!.text.isEmpty { lines.removeLast() }
                let at = part.lastIndex(of: "|").flatMap { bar in Int(part[part.index(after: bar)...]).map { (String(part[..<bar]), $0) } }
                lines.append(("", at))
                continue
            }
            for (n, text) in part.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if n > 0 { lines.append(("", nil)) }
                lines[lines.count - 1].text += text
            }
        }
        var files: [String] = []
        var was = (file: 0, line: 0, column: 0)
        let mappings = lines.map { l -> String in
            guard let at = l.at, let src = shown[at.file]?.src else { return "" }
            if !files.contains(at.file) { files.append(at.file) }
            let start = src.chars[..<at.offset].lastIndex(of: "\n").map { $0 + 1 } ?? 0
            let now = (file: files.firstIndex(of: at.file)!, line: src.line(at.offset) - 1, column: src[start..<at.offset].utf16.count)
            defer { was = now }
            return [0, now.file - was.file, now.line - was.line, now.column - was.column].map(vlq).joined()
        }
        if files.isEmpty { files = [file] }
        let map = LynValue.object(OrderedMap([
            ("version", .int(3)),
            ("sources", .array(files.map { .string("file:///\(address(path($0)))") })),
            ("sourcesContent", .array(files.map { .string(shown[$0].map(text) ?? "") })),
            ("names", .array([])),
            ("mappings", .string(mappings.joined(separator: ";")))
        ])).toJSONString()
        let code = lines.map(\.text).joined(separator: "\n")
        return (code + "\n//# sourceURL=lyn:///\(address(path(file))).\(name).js\n//# sourceMappingURL=data:application/json;charset=utf-8;base64,\(Data(map.utf8).base64EncodedString())", map)
    }

    private static func text(_ s: Shown) -> String {
        var keep = [Bool](repeating: false, count: s.src.chars.count)
        for r in s.ranges { for i in r { keep[i] = true } }
        return zip(s.src.chars, keep).map { c, keep in keep || c.isNewline ? String(c) : String(repeating: " ", count: c.utf16.count) }.joined()
    }

    private static func address(_ path: String) -> String {
        var allowed = CharacterSet(charactersIn: "/._-~")
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func vlq(_ n: Int) -> String {
        let digits = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        var v = n < 0 ? -n << 1 | 1 : n << 1
        var out = ""
        repeat {
            out.append(digits[v & 31 | (v >> 5 > 0 ? 32 : 0)])
            v >>= 5
        } while v > 0
        return out
    }
}
