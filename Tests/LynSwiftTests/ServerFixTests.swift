import XCTest
import Foundation
@testable import LynSwift

/// Mistakes that the guides' examples found in the server's parts, one test each.
class ServerTestCase: XCTestCase {
    override func setUp() {
        super.setUp()
        Env.reset(); Auth.reset(); Session.reset(); ServerRegistry.reset(); ComponentRegistry.reset(); Permissions.reset(); Db.reset()
        RateLimiter.reset(); Admin.reset(); Attributes.resetMiddlewares(); Mailer.reset(); Queue.reset(); Schedule.reset(); Live.reset()
        Mesh.reset(); Context.resetAll(); Request.resetTrustedProxies(); Outbound.mock(nil)
        Env.set("LYN_ENV", "development")
    }
    override func tearDown() { Outbound.mock(nil); Request.resetTrustedProxies(); Env.reset(); super.tearDown() }

    /// A folder that is gone after the test.
    func folder(_ files: [String: String] = [:]) throws -> String {
        let dir = try CompiledAppTests.write(files.merging(["keep": ""]) { $1 })
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }
}

final class ServerFixTests: ServerTestCase {
    func testTheEnvironmentWinsOverTheFile() throws {
        Env.set("LYN_ENV", nil)
        Env.reset()
        let dir = try folder([".env": "APP_ENV=development\nLYN_ENV=development\nLYN_TEST_FILE=file\nLYN_TEST_BOTH=file\n"])
        setenv("APP_ENV", "production", 1); setenv("LYN_TEST_BOTH", "started with", 1)
        defer { unsetenv("APP_ENV"); unsetenv("LYN_TEST_BOTH") }
        Env.load(dir + "/.env")
        XCTAssertTrue(Env.isProduction())
        XCTAssertEqual(Env.get("LYN_TEST_BOTH"), "started with")
        XCTAssertEqual(Env.get("LYN_TEST_FILE"), "file")
        XCTAssertEqual(Env.masked().first { $0.key == "LYN_TEST_BOTH" }?.value, "started with")
    }

    func testNewLeavesAnAppThatIsThereAlone() throws {
        let dir = try folder([".env": "APP_KEY=mine\n", "ui/pages/index.lyns": "mine"])
        XCTAssertThrowsError(try CliApplication.scaffoldProject(at: dir)) { e in
            XCTAssertTrue(e.localizedDescription.contains(".env, ui/pages/index.lyns already"), e.localizedDescription)
        }
        XCTAssertEqual(CliApplication.run(args: ["lyns", "new", dir]), 1)
        XCTAssertEqual(try String(contentsOfFile: dir + "/.env", encoding: .utf8), "APP_KEY=mine\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/lyn.json"))
        // A folder with other things in it is fine
        XCTAssertEqual(CliApplication.run(args: ["lyns", "new", try folder(["README.md": "x"])]), 0)
    }
}
