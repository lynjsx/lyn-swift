import XCTest
@testable import LynSwift

final class CliTests: LynTestCase {
    func testAFlagsValueIsNotTheFolder() {
        XCTAssertEqual(CliApplication.positionals(["--port", "8745"]), [])
        XCTAssertEqual(CliApplication.positionals(["--port", "8745", "shop", "--admin"]), ["shop"])
        XCTAssertEqual(CliApplication.positionals(["shop", "--port=8745", "--host", "127.0.0.1"]), ["shop"])
        XCTAssertEqual(CliApplication.targetDir(from: ["--port", "8745"]), FileManager.default.currentDirectoryPath)
        XCTAssertEqual(CliApplication.targetDir(from: ["shop", "--port", "8745"]), "shop")
    }

    /// `lyns serve --help` started a server, `lyns new app --help` made an app.
    func testHelpAboutACommandRunsNothing() throws {
        let dir = (TestFolders.all as NSString).appendingPathComponent("lyn-help-\(UUID().uuidString)")
        for flag in ["--help", "-h"] {
            XCTAssertEqual(CliApplication.run(args: ["lyns", "new", dir, flag]), 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir))
            XCTAssertEqual(CliApplication.run(args: ["lyns", "serve", "/no/such/folder", flag]), 0)
        }
        XCTAssertEqual(CliApplication.run(args: ["lyns", "help", "serve"]), 0)
        XCTAssertEqual(CliApplication.run(args: ["lyns", "no-such-command", "--help"]), 1)
        let serve = try XCTUnwrap(CliApplication.usage(of: "serve"))
        XCTAssertTrue(serve.contains("--port") && serve.contains("--split") && !serve.contains("queue:work"), serve)
        XCTAssertTrue(try XCTUnwrap(CliApplication.usage(of: "queue:work")).contains("until you stop it"))
        for command in ["new", "check", "list", "serve", "build", "compile", "cache", "clear", "make", "make:model", "make:crud", "make:migration", "migrate", "migrate:rollback",
                        "migrate:status", "queue:work", "queue:status", "queue:failed", "queue:retry", "schedule:list", "schedule:run", "schedule:work", "split:plan",
                        "service:keygen", "ui:list", "ui:add", "ui:export", "ui:install", "lsp", "hmr"] {
            XCTAssertNotNil(CliApplication.usage(of: command), command)
        }
    }
}
