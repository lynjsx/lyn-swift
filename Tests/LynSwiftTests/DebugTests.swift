import XCTest
import Foundation
@testable import LynSwift

/// Debugging: the source maps of `lyns serve`, its port, and the files for VS Code that `lyns new` writes.
final class DebugTests: XCTestCase {
    private static let page = """
    import LynSwift

    func save(name: String) -> String {
        let hidden = "S3CRET"
        return "Saved \\(name) \\(hidden.count)"
    }

    func Badge(n: Int) -> LynNode {
        return (<i onClick={() => print("é", n)}>{n}</i>)
    }

    @Route("/")
    func Index() -> LynNode {
        var count = state(0)
        var note = state("é")
        if count > 2 {
            note = "high"
        }
        func reset() {
            count = 0
        }
        return (<main>
            <button id="add" onClick={() => {
                count += 1
                if count > 9 { count = 1 }
            }}>{count} {note}</button>
            <button onClick={reset}>0</button>
            {count > 1 ? <b onClick={() => save("x")}>save</b> : <s/>}
            {count > 0 ? <Badge n={count} /> : nil}
        </main>)
    }
    """

    /// What a source map says: for each line of the code, the line and column it comes from (from 0).
    private func decode(_ mappings: String) -> [(line: Int, column: Int)?] {
        let digits = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        var at = [0, 0, 0, 0]
        return mappings.components(separatedBy: ";").map { line in
            var (nums, v, shift): ([Int], Int, Int) = ([], 0, 0)
            for c in line {
                let d = digits.firstIndex(of: c)!
                v |= (d & 31) << shift
                shift += 5
                if d & 32 == 0 { nums.append(v & 1 == 1 ? -(v >> 1) : v >> 1); (v, shift) = (0, 0) }
            }
            if nums.isEmpty { return nil }
            XCTAssertEqual(nums.count, 4, "one segment, for the start of a line")
            XCTAssertEqual(nums[0], 0)
            for i in 0..<4 { at[i] += nums[i] }
            return (at[2], at[3])
        }
    }

    func testHandlersHaveLinesOfTheirOwnInTheSourceMap() throws {
        let dir = try CompiledAppTests.write(["lyn.json": "{}", "ui/pages/index.lyns": Self.page])
        defer { try? FileManager.default.removeItem(atPath: dir) }
        func get(_ args: [String], _ env: [String: String] = [:]) throws -> String {
            let app = try RunningApp(dir, args, env)
            defer { app.stop() }
            return app.visitor().get("/").body
        }
        let html = try get([])
        // Each component is a script with a name and a map
        let scripts = html.components(separatedBy: "<script data-lyn-components").dropFirst().map { $0.components(separatedBy: "</script>")[0] }
        let script = try XCTUnwrap(scripts.first { $0.contains("register(\"Index\"") })
        XCTAssertTrue(script.contains("\n//# sourceURL=lyn:///ui/pages/index.lyns.Index.js\n"), script)
        let data = try XCTUnwrap(Data(base64Encoded: script.components(separatedBy: "base64,")[1]))
        let map = try LynValue.parseJSON(String(decoding: data, as: UTF8.self))
        XCTAssertEqual(map["sources"]?.arrayValue?.map(\.stringValue), ["file:///ui/pages/index.lyns"])
        let lines = decode(try XCTUnwrap(map["mappings"]?.stringValue))
        let source = Self.page.components(separatedBy: "\n")
        let code = script[script.index(after: script.firstIndex(of: ">")!)...].components(separatedBy: "\n")
        func of(_ text: String) -> [String] {
            let n = source.firstIndex { $0.contains(text) }!
            return zip(lines, code).filter { $0.0?.line == n }.map(\.1)
        }
        XCTAssertEqual(of("count += 1"), ["s.count=__pe.swift.swInt(s.count+1);"])
        XCTAssertEqual(of("if count > 9"), ["if((s.count>9)){", "s.count=1;"])
        XCTAssertEqual(of("count = 0"), ["s.count=0;"])
        XCTAssertEqual(of("save(\"x\")"), ["(await window.__lyn.callServer(\"save\",[\"x\"]));"])
        XCTAssertEqual(of("print("), ["console.log(\"é\",p.n);"])
        XCTAssertEqual(of("note = \"high\""), ["\"high\""])
        // (where the handlers are written, nothing that runs as the page loads stops a breakpoint)
        for text in ["func reset", "return (<main>", "onClick={reset}", "id=\"add\""] { XCTAssertEqual(of(text), [], text) }
        XCTAssertFalse(zip(lines, code).contains { $0.0 != nil && $0.1.contains("register(") })
        XCTAssertEqual(lines.compactMap { $0 }.first { source[$0.line].contains("count += 1") }?.column, 12)

        // The text of the file that goes with it is that of the handlers, at their places
        let text = try XCTUnwrap(map["sourcesContent"]?.arrayValue?.first?.stringValue)
        XCTAssertFalse(text.contains("S3CRET") || text.contains("Saved") || html.contains("S3CRET"), text)
        let shown = text.components(separatedBy: "\n")
        XCTAssertEqual(shown.count, source.count)
        XCTAssertEqual(shown[23], source[23])

        // Without reloading, and in production, there is none of it
        for page in [try get(["--no-hot"]), try get([], ["LYN_ENV": "production", "APP_KEY": "a key of its own, long enough"])] {
            XCTAssertTrue(page.contains("register(\"Index\""))
            for x in ["sourceMappingURL", "sourceURL", "\u{2}"] { XCTAssertFalse(page.contains(x), x) }
        }
    }

    func testTheCodeOfAReleaseHasNoMap() throws {
        let f = try FileCompiler.compile(source: Self.page, filePath: "a.lyns")
        XCTAssertFalse(f.jsCode.contains("\u{2}") || f.jsCode.contains("\n\n") || f.swiftCode.contains("debugJs") || f.swiftCode.contains("sourceMappingURL"))
        XCTAssertTrue(f.jsCode.contains("fn:(s,p,e)=>{s.count=__pe.swift.swInt(s.count+1);if((s.count>9)){s.count=1;}}"), f.jsCode)
    }

    // MARK: The command

    private func lyns(_ args: [String]) throws -> (process: Process, said: () -> String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: RunningApp.repo + "/.build/debug/lyns")
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        for k in ["LYN_ENV", "APP_ENV"] { env[k] = nil }
        p.environment = env
        let log = NSTemporaryDirectory() + "lyn-log-\(UUID().uuidString)"
        FileManager.default.createFile(atPath: log, contents: nil)
        let out = FileHandle(forWritingAtPath: log)
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        return (p, { (try? String(contentsOfFile: log, encoding: .utf8)) ?? "" })
    }
    private func run(_ args: [String]) throws -> (status: Int32, said: String) {
        let (p, said) = try lyns(args)
        p.waitUntilExit()
        return (p.terminationStatus, said())
    }
    private func matches(_ pattern: String?, _ text: String) throws -> Bool {
        let r = try NSRegularExpression(pattern: XCTUnwrap(pattern))
        return text.components(separatedBy: "\n").contains { r.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
    }
    private func file(_ dir: String, _ name: String) throws -> LynValue {
        try LynValue.parseJSON(String(contentsOfFile: "\(dir)/.vscode/\(name)", encoding: .utf8))
    }

    func testServeTakesAPortOnce() throws {
        let dir = NSTemporaryDirectory() + "lyn-debug-\(UUID().uuidString)", other = dir + "-other"
        defer { for d in [dir, other] { try? FileManager.default.removeItem(atPath: d) } }
        for d in [dir, other] { try CliApplication.scaffoldProject(at: d, preset: "minimal") }
        let port = "\(try AppBuilder.freePorts(1)[0])"
        // (nobody is there: it starts as without --reuse)
        let (first, said) = try lyns(["serve", dir, "--reuse", "--port", port])
        defer { first.terminate(); first.waitUntilExit() }
        for _ in 0..<3000 where first.isRunning && !said().contains(" at http") { Thread.sleep(forTimeInterval: 0.1) }
        let t = AppTester(origin: "http://127.0.0.1:\(port)")
        XCTAssertEqual(t.get("/").status, 200, "it runs when it says so")

        // VS Code waits for this text
        let matcher = try XCTUnwrap(try file(dir, "tasks.json")["tasks"]?.arrayValue?.first { $0["label"] == "lyns serve" }?["problemMatcher"])
        let again = try run(["serve", dir, "--reuse", "--port", port])
        XCTAssertEqual(again.status, 0, again.said)
        XCTAssertEqual(again.said, "Lyn-Swift already running at http://127.0.0.1:\(port)\n")
        for text in [said(), again.said] { XCTAssertTrue(try matches(matcher["background"]?["endsPattern"]?.stringValue, text), text) }
        XCTAssertTrue(try matches(matcher["background"]?["beginsPattern"]?.stringValue, said()), said())
        let full = try XCTUnwrap(try file(dir, "launch.json")["configurations"]?.arrayValue?.first)
        XCTAssertTrue(try matches(full["serverReadyAction"]?["pattern"]?.stringValue, said()), said())

        // Any other server is in the way
        let stranger = HttpServer(port: 0) { _ in Response.text("hi") }
        try stranger.start(blocking: false)
        defer { stranger.stop() }
        for args in [["serve", dir, "--port", port], ["serve", other, "--port", port, "--reuse"], ["serve", dir, "--port", "\(stranger.boundPort)", "--reuse"]] {
            let r = try run(args)
            XCTAssertEqual(r.status, 1, r.said)
            XCTAssertTrue(r.said.contains("is already in use by another server: stop it, or choose another port with --port"), r.said)
        }
        // (which project it is, but not where)
        let id = try XCTUnwrap(t.get("/_lyn/hmr").header("X-Lyn-Project"))
        XCTAssertTrue(id.count == 16 && id.allSatisfy(\.isHexDigit), id)

        // What VS Code shows as problems
        try "func Index() -> LynNode {\n    return (<main><p></main>)\n}\n".write(toFile: other + "/ui/pages/index.lyns", atomically: true, encoding: .utf8)
        let broken = try run(["build", other, "--debug"])
        XCTAssertEqual(broken.status, 1)
        for t in try XCTUnwrap(try file(dir, "tasks.json")["tasks"]?.arrayValue) where t["label"] == "lyns build --debug" {
            XCTAssertTrue(try matches(t["problemMatcher"]?["pattern"]?["regexp"]?.stringValue, broken.said), broken.said)
        }
    }

    func testNewAppsHaveWhatVSCodeNeeds() throws {
        let dir = NSTemporaryDirectory() + "lyn-debug-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        // A project's own files stay
        try FileManager.default.createDirectory(atPath: dir + "/.vscode", withIntermediateDirectories: true)
        try "{}".write(toFile: dir + "/.vscode/settings.json", atomically: true, encoding: .utf8)
        try CliApplication.scaffoldProject(at: dir, preset: "api")
        XCTAssertEqual(try String(contentsOfFile: dir + "/.vscode/settings.json", encoding: .utf8), "{}")
        XCTAssertEqual(try LynValue.parseJSON(VSCodeFiles.settings)["debug.allowBreakpointsEverywhere"], true)

        let list = try XCTUnwrap(try file(dir, "launch.json")["configurations"]?.arrayValue)
        let tasks = try XCTUnwrap(try file(dir, "tasks.json")["tasks"]?.arrayValue)
        func kind(_ name: String?) -> String? { list.first { $0["name"]?.stringValue == name }?["type"]?.stringValue }
        XCTAssertEqual(["Lyn: full stack (server + browser)", "Lyn: server only", "Lyn: browser only", "Lyn: browser for full stack"].map(kind), ["swift", "swift", "chrome", "chrome"])
        for c in list {
            if let t = c["preLaunchTask"]?.stringValue { XCTAssertTrue(tasks.first { $0["label"]?.stringValue == t }?["command"]?.stringValue?.hasPrefix(t) ?? false, t) }
            if let n = c["serverReadyAction"]?["name"]?.stringValue { XCTAssertEqual(kind(n), "chrome") }
        }
    }
}
