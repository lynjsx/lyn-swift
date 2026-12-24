import XCTest
@testable import LynSwift

/// Text that comes from visitors, in HTML, CSS and files, and what one part of a page can't do to the rest of it.
final class RuntimeSafetyTests: LynTestCase {
    private func attr(_ name: String, _ value: LynAttrValue) -> String { Html.renderAttr(name: name, value: value) ?? "-" }

    /// A quote, a comma or a `<` with a combining mark behind it is one Character in Swift, and for a browser the same quote,
    /// comma or `<` as ever.
    func testMarksBehindAQuote() throws {
        for mark in ["\u{301}", "\u{200D}", "\u{FE0F}", "\u{20DD}", "\u{338}"] {
            let bad = "\"\(mark) onfocus=alert(1) autofocus x='\(mark)<\(mark)script>&\(mark)"
            let safe = Html.escape(bad)
            XCTAssertEqual(safe, "&quot;\(mark) onfocus=alert(1) autofocus x=&#039;\(mark)&lt;\(mark)script&gt;&amp;\(mark)")
            XCTAssertFalse(safe.utf8.contains { [UInt8(ascii: "\""), UInt8(ascii: "<"), UInt8(ascii: "'"), UInt8(ascii: ">")].contains($0) })
            for name in ["title", "href", "data-x", "class"] {
                let attribute = attr(name, .string(bad))
                XCTAssertEqual(attribute.utf8.filter { $0 == UInt8(ascii: "\"") }.count, 2, attribute)
            }
            let style = attr("style", .value(["color": .string("red;\(mark)}\(mark)")]))
            XCTAssertTrue(style.unicodeScalars.contains("\\") && !style.contains("red;"), style)
            XCTAssertFalse(Html.safeInlineScript("x = '<!--\(mark)</script\(mark)'").utf8.elementsEqual("x = '<!--\(mark)</script\(mark)'".utf8))
            // (and a table that comes back as it was)
            let row = ["a\"\(mark),b", ",\(mark)", "\n\(mark)", "plain", "\"\"\(mark)\""]
            XCTAssertEqual(Csv.records(Csv.line(row) + Csv.line(["next"])), [row, ["next"]])
            XCTAssertEqual(Csv.line([",\(mark)"]), "\",\(mark)\"\n")
        }
        XCTAssertEqual(Html.escape("Zoë & 🧑‍💻 \u{0}"), "Zoë &amp; 🧑‍💻 \u{0}")
        XCTAssertEqual(Csv.records("\u{FEFF}a,b\r\n1,\"2\r\n3\"\r4,5\n\n"), [["a", "b"], ["1", "2\r\n3"], ["4", "5"]])
    }

    func testAddressesOfObjects() {
        XCTAssertEqual(attr("data", .string("javascript:alert(1)")), "data=\"about:blank\""); XCTAssertEqual(attr("data", .string("data:image/svg+xml,x")), "data=\"about:blank\""); XCTAssertEqual(attr("data", .string("/a.pdf")), "data=\"/a.pdf\"")
    }

    /// test/islands.js, in jsdom: names from data, awkward content, code that throws, rows that move.
    func testIslandsLeaveEachOtherAlone() throws {
        guard FileManager.default.fileExists(atPath: RunningApp.repo + "/node_modules/jsdom") else {
            return XCTAssertNil(ProcessInfo.processInfo.environment["CI"], "CI has jsdom (npm ci --ignore-scripts)")
        }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["node", RunningApp.repo + "/test/islands.js"]
        p.standardOutput = out; p.standardError = out
        try p.run()
        let lines = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0); XCTAssertEqual(lines.count, 7); XCTAssertTrue(lines.allSatisfy { $0.hasSuffix(": ok") }, lines.joined(separator: "\n"))
    }
}
