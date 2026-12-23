import Foundation

/// The one place that takes secrets out of the messages that Lyn Studio and the Admin Console show or keep: a driver's
/// message can repeat the address it was given, password included.
enum Mask {
    static let text = "••••••••"
    private static let characters = 1000
    /// More of a message than this isn't even looked at
    private static let bytes = 64 << 10
    /// What a shell sets to a path, not to a secret, whatever the name looks like
    private static let paths: Set<String> = ["PWD", "OLDPWD", "SSH_AUTH_SOCK"]

    static func message(_ error: any Error) -> String { message(error.localizedDescription) }

    /// What `secrets(_:)` leaves of a message, at most 1,000 characters of it.
    static func message(_ message: String) -> String { cut(secrets(start(message, bytes)), characters) }

    /// A text without the user and password of an address (also one that can't be parsed, or without a scheme), the values
    /// of `password=` and the like, and the values of the settings that are secret.
    static func secrets(_ given: String) -> String { secrets(given, known: known()) }

    /// - known: what `known()` gave, for who asks many times
    static func secrets(_ given: String, known: [String]) -> String {
        var text = given
        for secret in known where text.contains(secret) { text = text.replacingOccurrences(of: secret, with: Self.text) }
        if text.utf8.contains(0x40) { text = addresses(text) }
        guard text.utf8.contains(0x3D) else { return text }
        let all = NSRange(text.startIndex..., in: text)
        return passwords.stringByReplacingMatches(in: text, range: all, withTemplate: "$1\(Self.text)")
    }
    private static let passwords = try! NSRegularExpression(pattern: #"((?:password|passwd|pwd)\s*=\s*)(?:"[^"]*"?|'[^']*'?|[^\s;,&)]+)"#, options: .caseInsensitive)

    /// The values of the settings that are secret, as they are and as a URL has them, the longest first.
    static func known() -> [String] {
        var found: Set<String> = []
        for (key, value) in Env.secrets() where value.unicodeScalars.count >= 4 && !paths.contains(key) && !isFolder(value) { // (a shorter one is in every text)
            found.insert(value)
            if let form = value.addingPercentEncoding(withAllowedCharacters: unreserved) { found.insert(form) }
        }
        return found.sorted { ($0.utf8.count, $0) > ($1.utf8.count, $1) }
    }
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// (the app's own folder is in the message of each error that names one of its files)
    private static func isFolder(_ value: String) -> Bool {
        var isFolder: ObjCBool = false
        return value.hasPrefix("/") && FileManager.default.fileExists(atPath: value, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// Each word without what an address in it has before its last @ (S3cr/et@1 is a password somebody has).
    private static func addresses(_ text: String) -> String {
        let bytes = Array(text.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            if isSpace(bytes[i]) { out.append(bytes[i]); i += 1; continue }
            var end = i + 1
            while end < bytes.count && !isSpace(bytes[end]) { end += 1 }
            out += address(bytes[i..<end])
            i = end
        }
        return String(decoding: out, as: UTF8.self)
    }
    private static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || (0x09...0x0D).contains(c) }

    /// redis://app:secret@host, and app:secret@host as many clients are given it. ann@x.example has no password and stays.
    private static func address(_ word: ArraySlice<UInt8>) -> [UInt8] {
        guard let at = word.lastIndex(of: 0x40) else { return Array(word) }
        let before = word[..<at], mask = Array(text.utf8)
        var i = before.startIndex
        while i + 2 < before.endIndex {
            if before[i] == 0x3A && before[i + 1] == 0x2F && before[i + 2] == 0x2F { return Array(before[...(i + 2)]) + mask + Array(word[at...]) }
            i += 1
        }
        // The first colon with something behind it; not one after a closing quote, as in {"id":7,"to":"ann@x.example"}
        for colon in before.indices where before[colon] == 0x3A && colon + 1 < at && !quoteEnds(before[..<colon]) {
            let from = before[..<colon].lastIndex { opening.contains($0) }.map { $0 + 1 } ?? before.startIndex
            return Array(before[..<from]) + mask + Array(word[at...])
        }
        return Array(word)
    }
    private static let opening = Set("\"'`(<[{=,;".utf8), quotes = Set("\"'".utf8), signs = Set("(<[{=,;:`".utf8)

    /// Whether a text ends with a quote that closes: one at the start, or after a sign (`dsn=':secret@host'`), opens.
    private static func quoteEnds(_ text: ArraySlice<UInt8>) -> Bool {
        guard let last = text.last, quotes.contains(last) else { return false }
        // (also \", in JSON that is a text of other JSON)
        guard let name = text.suffix(8).last(where: { !quotes.contains($0) && $0 != 0x5C }) else { return false }
        return !signs.contains(name)
    }

    // MARK: Cutting

    /// The first `count` bytes of a text, without half a character at the end; then … when there was more.
    static func start(_ text: String, _ count: Int) -> String { Redactor.cut(text, count, "…") }

    /// The first `count` characters (code points) of a text, then `end` when there was more.
    static func cut(_ text: String, _ count: Int, _ end: String = "…") -> String {
        if text.utf8.count <= count { return text }
        let all = text.unicodeScalars
        guard let at = all.index(all.startIndex, offsetBy: count, limitedBy: all.endIndex), at < all.endIndex else { return text }
        return String(all[..<at]) + end
    }
}
