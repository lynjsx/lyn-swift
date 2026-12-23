import Foundation

/// A text that is the same only when its code points are. Swift's `==` also takes é as one code point and e with a mark behind it
/// for the same text, and the Kelvin sign for a K. A database, a file system and other programs don't, so to them two people can be
/// called that. Here it is the key of what belongs to one of them.
struct ExactText: Hashable, Sendable {
    let text: String
    init(_ text: String) { self.text = text }

    static func == (a: ExactText, b: ExactText) -> Bool { a.text.isExactly(b.text) }
    func hash(into hasher: inout Hasher) {
        for b in text.utf8 { hasher.combine(b) }
        hasher.combine(0xFF as UInt8)
    }
}

extension StringProtocol {
    func isExactly(_ other: some StringProtocol) -> Bool { utf8.elementsEqual(other.utf8) }
    func startsExactly(with other: some StringProtocol) -> Bool { utf8.starts(with: other.utf8) }

    /// The parts between a sign of ASCII, which is found with a combining mark behind it too: for Swift the two are one
    /// character, and another one than the sign. Browsers, servers and file systems see the sign.
    func parts(at sign: Unicode.Scalar, maxSplits: Int = .max, omittingEmpty: Bool = true) -> [String] {
        Substring(self).utf8.split(separator: UInt8(ascii: sign), maxSplits: maxSplits, omittingEmptySubsequences: omittingEmpty).map { String(Substring($0)) }
    }

    /// Where the sign is first, found in the same way.
    func firstPlace(of sign: Unicode.Scalar) -> Index? { utf8.firstIndex(of: UInt8(ascii: sign)) }
    /// What follows that place.
    func rest(after place: Index) -> String { String(self[utf8.index(after: place)...]) }
}

extension Sequence<String> {
    func containsExactly(_ text: String) -> Bool { contains { $0.isExactly(text) } }
    /// Each text once.
    var uniqueExactly: [String] { var seen: Set<ExactText> = []; return filter { seen.insert(ExactText($0)).inserted } }
}
