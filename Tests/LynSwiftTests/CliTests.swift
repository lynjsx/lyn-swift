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
}
