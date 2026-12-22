import XCTest
@testable import LynSwift

/// `lyns lsp` shows what swiftc says of a page, at its line: names that aren't declared, types that don't fit.
final class LspSwiftcTests: XCTestCase {
    private static let clean = """
    import LynSwift

    func Index() -> LynNode {
        var count = state(0)
        let label = "items"
        Page.title("Index")
        return (
            <div><p>{label}</p><button onClick={() => count += 1}>{count}</button></div>
        )
    }

    """

    /// (line, start, end, source, message) of each diagnostic
    private func said(_ diags: [LynValue]) -> [String] {
        diags.map { d in
            let at = { (p: String) in d["range"]?[p]?["character"]?.intValue ?? -1 }
            return "\(d["range"]?["start"]?["line"]?.intValue ?? -1):\(at("start"))-\(at("end")) \(d["source"]?.stringValue ?? "") \(d["message"]?.stringValue ?? "")"
        }
    }

    /// What swiftc says. (A Linux without what it needs to check skips the test; a Mac doesn't.)
    private func swiftc(_ lsp: LspServer, _ uri: String, _ text: String) throws -> [String] {
        do {
            return said(try lsp.swiftDiagnostics(uri: uri, text: text))
        } catch let e as SwiftCheck.Unavailable {
            #if os(Linux)
            throw XCTSkip("swiftc can't check here: \(e)")
            #else
            throw e
            #endif
        }
    }

    private func project() throws -> (dir: String, uri: String) {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("lyn lsp swiftc \(LynCrypto.randomHex(6))")
        try FileManager.default.createDirectory(atPath: dir + "/ui/pages", withIntermediateDirectories: true)
        try "{}".write(toFile: dir + "/lyn.json", atomically: true, encoding: .utf8)
        try Self.clean.write(toFile: dir + "/ui/pages/index.lyns", atomically: true, encoding: .utf8)
        return (dir, URL(fileURLWithPath: dir + "/ui/pages/index.lyns").absoluteString)
    }

    func testSwiftcErrorsAreAtTheirLineOfThePage() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let lsp = LspServer()

        // (c) a clean page: nothing
        XCTAssertEqual(lsp.diagnostics(uri: uri, text: Self.clean).count, 0)
        XCTAssertEqual(try swiftc(lsp, uri, Self.clean), [])
        // (a) a name that isn't declared, in swiftc's words, on the name
        let undefined = Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(nosuchvar)")
        XCTAssertEqual(lsp.diagnostics(uri: uri, text: undefined).count, 0)
        XCTAssertEqual(try swiftc(lsp, uri, undefined), ["5:15-24 swiftc cannot find 'nosuchvar' in scope"])
        // ... and in markup the server renders
        let markup = Self.clean.replacingOccurrences(of: "<p>{label}</p>", with: "<p>{labl}</p>")
        XCTAssertEqual(try swiftc(lsp, uri, markup), ["7:17-21 swiftc cannot find 'labl' in scope"])
        // ... a type that doesn't fit
        let type = Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(42)")
        XCTAssertEqual(try swiftc(lsp, uri, type).first?.hasPrefix("5:4-18 swiftc cannot convert value of type 'Int'"), true)
        // (b) a trailing `+`: no expression after it is Lyn's error, at its line
        let plus = Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(\"Index\") +")
        XCTAssertEqual(said(lsp.diagnostics(uri: uri, text: plus)), ["5:24-34 lyn-swift expected expression after operator"])
        // ... and one that Swift reads on the next line, swiftc's
        let next = Self.clean.replacingOccurrences(of: "let label = \"items\"", with: "let label = \"items\" +")
        XCTAssertEqual(lsp.diagnostics(uri: uri, text: next).count, 0)
        XCTAssertEqual(try swiftc(lsp, uri, next).first?.hasPrefix("4:4-25 swiftc binary operator '+' cannot be applied"), true)
    }

    func testTheServerPublishesSwiftcErrorsAfterLynsOwn() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let got = Locked<[LynValue]>([])
        _ = try swiftc(LspServer(), uri, Self.clean)
        let lsp = LspServer(sendNotification: { m in got.withLock { $0.append(m) } }, hostChecks: true)
        func open(_ text: String) {
            _ = lsp.handleMessage(.object([("jsonrpc", .string("2.0")), ("method", .string("textDocument/didOpen")), ("params", .object([
                ("textDocument", .object([("uri", .string(uri)), ("text", .string(text))]))
            ]))]))
        }
        func wait(for n: Int, _ seconds: TimeInterval) -> [[String]] {
            let until = Date().addingTimeInterval(seconds)
            while got.current.count < n && Date() < until { Thread.sleep(forTimeInterval: 0.05) }
            return got.current.map { said($0["params"]?["diagnostics"]?.arrayValue ?? []) }
        }

        open(Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(nosuchvar)"))
        XCTAssertEqual(wait(for: 2, 120), [[], ["5:15-24 swiftc cannot find 'nosuchvar' in scope"]])
        // A clean page: nothing, then or later
        got.current = []
        open(Self.clean)
        XCTAssertEqual(wait(for: 2, 5), [[]])
        // A check of a text that has changed since says nothing
        got.current = []
        open(Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(nosuchvar)"))
        open(Self.clean)
        XCTAssertEqual(wait(for: 3, 5), [[], []])
        // Lyn's own errors: swiftc isn't asked
        got.current = []
        open(Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(\"Index\") +"))
        XCTAssertEqual(wait(for: 2, 5), [["5:24-34 lyn-swift expected expression after operator"]])
    }

    /// A page outside the workspace's project is read with its own project, not alone.
    func testAPageIsCheckedWithItsOwnProject() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "func bump() {}\n".write(toFile: dir + "/ui/data.lyns", atomically: true, encoding: .utf8)
        let page = Self.clean.replacingOccurrences(of: "() => count += 1", with: "() => bump()")
        XCTAssertEqual(said(LspServer().diagnostics(uri: uri, text: page)), [])
        XCTAssertEqual(try swiftc(LspServer(), uri, page), [])
    }
}
