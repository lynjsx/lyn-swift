import XCTest
import Foundation
import LynSwift // (not @testable: what an app can use)

final class PublicApiTests: LynTestCase {
    func testAnAppCanAnswerItsOwnRequestsInATest() throws {
        Outbound.mock { method, url, _, _ in Outbound.HTTPResult(status: 201, body: Data("\(method) \(url)".utf8)) }
        defer { Outbound.mock(nil) }
        let r = try Outbound.request(method: "GET", url: "https://example.com/x")
        XCTAssertEqual(r.status, 201)
        XCTAssertEqual(r.bodyString, "GET https://example.com/x")
    }
}
