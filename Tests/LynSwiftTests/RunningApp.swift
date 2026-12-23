import Foundation
import XCTest
@testable import LynSwift

/// An app as `lyns serve` makes it: compiled, and running on a port of its own until it is let go.
final class RunningApp: @unchecked Sendable {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
    let origin: String
    let process = Process()
    private var copy: String?

    /// Compiles the app in a folder. The framework is compiled once, for all the tests' apps.
    static func build(_ dir: String) throws -> String {
        let built = try AppBuilder(project: LynProject(rootDir: dir), scratch: repo + "/.build/test-apps").build()
        // (the next app is built in the same place)
        let run = dir + "/.lyn-cache/run", made = (built as NSString).deletingLastPathComponent
        try? FileManager.default.removeItem(atPath: run)
        try FileManager.default.createDirectory(atPath: run, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: built, toPath: run + "/App")
        // (older tools on Linux call the folder .resources)
        for files in ["/LynSwift_LynSwift.bundle", "/LynSwift_LynSwift.resources"] where FileManager.default.fileExists(atPath: made + files) {
            try FileManager.default.createSymbolicLink(atPath: run + files, withDestinationPath: made + files)
        }
        return run + "/App"
    }

    /// `log` is a file for what the app prints.
    init(_ dir: String, _ arguments: [String] = [], _ environment: [String: String] = [:], log: String? = nil) throws {
        let exe = try Self.build(dir)
        // A free port: bound once here, then the app's
        let probe = HttpServer(host: "127.0.0.1", port: 0, publicDir: nil) { _ in Response.noContent() }
        try probe.start(blocking: false)
        origin = "http://127.0.0.1:\(probe.boundPort)"
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = ["--dir", dir, "--port", "\(probe.boundPort)"] + arguments
        probe.stop()
        process.standardOutput = FileHandle.nullDevice
        if let log {
            _ = FileManager.default.createFile(atPath: log, contents: nil)
            let file = try FileHandle(forWritingTo: URL(fileURLWithPath: log))
            _ = fcntl(file.fileDescriptor, F_SETFL, O_APPEND)
            process.standardOutput = file; process.standardError = file
        }
        process.environment = ProcessInfo.processInfo.environment.merging(["LYN_ENV": "development"]) { $1 }.merging(environment) { $1 }
        try process.run()
        for _ in 0..<200 {
            if AppTester(origin: origin).get("/favicon.ico").status != 0 { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        process.terminate()
        throw LynFrameworkError("The app didn't start")
    }

    /// One of the apps in examples/, as a new checkout has it, in a folder of its own.
    static func example(_ name: String, _ arguments: [String] = [], _ environment: [String: String] = [:]) throws -> RunningApp {
        let dir = NSTemporaryDirectory() + "lyn-\(name)-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for item in try FileManager.default.contentsOfDirectory(atPath: "\(repo)/examples/\(name)") where !["storage", "dist", "data", ".lyn-cache", ".env"].contains(item) {
            try FileManager.default.copyItem(atPath: "\(repo)/examples/\(name)/\(item)", toPath: "\(dir)/\(item)")
        }
        for file in (try? FileManager.default.contentsOfDirectory(atPath: dir + "/database")) ?? [] where file.contains(".sqlite") {
            try FileManager.default.removeItem(atPath: "\(dir)/database/\(file)")
        }
        let app = try RunningApp(dir, arguments, environment)
        app.copy = dir
        return app
    }

    /// One of the demos in production: nobody is signed in, nobody becomes another, and the password in the source opens nothing.
    static func assertNoDemo(_ name: String, switching: (fn: String, to: LynValue), signIn: (fn: String, email: String), demo: String, see: String, reads: String) throws {
        let app = try example(name, [], ["LYN_ENV": "production", "APP_KEY": "a key of its own, long enough", "FIRST_PASSWORD": "first-of-all", "SESSION_SECURE_COOKIE": "false"])
        defer { app.stop() }
        let t = app.visitor()
        try t.get("/").assertRedirect("/login")
        try t.get("/login").assertOk().assertDontSee(demo).assertDontSee(signIn.email).assertDontSee("emo persona")
        try t.rpc(reads).assertStatus(401)
        try t.rpc(switching.fn, args: [switching.to]).assertStatus(403)
        try t.rpc(signIn.fn, args: [.string(signIn.email), .string(demo)]).assertStatus(401)
        try t.get("/").assertRedirect("/login")
        try t.rpc(signIn.fn, args: [.string(signIn.email), .string("first-of-all")]).assertOk()
        let home = try t.get("/").assertOk().assertSee(see).body.replacingOccurrences(of: "(?s)<script.*?</script>", with: "", options: .regularExpression)
        for switcher in ["Switch Role", "Demo Persona"] { XCTAssertFalse(home.contains(switcher), "\(name) shows \(switcher)") }
        try t.get("/_lyn/admin").assertStatus(404)
        try t.get("/_lyn/studio").assertStatus(404)
        try app.visitor().get("/").assertRedirect("/login")
        try assertPublicDemo(name, signIn: signIn, demo: demo, see: see, reads: reads)
    }

    /// The same with DEMO_LOGIN=on: the demo's accounts open it, and still nobody is signed in at first and no secret is missing unsaid.
    private static func assertPublicDemo(_ name: String, signIn: (fn: String, email: String), demo: String, see: String, reads: String) throws {
        let app = try example(name, [], ["LYN_ENV": "production", "APP_KEY": "a key of its own, long enough", "DEMO_LOGIN": "on", "SESSION_SECURE_COOKIE": "false"])
        defer { app.stop() }
        let t = app.visitor()
        try t.get("/").assertRedirect("/login")
        try t.rpc(reads).assertStatus(401)
        try t.get("/login").assertOk().assertSee(demo)
        try t.rpc(signIn.fn, args: [.string(signIn.email), .string("another")]).assertStatus(401)
        try t.rpc(signIn.fn, args: [.string(signIn.email), .string(demo)]).assertOk()
        try t.get("/").assertOk().assertSee(see)
        try t.get("/_lyn/admin").assertStatus(404)
        try t.get("/_lyn/studio").assertStatus(404)
    }

    /// A visitor with a session of their own.
    func visitor() -> AppTester { AppTester(origin: origin) }

    func stop() {
        if process.isRunning { process.terminate(); process.waitUntilExit() }
        if let copy { try? FileManager.default.removeItem(atPath: copy) }
        copy = nil
    }
    deinit { stop() }
}
