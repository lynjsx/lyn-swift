import XCTest
@testable import LynSwift

/// The Swift reader of handlers and markup with what's rarer: comments in comments, hexadecimal numbers, `{ e in }`
/// handlers, types with generics, `!`, Swift it doesn't know, and an operator at the end.
final class SwiftSyntaxEdgeTests: LynTestCase {
    private func src(_ s: String) -> (Src, Range<Int>) {
        let x = Src(s, file: "t.lyns")
        return (x, 0..<x.chars.count)
    }
    private func statements(_ s: String) throws -> [Stmt] {
        let (x, r) = src(s)
        return try SwiftParser.statements(x, r)
    }
    private func expression(_ s: String) throws -> Ex {
        let (x, r) = src(s)
        return try SwiftParser.expression(x, r)
    }
    private func isBad(_ e: Ex) -> [String]? { if case .bad(let names) = e.k { return names } else { return nil } }

    func testCommentsInCommentsAndHexadecimalNumbers() throws {
        let s = try statements("x = 1 /* a /* nested */ still a comment */ + 0x1F\ny = 2")
        XCTAssertEqual(s.count, 2)
        guard case .assign("=", _, let v) = s[0].k, case .binary("+", _, let right) = v.k, case .int(let hex) = right.k else { return XCTFail("\(s[0].k)") }
        XCTAssertEqual(hex, "0x1F")
        // A comment that isn't closed ends with the code
        XCTAssertEqual(try statements("x = 1 /* /* open").count, 1)
    }

    func testHandlersInTheirForms() throws {
        let (a, ra) = src("{ e in count = e.target.value }")
        let h = try SwiftParser.handler(a, ra)
        XCTAssertEqual(h.param, "e")
        XCTAssertEqual(h.body.count, 1)
        let (b, rb) = src("{ count += 1 }")
        let plain = try SwiftParser.handler(b, rb)
        XCTAssertNil(plain.param)
        XCTAssertEqual(plain.body.count, 1)
        // A brace that isn't closed: what follows it is the body
        let (c, rc) = src("{ count += 1")
        XCTAssertNil(try SwiftParser.handler(c, rc).param)
        let (d, rd) = src("a, b => a")
        XCTAssertThrowsError(try SwiftParser.handler(d, rd))
    }

    func testExpressionsItDoesntKnowKeepTheirNames() throws {
        XCTAssertEqual(isBad(try expression("total as Int")), ["total", "as", "Int"])
        XCTAssertEqual(isBad(try expression("#\"a\\b\"#")), [])
        XCTAssertNotNil(isBad(try expression(") x")))
        XCTAssertNotNil(isBad(try expression("a b")))
        // `Name<` that isn't closed is a comparison, not a generic type
        guard case .binary("<", _, _) = try expression("Count<limit").k else { return XCTFail() }
        guard case .force(let inner) = try expression("value!").k, case .id("value") = inner.k else { return XCTFail() }
    }

    func testDeclarationsAndAssignmentsOfSwiftItDoesntKnow() throws {
        let s = try statements("""
        let x: [String: Int] = total as Int
        var y: Array<Int> = []
        w = other as Int
        a as B
        { c }
        d = 1
        """)
        XCTAssertEqual(s.count, 5)
        // (the names of the whole statement: the type's too)
        guard case .local(let names, let type, let value, let isVar) = s[0].k else { return XCTFail("\(s[0].k)") }
        XCTAssertEqual(names, ["x"])
        XCTAssertEqual(type, "[String: Int]")
        XCTAssertEqual(value.flatMap(isBad)?.contains("total"), true)
        XCTAssertFalse(isVar)
        guard case .local(_, let t2, _, true) = s[1].k else { return XCTFail("\(s[1].k)") }
        XCTAssertEqual(t2, "Array<Int>")
        guard case .assign("=", let target, let v) = s[2].k, case .id("w") = target.k else { return XCTFail("\(s[2].k)") }
        XCTAssertEqual(isBad(v)?.contains("other"), true)
        // A `{` on the next line goes on with the statement
        guard case .other(let names3, _, _) = s[3].k else { return XCTFail("\(s[3].k)") }
        XCTAssertEqual(names3, ["a", "as", "B", "c"])
        guard case .assign = s[4].k else { return XCTFail("\(s[4].k)") }
        // A typed declaration whose type ends its line, before any `=`, is left alone
        guard case .other = try statements("let q: Int as\nr")[0].k else { return XCTFail() }
    }

    func testTheMarkupInStatementsIsFoundInConditionsAndBranches() throws {
        let s = try statements("""
        if ready, let item = first, case .some = other {
            shown = <p>{item}</p>
        } else {
            shown = <b>none</b>
        }
        """)
        var tags: [String] = []
        Reads.eachJsx(s) { tags.append($0.tag) }
        XCTAssertEqual(tags, ["p", "b"])
    }

    func testAnOperatorWithNothingAfterIt() throws {
        for text in ["x = a +", "x = (a +)", "x = [a -]", "f(a *, b)", "x = a + ;", "x = a +\nlet y = 1", "x = a +\nreturn"] {
            XCTAssertThrowsError(try statements(text), text) { e in
                XCTAssertEqual((e as? CompileError)?.message, "expected expression after operator", text)
            }
        }
        // `<` and `>` close generic types too; an operator before an expression on the next line goes on there
        XCTAssertNoThrow(try statements("x = a +\n b"))
        XCTAssertNoThrow(try statements("x = a ?? b"))
    }
}
