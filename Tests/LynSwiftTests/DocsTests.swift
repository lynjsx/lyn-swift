import XCTest
@testable import LynSwift

/// Compiles the Swift code blocks of README.md, llms.txt and docs/*.md, so the guides can't drift from the framework.
///
/// - A block whose first line is `// some/path.lyns` or `// some/path.swift` is that file of a small app. The same path
///   again in a guide starts a new version of the app: the files so far, with that one replaced.
/// - Any other ```swift block is the body of a function in one of the app's Swift files.
/// - A block after `<!-- no-check -->` is skipped.
///
/// Each app goes through the .lyns compiler, its Swift through swiftc's type checker, and its JavaScript through
/// `node --check`.
final class DocsTests: XCTestCase {
    private static let repo = CompiledAppTests.repo
    private struct App { var files: [String: String] = [:]; var fragments: [String] = [] }

    private static func guides() throws -> [String] {
        ["README.md", "llms.txt"] + (try FileManager.default.contentsOfDirectory(atPath: repo + "/docs")).filter { $0.hasSuffix(".md") }.sorted().map { "docs/" + $0 }
    }

    private static func read(_ guide: String) throws -> String { try String(contentsOfFile: repo + "/" + guide, encoding: .utf8) }

    private static func apps(_ markdown: String) -> [App] {
        var out = [App()]
        var block: [String]?
        var skip = false
        for line in markdown.components(separatedBy: "\n") {
            guard let lines = block else {
                if line == "```swift" { block = [] } else if !line.isEmpty { skip = line == "<!-- no-check -->" }
                continue
            }
            if line != "```" { block = lines + [line]; continue }
            block = nil
            defer { skip = false }
            if skip { continue }
            let code = lines.joined(separator: "\n") + "\n"
            if let path = lines.first?.firstMatch(of: /^\/\/ ([\w\[\].\/-]+\.(lyns|swift))$/).map({ String($0.1) }) {
                if out.last!.files[path] != nil { out.append(App(files: out.last!.files)) }
                out[out.count - 1].files[path] = code
            } else { out[out.count - 1].fragments.append(code) }
        }
        return out.filter { !$0.files.isEmpty || !$0.fragments.isEmpty }
    }

    /// The code in the admin console's Docs tab, and in the texts that its page and Studio's get, as apps.
    private static func consoleGuides() throws -> [App] {
        var blocks: [String] = []
        for section in PortInfo.adminDocs().arrayValue ?? [] {
            for m in (section["html"]?.stringValue ?? "").matches(of: /<pre>([\s\S]*?)<\/pre>/) { 
                blocks.append([("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")].reduce(String(m.1)) { $0.replacingOccurrences(of: $1.0, with: $1.1) })
            }
        }
        XCTAssertGreaterThan(blocks.count, 12)
        let named = ["{nameJson}": "\"R&D\"", "{iconJson}": "\"folder\"", "{descriptionJson}": "\"\"", "{order}": "4", "{nextOrder}": "5", "{slugIdent}": "r_d", "{name}": "R&D"]
        let snippet = named.reduce(PortInfo.adminText["groupSnippet"]!) { $0.replacingOccurrences(of: $1.key, with: $1.value) }.components(separatedBy: "\n\n")
        XCTAssertEqual(snippet.count, 2)
        blocks += [PortInfo.adminText["emptyCode"]!, "Admin.group" + snippet[0].components(separatedBy: "Admin.group")[1], "// ui/api/more.lyns\n" + snippet[1]]
        return apps(blocks.map { "```swift\n" + ($0.hasPrefix("return [") ? "let _: LynValue = [" + $0.dropFirst(8) : $0) + "\n```" }.joined(separator: "\n"))
    }

    private static func run(_ args: [String]) throws -> (status: Int32, output: String) {
        let (status, output) = try AppBuilder.run(args)
        return (status, output)
    }

    func testTheCodeOfTheGuidesCompiles() throws {
        // Where swift build put the framework's module, next to these tests
        #if os(Linux)
        let products = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().path
        let systemModules = ["CLynOpenSSL", "CLynSQLite", "CLynStdio", "CLynJail"].flatMap { ["-Xcc", "-fmodule-map-file=\(Self.repo)/Sources/\($0)/module.modulemap"] }
        #else
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().path
        let systemModules: [String] = []
        #endif
        let modules = [products, products + "/Modules"].first { FileManager.default.fileExists(atPath: $0 + "/LynSwift.swiftmodule") }
        var js = ""
        let all = try Self.guides().map { ($0, Self.apps(try Self.read($0))) } + [("the console's texts", try Self.consoleGuides())]
        for (guide, apps) in all {
            for (i, app) in apps.enumerated() {
                var files = app.files
                files["lyn.json"] = files["app/bootstrap.swift"] == nil ? "{}" : "{ \"bootstrap\": \"app/bootstrap.swift\" }"
                if !app.fragments.isEmpty {
                    files["app/fragments.swift"] = "import Foundation\nimport LynSwift\n" + app.fragments.enumerated().map { "\nfunc __fragment\($0.offset)() throws {\n\($0.element)}\n" }.joined()
                }
                if !files.keys.contains(where: { $0.hasSuffix(".lyns") }) { files["ui/pages/index.lyns"] = "func Index() -> LynNode { return (<p>Hello</p>) }\n" }
                let dir = try CompiledAppTests.write(files)
                defer { try? FileManager.default.removeItem(atPath: dir) }
                let project = LynProject(rootDir: dir)
                do { try AppBuilder(project: project).write() } catch { XCTFail("\(guide) (\(i)): \(error.localizedDescription)"); continue }
                js += project.compiledFiles.map(\.jsCode).joined(separator: "\n") + "\n"
                guard let modules else { continue }
                let sources = project.cacheDir + "/app/Sources/App"
                let swift = try FileManager.default.contentsOfDirectory(atPath: sources).map { sources + "/" + $0 }
                let check = try Self.run(["swiftc", "-typecheck", "-suppress-warnings", "-swift-version", "6", "-I", modules] + systemModules + swift)
                XCTAssertEqual(check.status, 0, "\(guide) (\(i)):\n" + check.output.components(separatedBy: "\n").filter { $0.contains(": error: ") }.joined(separator: "\n"))
            }
        }
        let script = (NSTemporaryDirectory() as NSString).appendingPathComponent("lyn-docs-\(UUID().uuidString).js")
        try js.write(toFile: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: script) }
        let node = try Self.run(["node", "--check", script])
        XCTAssertEqual(node.status, 0, node.output)
    }

    /// A heading's link, as GitHub makes it.
    private static func anchors(_ markdown: String) -> Set<String> {
        var out: Set<String> = []
        var inCode = false
        for line in markdown.components(separatedBy: "\n") {
            if line.hasPrefix("```") { inCode.toggle() }
            guard !inCode, line.hasPrefix("#") else { continue }
            let text = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).lowercased()
            out.insert(String(text.compactMap { $0 == " " ? "-" : $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : nil }))
        }
        return out
    }

    func testTheLinksOfTheGuidesLeadSomewhere() throws {
        for guide in try Self.guides() {
            let text = try Self.read(guide)
            let plain = text.replacingOccurrences(of: "```[\\s\\S]*?\n```", with: "", options: .regularExpression)
            for m in plain.matches(of: /\]\(([^)\s]+)\)/) {
                let target = String(m.1)
                if target.contains("://") || target.hasPrefix("mailto:") { continue }
                let parts = target.components(separatedBy: "#")
                let file = parts[0].isEmpty ? guide : ((guide as NSString).deletingLastPathComponent as NSString).appendingPathComponent(parts[0])
                let full = URL(fileURLWithPath: Self.repo + "/" + file).standardizedFileURL.path
                guard FileManager.default.fileExists(atPath: full) else { XCTFail("\(guide): there is no file for \(target)"); continue }
                if parts.count > 1 { XCTAssertTrue(Self.anchors(try String(contentsOfFile: full, encoding: .utf8)).contains(parts[1]), "\(guide): there is no heading for \(target)") }
            }
        }
    }

    func testNoTextSpeaksOfAnotherLanguage() throws {
        let texts = [PortInfo.json(PortInfo.studioText), PortInfo.json(PortInfo.adminText), PortInfo.adminDocs(), PortInfo.builtinMiddleware].map { $0.toJSONString() }
        for word in ["<?php", "$app", "#[", "Admin::", "Db::", "Auth::", "boot.php", "PHP", ".lyn<", "->", "null<", "Lyn\\\\"] {
            for t in texts { XCTAssertFalse(t.replacingOccurrences(of: "-> ", with: "").contains(word), "\(word): \(t.range(of: word).map { t[$0.lowerBound...].prefix(60) } ?? "")") }
        }
    }
}
