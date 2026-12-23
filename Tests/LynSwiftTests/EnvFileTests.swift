import Foundation
import XCTest
@testable import LynSwift

/// `.env` as Windows and older editors save it: when it isn't read, a production app runs as in development.
final class EnvFileTests: XCTestCase {
    private func load(_ bytes: [UInt8]) throws -> [String: String] {
        let path = NSTemporaryDirectory() + "env-\(UUID().uuidString)"
        try Data(bytes).write(to: URL(fileURLWithPath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }
        Env.reset()
        defer { Env.reset() }
        let read = Env.load(path)
        XCTAssertEqual(Env.get("ENV_TEST_NAME"), read["ENV_TEST_NAME"])
        return read
    }

    func testWindowsLineEndings() throws {
        let text = "# settings\r\n\r\nENV_TEST_NAME=production\r\nQUOTED=\"a b\" # why\r\nSINGLE='c'\r\nPLAIN=d # why\r\nLINES=\"one\r\ntwo\"\r\nLAST=e"
        XCTAssertEqual(try load(Array(text.utf8)), ["ENV_TEST_NAME": "production", "QUOTED": "a b", "SINGLE": "c", "PLAIN": "d", "LINES": "one\ntwo", "LAST": "e"])
        XCTAssertEqual(try load([0xEF, 0xBB, 0xBF] + Array("ENV_TEST_NAME=production\r\n".utf8)), ["ENV_TEST_NAME": "production"])
        XCTAssertEqual(Env.parse("A=1\rB=2\nC=3\r\n"), ["A": "1", "B": "2", "C": "3"])
    }

    func testOneLetterThatIsNotUtf8() throws {
        let read = try load(Array("# caf".utf8) + [0xE9, 10] + Array("ENV_TEST_NAME=production\nNAME=Zo\u{EB}\nOLD=Zo".utf8) + [0xEB, 10])
        XCTAssertEqual(read, ["ENV_TEST_NAME": "production", "NAME": "Zo\u{EB}", "OLD": "Zo\u{EB}"])
    }

    func testAFileThatIsNotThere() {
        XCTAssertEqual(Env.load(NSTemporaryDirectory() + "no-such-env"), [:])
    }

    func testCommentsBehindTheName() {
        for line in ["production", "\"production\" # live", "'production' # live", "production # live", " production "] {
            XCTAssertEqual(Env.parse("ENV_TEST_NAME=\(line)\n")["ENV_TEST_NAME"], "production", line)
        }
    }
}
