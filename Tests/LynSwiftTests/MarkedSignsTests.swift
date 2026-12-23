import XCTest
@testable import LynSwift

/// Signs with a combining mark behind them: one Character in Swift, and for browsers and file systems the same sign as ever.
final class MarkedSignsTests: XCTestCase {
    private static let secret = String(repeating: "k", count: 40)
    private func attr(_ name: String, _ value: LynAttrValue) -> String { Html.renderAttr(name: name, value: value) ?? "-" }

    private func folder(_ files: [String: String]) throws -> String {
        let root = NSTemporaryDirectory() + "lyn-marks-" + UUID().uuidString
        for (name, text) in files {
            let path = root + "/" + name
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        return root
    }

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

    /// Browsers and file systems see each code point; Swift's characters are several of them.
    func testMarksBehindASlashOrAColon() throws {
        func href(_ s: String) -> String { Html.safeUrl(s) }
        for bad in ["javascript:\u{FF9E}=1;alert(1)", "javascript:\u{FF9F}:alert(1)", " java\tscript:\u{301}x", "vbscript:\u{FE0F}x", "data:\u{FF9E}text/html,x", "JAVASCRIPT:alert(1)"] { 
            XCTAssertEqual(href(bad), "about:blank", bad)
            if !bad.contains("\t") { XCTAssertEqual(Html.safeUrl("/a.png 1x,\(bad)", attr: "srcset"), "about:blank") } // (a tab ends an address there)
        }
        for good in ["/a:\u{301}", "https://é.example/ü", "mailto:a@b.example", "#x", "?a=b:c", "é:x", ""] { XCTAssertEqual(href(good), good) }

        let root = try folder(["public/a.txt": "a", "disk/keep": ""])
        // (Foundation on Linux doesn't write a file with such a name itself)
        let secret = try XCTUnwrap(fopen(root + "/\u{301}secret.txt", "w")); fputs("secret", secret); fclose(secret)
        for path in ["/..%2F%CC%81secret.txt", "/../\u{301}secret.txt", "/%252e%252e/%CC%81secret.txt"] { XCTAssertNil(HttpServer.serveStaticFile(path: path, publicDir: root + "/public"), path) }
        XCTAssertEqual(HttpServer.serveStaticFile(path: "/a.txt", publicDir: root + "/public")?.bodyString, "a")
        let disk = try LocalDisk(root: root + "/disk", signingKey: Self.secret), cloud = try S3Disk(bucket: "b", region: "eu-west-1", accessKey: "k", secretKey: "s")
        for key in ["../\u{301}new.txt", "a/../\u{301}b", "./\u{301}a", "a\\\u{301}b", "..", ""] {
            XCTAssertThrowsError(try disk.put(key, data: Data("x".utf8)), key); XCTAssertThrowsError(try cloud.normalizeKey(key), key)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root + "/\u{301}new.txt"))
        try disk.put("a/\u{301}b.txt", data: Data("x".utf8)); XCTAssertEqual(try disk.get("a/\u{301}b.txt"), Data("x".utf8), "a name may begin with one")
        try disk.put("\u{301}c.txt", data: Data("y".utf8)); XCTAssertEqual(try disk.get("\u{301}c.txt"), Data("y".utf8))
        // A link in the storage folder that leads out of it isn't followed, whatever the name behind it begins with
        try FileManager.default.createSymbolicLink(atPath: root + "/disk/out", withDestinationPath: root)
        for key in ["out/new.txt", "out/\u{301}new.txt", "out/\u{301}secret.txt", "out/public/a.txt"] {
            XCTAssertThrowsError(try disk.put(key, data: Data("x".utf8)), key); XCTAssertThrowsError(try disk.get(key), key)
        }
    }
}
