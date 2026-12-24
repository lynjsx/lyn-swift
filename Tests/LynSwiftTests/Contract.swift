import Foundation
@testable import LynSwift

/// The answers that Studio and the Admin Console have to give, as Fixtures/studio-api.shapes writes them down (they are those
/// of lyn-php): names and types, nothing missing and nothing more.
final class Contract {
    indirect enum Shape {
        case object([(name: String?, isOptional: Bool, shape: Shape)])
        case list(Shape), anyOf([Shape]), text(String)
        case string, number, bool, null, any, yes
    }

    private(set) var shapes: [String: Shape] = [:]
    /// What the answers so far had something in
    private var seen: Set<String> = []

    /// What the contract says of the console in its text
    private static let inWords = """

    login = {ok: true, user: {id: number|string|null, name: string|null, email: string|null, role: string|null}}
    dev-login = {ok: true, user: {id: number|string|null, name: string|null, email: string|null, role: string|null}}
    logout = {ok: true}
    invoke = {ok: true, status: number, result: any, durationMs: number}
    docs = {ok: true, sections: [{id: string, label: string, icon: string, keywords: string, html: string}]}
    """

    init() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/studio-api.shapes")
        let parts = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n## ")
        for (area, text) in [("studio", parts[1]), ("admin", parts[2] + Self.inWords)] {
            var reader = Reader(text.drop { $0 != "\n" })
            while let name = reader.next() {
                _ = reader.next() // =
                shapes["\(area) \(name)"] = reader.shape()
            }
        }
    }

    /// The actions of an area, in order.
    func actions(_ area: String) -> [String] { shapes.keys.filter { $0.hasPrefix(area + " ") }.map { String($0.dropFirst(area.count + 1)) }.sorted() }

    /// What is wrong with an answer: [] when it is as it should be.
    func check(_ area: String, _ action: String, _ json: LynValue) -> [String] {
        guard let shape = shapes["\(area) \(action)"] else { return ["\(area) \(action) isn't in the contract"] }
        let (wrong, found) = Self.compare(shape, json, "\(area) \(action)")
        seen.formUnion(found)
        return wrong
    }

    /// The names of an area that no answer so far had with something in them. (Not those that may be missing.)
    func unseen(_ area: String) -> [String] {
        Set(actions(area).flatMap { Self.paths(shapes["\(area) \($0)"]!, "\(area) \($0)") }).subtracting(seen).sorted()
    }

    private static func compare(_ shape: Shape, _ value: LynValue, _ path: String) -> (wrong: [String], seen: [String]) {
        func ok(_ is: Bool) -> ([String], [String]) { (`is` ? [] : ["\(path): \(value.toJSONString().prefix(80)) isn't \("\(shape)".prefix(80))"], []) }
        switch (shape, value) {
        case (.anyOf(let shapes), _):
            let tried = shapes.map { compare($0, value, path) }
            return tried.first { $0.wrong.isEmpty } ?? tried.min { $0.wrong.count < $1.wrong.count }!
        case (.object(let fields), .object(let map)):
            var wrong = fields.compactMap { f in f.name.flatMap { !f.isOptional && map[$0] == nil ? "\(path): lacks \($0)" : nil } }, seen: [String] = []
            for (name, item) in map {
                guard let f = fields.first(where: { $0.name == name }) ?? fields.first(where: { $0.name == nil }) else { wrong.append("\(path): has \(name), which isn't in the contract"); continue }
                let at = path + "." + (f.name ?? "*"), inside = compare(f.shape, item, at)
                wrong += inside.wrong
                seen += [at] + inside.seen
            }
            return (wrong, seen)
        case (.list(let shape), .array(let list)):
            let all = list.map { compare(shape, $0, path + "[]") }
            return (all.flatMap(\.wrong), all.flatMap { [path + "[]"] + $0.seen })
        case (.text(let t), _): return ok(value.stringValue == t)
        case (.any, _): return ok(true)
        case (.string, .string), (.number, .int), (.number, .double), (.bool, .bool), (.yes, .bool(true)), (.null, .null): return ok(true)
        default: return ok(false)
        }
    }

    private static func paths(_ shape: Shape, _ path: String) -> [String] {
        switch shape {
        case .anyOf(let shapes): return shapes.flatMap { paths($0, path) }
        case .list(let s): return [path + "[]"] + paths(s, path + "[]")
        case .object(let fields): return fields.filter { !$0.isOptional }.flatMap { f in [path + "." + (f.name ?? "*")] + paths(f.shape, path + "." + (f.name ?? "*")) }
        default: return []
        }
    }

    private struct Reader {
        var tokens: [String]
        var at = 0
        init(_ text: Substring) { tokens = text.matches(of: /"[^"]*"|<\w+>|[\w\/-]+|[{}\[\]:,|?=]/).map { String($0.output) } }
        mutating func next() -> String? { defer { at += 1 }; return at < tokens.count ? tokens[at] : nil }
        private var peek: String { at < tokens.count ? tokens[at] : "" }

        mutating func shape() -> Shape {
            var all = [single()]
            while peek == "|" { at += 1; all.append(single()) }
            return all.count == 1 ? all[0] : .anyOf(all)
        }

        private mutating func single() -> Shape {
            let token = next() ?? ""
            switch token {
            case "string": return .string
            case "number": return .number
            case "bool": return .bool
            case "null": return .null
            case "any": return .any
            case "true": return .yes
            case "[": defer { at += 1 }; return .list(shape())
            case "{":
                var fields: [(String?, Bool, Shape)] = []
                while let name = next(), name != "}" {
                    if name == "," { continue }
                    let isOptional = peek == "?"
                    at += isOptional ? 2 : 1
                    fields.append((name.hasPrefix("<") ? nil : name, isOptional, shape()))
                }
                return .object(fields)
            default: return .text(String(token.dropFirst().dropLast()))
            }
        }
    }
}
