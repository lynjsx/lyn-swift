import XCTest
@testable import LynSwift

/// What a form sent, files that an app keeps, and the stores behind them when they fail.
final class InputAndStorageTests: ServerTestCase {
    override func tearDown() { Cache.reset(); Storage.reset(); super.tearDown() }

    // MARK: Validation

    /// The rule's message, or "" when the value is fine.
    private func said(_ rule: String, _ value: LynValue?, _ others: [String: LynValue] = [:]) throws -> String {
        do {
            let data = value.map { others.merging(["f": $0]) { $1 } } ?? others
            let valid = try Validator.validate(data, rules: ["f": rule])
            XCTAssertEqual(valid, value.map { ["f": $0] } ?? [:], "\(rule): what is valid, and nothing else")
            return ""
        } catch let e as ValidationError { return e.message }
    }

    func testEachRule() throws {
        let uuid: LynValue = "123e4567-e89b-42d3-a456-426614174000"
        for (rule, good, bad, message) in [
            ("required", ["a", 0, false, ["a": 1]], ["", "  ", .null, [], nil], "The f field is required."),
            ("string", ["a", "", .null, nil], [1, true, ["a"]], "The f must be a string."),
            ("integer", [1, "-12", 0], [1.5, "1.5", "1e3", "x", "1\n", "١٢", true], "The f must be an integer."),
            ("numeric", [1.5, "2.5", -3], ["x", "nan", "inf", true, ["1"]], "The f must be a number."),
            ("boolean", [true, 0, "1", "FALSE"], [2, "yes", 0.5], "The f must be true or false."),
            ("array", [["a"], ["a": 1]], ["a", 1], "The f must be an array."),
            ("email", ["ann@example.com", "a.b+c@x.example"], ["ann", "ann@example", "a b@x.example", "ann@example.com\n", "ann@x.example\r\nBcc: b@x.example", "<a@x.example>", 1], "The f must be a valid email address."),
            ("url", ["https://x.example/a?b=c", "http://localhost:80"], ["javascript:alert(1)", "//x.example", "https://", "ftp://x.example", 1], "The f must be a valid http(s) URL."),
            ("uuid", [uuid], ["123e4567", .string(uuid.stringValue! + "\n"), 1], "The f must be a valid UUID."),
            ("alpha", ["abc"], ["ab1", "ab ", "ab\n", "é", 1], "The f may only contain letters."),
            ("alpha_num", ["ab1", ], ["ab-", "ab\n", 1], "The f may only contain letters and numbers."),
            ("slug", ["a-b-1"], ["a--b", "-a", "A", "a\n", 1], "The f must be a valid slug."),
            ("date", ["2026-12-23", "2026-12-23 10:00:00", "2026-12-23T10:00:00Z"], ["2026-13-01", "2026-02-30", "soon", 1], "The f is not a valid date."),
            ("in:a,b", ["a", "b"], ["c", "a,b", "A"], "The selected f is invalid."),
            ("not_in:a,b", ["c"], ["a"], "The selected f is not allowed."),
            ("regex:/^(a|b)$/", ["a", "b"], ["c", 1], "The f format is invalid."),
            ("min:3", [3, "abc"], [2, "ab"], "The f must be at least 3."),
            ("max:3", [3, "🍵🍵🍵"], [4, "abcd"], "The f must not exceed 3."),
            ("numeric|min:10", ["10"], ["9"], "The f must be at least 10."),
            ("array|max:1", [["a"]], [["a", "b"]], "The f must not exceed 1."),
            ("min:1", [1], [["a"]], "The f has an invalid type for min:1."),
            ("max:1", [1], [["a"]], "The f has an invalid type for max:1."),
            ("between:1,3", [1, "abc"], [4, "abcd"], "The f must be between 1.0 and 3.0."),
            ("between:1,3", [1], [["a"]], "The f has an invalid type for between.")
        ] as [(String, [LynValue?], [LynValue?], String)] {
            for v in good { XCTAssertEqual(try said(rule, v), "", "\(rule) \(v?.toJSONString() ?? "-")") }
            for v in bad { XCTAssertEqual(try said(rule, v), message, "\(rule) \(v?.toJSONString() ?? "-")") }
        }
    }

    func testRulesThatLookAtOtherFields() throws {
        XCTAssertEqual(try said("confirmed", "a", ["f_confirmation": "a"]), ""); XCTAssertEqual(try said("confirmed", "a", ["f_confirmation": "b"]), "The f confirmation does not match."); XCTAssertEqual(try said("confirmed", "a"), "The f confirmation does not match.")
        XCTAssertEqual(try said("same:g", "a", ["g": "a"]), ""); XCTAssertEqual(try said("same:g", "a"), "The f and g must match.")
        XCTAssertEqual(try said("different:g", "a", ["g": "b"]), ""); XCTAssertEqual(try said("different:g", "a", ["g": "a"]), "The f and g must be different.")
        XCTAssertEqual(try Validator.validate(["f": .null], rules: ["f": "nullable|email"]), ["f": .null]); XCTAssertEqual(try Validator.validate([:], rules: ["f": "sometimes|required"]), [:])
        // Lists: each entry by its place
        let rules = ["items.*.qty": "required|integer|min:1"]
        XCTAssertThrowsError(try Validator.validate(["items": [["qty": 1], ["qty": 0], ["name": "x"]]], rules: rules)) {
            XCTAssertEqual(($0 as? ValidationError)?.errors, ["items.1.qty": ["The items.1.qty must be at least 1."], "items.2.qty": ["The items.2.qty field is required."]])
            XCTAssertEqual($0.localizedDescription, "The items.1.qty must be at least 1. (and 1 more error)")
        }
        XCTAssertThrowsError(try Validator.validate([:], rules: rules)); XCTAssertEqual(try Validator.validate([:], rules: ["items.*.qty": "integer"]), [:])
        // The app's own
        XCTAssertThrowsError(try Validator.validate(["f": "a", "g": 1], rules: ["f": [.string("required"), .closure { field, value, fail, all in if value == "a", all["g"] == 1 { fail("\(field) no") } }]])) { XCTAssertEqual($0.localizedDescription, "f no") }
        // A rule that is written wrongly is the app's mistake, and never lets a value pass
        for rule in ["min", "max:x", "between:1", "regex:", "same", "different", "unique", "exists", "emial"] { XCTAssertThrowsError(try Validator.validate(["f": "a"], rules: ["f": rule]), rule) { XCTAssertFalse($0 is ValidationError, rule) } }
    }

    func testRulesThatAskTheDatabase() throws {
        let f = try FullApp(self)
        try Migrator.migrate(directory: f.dir + "/database/migrations")
        try FullApp.fill()
        XCTAssertEqual(try said("unique:users,email", "new@example.com"), ""); XCTAssertEqual(try said("unique:users,email", "ada@example.com"), "The f has already been taken.")
        XCTAssertEqual(try said("unique:users,email,1", "ada@example.com"), "", "an account keeps its own"); XCTAssertEqual(try said("unique:users,email,2,id", "ada@example.com"), "The f has already been taken.")
        XCTAssertEqual(try said("exists:users,id", 1), ""); XCTAssertEqual(try said("exists:users,id", 99), "The selected f does not exist.")
        // What can't be known isn't "free"
        for rule in ["unique:gone,email", "exists:gone,id"] { XCTAssertThrowsError(try Validator.validate(["f": "a"], rules: ["f": rule]), rule) { XCTAssertFalse($0 is ValidationError, rule) } }
    }

    // MARK: Files

    func testFilesStayInTheirFolder() throws {
        let dir = try folder(["other/secret.txt": "secret"]), disk = try LocalDisk(root: dir + "/store", baseUrl: "/files/", signingKey: "a key of its own, long enough for it")
        try disk.put("a/b ü.txt", data: Data("tea".utf8))
        XCTAssertEqual(try disk.get("a/b ü.txt"), Data("tea".utf8)); XCTAssertEqual(disk.size("a//b ü.txt"), 3); XCTAssertTrue(disk.exists("a/b ü.txt"))
        XCTAssertEqual(disk.url("a/b ü.txt"), "/files/a/b%20%C3%BC.txt"); XCTAssertNil(try disk.get("none")); XCTAssertNil(disk.size("none"))
        try FileManager.default.createSymbolicLink(atPath: disk.root + "/out", withDestinationPath: dir + "/other")
        for path in ["", "/", "../other/secret.txt", "a/../../other/secret.txt", "a\\b", "a\0b", "./a", "out/secret.txt", "out/new.txt"] {
            XCTAssertThrowsError(try disk.get(path), path); XCTAssertThrowsError(try disk.put(path, data: Data()), path); XCTAssertThrowsError(try disk.delete(path), path); XCTAssertThrowsError(try disk.temporaryUrl(path), path)
            XCTAssertFalse(disk.exists(path), path); XCTAssertNil(disk.size(path), path); XCTAssertEqual(disk.url(path), "", path)
        }
        XCTAssertEqual(try disk.list().map { $0.precomposedStringWithCanonicalMapping }, ["a/b ü.txt"], "nothing that a link leads to"); XCTAssertEqual(try disk.list("a").count, 1); XCTAssertEqual(try disk.list("none"), [])
        try disk.delete("a/b ü.txt"); try disk.delete("a/b ü.txt")
        XCTAssertFalse(disk.exists("a/b ü.txt")); XCTAssertEqual(try String(contentsOfFile: dir + "/other/secret.txt", encoding: .utf8), "secret")
    }

    func testAnAddressForSomeTime() throws {
        let disk = try LocalDisk(root: try folder(), signingKey: "a key of its own, long enough for it"), url = try disk.temporaryUrl("a b.txt", ttlSeconds: 60, method: "put")
        let q = Dictionary(uniqueKeysWithValues: try XCTUnwrap(URLComponents(string: url)?.queryItems).map { ($0.name, $0.value ?? "") })
        let until = try XCTUnwrap(Int64(q["expires"] ?? "")), sign = try XCTUnwrap(q["signature"])
        XCTAssertTrue(url.hasPrefix("/storage/a%20b.txt?")); XCTAssertEqual(q["method"], "PUT")
        XCTAssertTrue(disk.verifyTemporaryUrl(path: "a b.txt", expires: until, signature: sign, method: "PUT"))
        XCTAssertFalse(disk.verifyTemporaryUrl(path: "a b.txt", expires: until, signature: sign)); XCTAssertFalse(disk.verifyTemporaryUrl(path: "a c.txt", expires: until, signature: sign, method: "PUT"))
        XCTAssertFalse(disk.verifyTemporaryUrl(path: "a b.txt", expires: until + 1, signature: sign, method: "PUT")); XCTAssertFalse(disk.verifyTemporaryUrl(path: "../x", expires: until, signature: sign))
        let old = Int64(Date().timeIntervalSince1970) - 1
        XCTAssertFalse(disk.verifyTemporaryUrl(path: "a b.txt", expires: old, signature: LynCrypto.hmacSHA256Hex("PUT:a b.txt:\(old)", key: "a key of its own, long enough for it"), method: "PUT"))
        XCTAssertThrowsError(try Storage.disk("backup")) { XCTAssertEqual($0.localizedDescription, "Storage disk 'backup' is not registered") }
        Storage.register("backup", disk: disk); XCTAssertEqual(try Storage.disk("backup").url("x"), "/storage/x")
    }

    /// The examples of Amazon's own guide to Signature Version 4.
    func testAnS3RequestIsSigned() throws {
        let s3 = S3Disk(bucket: "examplebucket", accessKey: "AKIAIOSFODNN7EXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", endpoint: "https://s3.amazonaws.com", pathStyle: false)
        let day = Date(timeIntervalSince1970: 1_369_353_600)
        for (query, sign) in [("lifecycle=", "fea454ca298b7da1c68078a5d1bdbfbbe0d65c699e0f91ac7a200a0136783543"), ("max-keys=2&prefix=J", "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7")] {
            let h = s3.signHeaders(method: "get", canonicalUri: "/", query: query, host: "examplebucket.s3.amazonaws.com", payload: Data(), date: day)
            XCTAssertEqual(h["Authorization"], "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=\(sign)"); XCTAssertEqual(h["x-amz-date"], "20130524T000000Z")
        }
        XCTAssertEqual(s3.url("a b/ü.txt"), "https://examplebucket.s3.amazonaws.com/a%20b/%C3%BC.txt")
    }

    func testFilesInS3() throws {
        let asked = Locked<[String]>([]), files = Locked<[String: Data]>([:]), broken = Locked(false)
        Outbound.mock { method, url, headers, body in
            asked.withLock { $0.append("\(method) \(url)") }
            if broken.current { return .init(status: 503) }
            XCTAssertTrue(headers["Authorization"]?.hasPrefix("AWS4-HMAC-SHA256 Credential=k/") ?? false)
            if url.contains("list-type=2") {
                return url.contains("continuation-token=n%2F1") ? .init(body: Data("<R><Key>b</Key></R>".utf8)) : .init(body: Data("<R><Key>a</Key><NextContinuationToken>n/1</NextContinuationToken></R>".utf8))
            }
            if method == "PUT" { files.withLock { $0[url] = body } } else if method == "DELETE" { return .init(status: files.withLock { $0.removeValue(forKey: url) } == nil ? 404 : 204) }
            guard let data = files.current[url] else { return .init(status: 404) }
            return .init(status: 200, headers: ["content-length": "\(data.count)"], body: data)
        }
        let s3 = S3Disk(bucket: "shop", region: "eu-west-1", accessKey: "k", secretKey: "s", endpoint: "http://127.0.0.1:9000/")
        try s3.put("/a b.txt", data: Data("tea".utf8))
        XCTAssertEqual(asked.current, ["PUT http://127.0.0.1:9000/shop/a%20b.txt"]); XCTAssertEqual(try s3.get("a b.txt"), Data("tea".utf8)); XCTAssertEqual(s3.size("a b.txt"), 3); XCTAssertTrue(s3.exists("a b.txt"))
        XCTAssertEqual(try s3.list("p/"), ["a", "b"], "all pages"); XCTAssertTrue(asked.current.contains("GET http://127.0.0.1:9000/shop?continuation-token=n%2F1&list-type=2&prefix=p%2F"))
        try s3.delete("a b.txt"); try s3.delete("a b.txt"); XCTAssertNil(try s3.get("a b.txt")); XCTAssertNil(s3.size("a b.txt")); XCTAssertFalse(s3.exists("a b.txt"))
        for path in ["", "../a", "a/./b", "a\\b", "a\0b"] { XCTAssertThrowsError(try s3.get(path), path); XCTAssertThrowsError(try s3.put(path, data: Data()), path); XCTAssertThrowsError(try s3.delete(path), path); XCTAssertThrowsError(try s3.temporaryUrl(path), path); XCTAssertFalse(s3.exists(path)); XCTAssertNil(s3.size(path)); XCTAssertEqual(s3.url(path), "") }
        let url = try s3.temporaryUrl("a b.txt", ttlSeconds: 9_999_999)
        XCTAssertTrue(url.hasPrefix("http://127.0.0.1:9000/shop/a%20b.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=k%2F") && url.contains("&X-Amz-Expires=604800&"), url)
        // Down is an error, not "there is none"
        broken.current = true
        XCTAssertThrowsError(try s3.get("a")); XCTAssertThrowsError(try s3.put("a", data: Data())); XCTAssertThrowsError(try s3.delete("a")); XCTAssertThrowsError(try s3.list())
    }

    // MARK: The cache in files, and events that can't be sent

    func testStudioForgetsWhatIsInTheCachesFiles() throws {
        let f = try FullApp(self), dir = try folder(["cache/note.txt": "not of the cache"]) + "/cache", store = FileCache(directory: dir)
        Cache.use(store)
        for key in ["a", "b", "c"] { store.put(key, 1, ttlSeconds: nil) }
        try f.studio("cache/forget", ["key": "a"]); try f.studio("cache/forget", ["key": "never there"])
        XCTAssertNil(store.get("a")); XCTAssertEqual(store.get("b"), 1)
        store.forget("b"); XCTAssertNil(store.get("b"))
        // One that can't be deleted: Studio says so, and the others go
        let stuck = dir + "/cache_stuck.json"
        try FileManager.default.createDirectory(atPath: stuck + "/x", withIntermediateDirectories: true)
        XCTAssertTrue(try f.refused("cache/flush", "{}").hasPrefix("500 The cache's file wasn't deleted"))
        XCTAssertNil(store.get("c"))
        try FileManager.default.removeItem(atPath: stuck)
        try f.studio("cache/flush", [:])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), ["note.txt"])
    }

    /// The app goes on; the log says why.
    func testAnEventThatCantBeSentStopsNothing() throws {
        try Live.useRedis(url: "redis://127.0.0.1:1")
        XCTAssertEqual(Live.publish(channel: "a", payload: 1).payload, 1)
        Outbound.mock { _, _, _, _ in .init(status: 401) }
        Live.useMercure(hubUrl: "https://hub.example/.well-known/mercure", publisherKey: "a key of its own, long enough for it")
        XCTAssertEqual(Live.publish(channel: "a", payload: 2).payload, 2)
        Outbound.mock { _, _, _, _ in throw LynFrameworkError("no way there") }
        XCTAssertEqual(Live.publish(channel: "a", payload: 3).payload, 3)
    }

    // MARK: Times, and text areas

    func testTheTimesOfTasks() throws {
        func task(_ set: (ScheduledTask) -> ScheduledTask) -> String { let t = set(Schedule.call("t") {}); return "\(t.expression)\(t.problem.map { ": " + $0 } ?? "")" }
        XCTAssertEqual([
            task { $0.everyMinute() }, task { $0.everyFiveMinutes() }, task { $0.hourly() }, task { $0.daily() }, task { $0.dailyAt(3, 30) }, task { $0.dailyAt(99, -1) }, task { $0.weeklyOn(1, hour: 8) }, task { $0.weekdays() }, task { $0.cron("5 4 * * 7") }
        ], ["* * * * *", "*/5 * * * *", "0 * * * *", "0 0 * * *", "30 3 * * *", "0 23 * * *", "0 8 * * 1", "0 9 * * 1-5", "5 4 * * 7"])
        XCTAssertTrue(task { $0.weeklyOn(9) }.contains("0 0 * * 9: "), "a day that there isn't is a problem, not another day")
        XCTAssertTrue(task { $0.cron("a b c d e") }.hasPrefix("a b c d e: Invalid cron"))
        let sunday = Date(timeIntervalSince1970: 1_798_344_240) // (Sunday, 27 December 2026, 4:04)
        XCTAssertTrue(try CronExpression("4 4 * * 7").isDue(at: sunday, timeZone: .gmt)); XCTAssertTrue(try CronExpression("4 4 * * 0").isDue(at: sunday, timeZone: .gmt)); XCTAssertFalse(try CronExpression("4 4 * * 1-6").isDue(at: sunday, timeZone: .gmt))
    }

    /// When the database took everything back itself, there is no savepoint and no transaction to roll back: that isn't the error.
    func testTheErrorOfATransactionIsTheOneThatEndedIt() throws {
        try Db.connect("sqlite::memory:")
        try Db.execute("CREATE TABLE items (name TEXT)")
        try Db.execute("CREATE TRIGGER no BEFORE INSERT ON items WHEN NEW.name = 'bad' BEGIN SELECT RAISE(ROLLBACK, 'all of it is taken back'); END")
        func names() throws -> [String] { try Db.query("SELECT name FROM items ORDER BY rowid").compactMap { $0["name"]?.stringValue } }
        for isNested in [false, true] {
            XCTAssertThrowsError(try Db.transaction {
                try Db.execute("INSERT INTO items VALUES ('first')")
                if isNested { _ = try Db.transaction { try Db.execute("INSERT INTO items VALUES ('bad')") } } else { try Db.execute("INSERT INTO items VALUES ('bad')") }
            }) { XCTAssertTrue($0.localizedDescription.contains("all of it is taken back"), "\($0)") }
            XCTAssertEqual(try names(), []); XCTAssertFalse(try Db.connection().inTransaction(), "a transaction can begin again")
        }
        // Another program has the file: the whole transaction is tried again, not only the inner one
        var tries = 0
        XCTAssertEqual(try Db.transaction { () -> String in
            tries += 1
            try Db.execute("INSERT INTO items VALUES (?)", [.string("try \(tries)")])
            return try Db.transaction { () -> String in
                if tries == 1 { try Db.execute("ROLLBACK"); throw LynFrameworkError("database is locked", sqlite: 5) }
                return "second"
            }
        }, "second")
        XCTAssertEqual(try names(), ["try 2"])
    }

    /// What a visitor sends as JSON: half of a character isn't text.
    func testHalfASurrogatePairIsRefused() throws {
        XCTAssertEqual(try LynValue.parseJSON(#"["\ud83d\ude00", "\u00e9", "\uFFFD"]"#), ["\u{1F600}", "é", "\u{FFFD}"])
        for text in [#""\ud83d""#, #""\ud83dx""#, #""\ud83d\u0041""#, #""\ud83d\ud83d""#, #""\ude00""#, #""\ud83d\ude0""#, #""\ud8""#, #"{"\ud83d": 1}"#] {
            XCTAssertThrowsError(try LynValue.parseJSON(text), text) { XCTAssertEqual(($0 as? RpcError)?.status, 400, "\(text): \($0)") }
        }
    }

    func testATextAreasFirstLineBreak() {
        let values: [(LynAttrValue, String)] = [
            (.string("a\n"), "a\n"), (.string("\na"), "\n\na"), (.string("\r\n<"), "\n\r\n&lt;"), (.string("\ra"), "\n\ra"), (.string(""), ""), (.value(.string("\nb")), "\n\nb"),
            (.value(.null), ""), (.bool(false), ""), (.value(false), ""), (.bool(true), "1"), (.value(true), "1"), (.value(0), "0"), (.value(1.5), "1.5")
        ]
        for (value, text) in values {
            XCTAssertEqual(LynNode.element(tag: "textarea", attrs: [("value", value)], children: [.text("child")]).renderHtml(), "<textarea>\(text)</textarea>")
        }
    }
}
