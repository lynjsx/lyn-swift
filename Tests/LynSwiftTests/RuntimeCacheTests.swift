import XCTest
import Foundation
@testable import LynSwift

/// How pages link the runtime scripts and how long browsers may keep them: after an upgrade, a page must never run
/// with a script kept from the version before.
final class RuntimeCacheTests: LynTestCase {
    private func makeApp(runtimePath: String? = nil) throws -> LynApp {
        let dir = TestFolders.all + "lyn-cache-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir + "/ui", withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        let project = LynProject(rootDir: dir)
        project.routes.addPage(PageRoute(pattern: "/", componentName: "CachePage"))
        let app = LynApp(project: project)
        if let runtimePath { app.runtimePath = runtimePath }
        return try app.hot() // so the page links hmr.js too
    }

    override func setUp() {
        super.setUp()
        Env.reset()
        ComponentRegistry.reset()
        ComponentRegistry.register(ComponentRegistry.Entry(name: "CachePage", renderer: { _, _ in "<p>hi</p>" }))
    }

    func testPagesLinkTheRuntimeScriptsByTheirHash() throws {
        let v = BrowserRuntime.version
        XCTAssertEqual(v.count, 12)
        let html = try makeApp().handle(Request(method: "GET", uri: "/")).bodyString
        for src in ["/_lyn/lyn.js?v=\(v)", "/_lyn/lyn.js?part=nav&amp;v=\(v)", "/_lyn/lyn.js?part=hmr&amp;v=\(v)"] {
            XCTAssertTrue(html.contains("<script src=\"\(src)\" data-lyn-runtime>"), "no link to \(src)")
        }
        XCTAssertEqual(html.components(separatedBy: "/_lyn/lyn.js").count - 1, 3, "a script is linked without its hash")
    }

    func testOnlyTheCurrentHashMayBeKept() throws {
        let app = try makeApp()
        func cacheControl(_ uri: String) -> String? {
            let res = app.handle(Request(method: "GET", uri: uri))
            XCTAssertEqual(res.status, 200, uri)
            return res.header("Cache-Control")
        }
        for part in ["", "part=nav&", "part=hmr&"] {
            XCTAssertEqual(cacheControl("/_lyn/lyn.js?\(part)v=\(BrowserRuntime.version)"), "public, max-age=31536000, immutable")
            XCTAssertEqual(cacheControl("/_lyn/lyn.js?\(part)v=000000000000"), "no-cache")
            XCTAssertEqual(cacheControl("/_lyn/lyn.js?\(part)v="), "no-cache")
            XCTAssertEqual(cacheControl("/_lyn/lyn.js?\(part)"), "no-cache")
        }
    }

    func testScriptsThatMayBeKeptCarryNoCookie() throws {
        let app = try makeApp()
        // An app that keeps something about every visitor: its page starts a session, a script that caches may keep brings no cookie
        app.use(ClosureMiddleware { request, next in Session.put("seen", 1); return try next(request) })
        XCTAssertFalse(app.handle(Request(method: "GET", uri: "/")).allHeaders("Set-Cookie").isEmpty, "a page should start a session")
        for part in ["", "part=nav&", "part=hmr&"] {
            let kept = app.handle(Request(method: "GET", uri: "/_lyn/lyn.js?\(part)v=\(BrowserRuntime.version)"))
            XCTAssertEqual(kept.header("Cache-Control"), "public, max-age=31536000, immutable")
            XCTAssertEqual(kept.allHeaders("Set-Cookie"), [], "a cookie on a script that caches keep")
        }
    }

    func testPagesLinkTheAppsOwnRuntimePath() throws {
        let app = try makeApp(runtimePath: "/assets/lyn.js")
        let html = app.handle(Request(method: "GET", uri: "/")).bodyString
        XCTAssertTrue(html.contains("<script src=\"/assets/lyn.js?v=\(BrowserRuntime.version)\""))
        XCTAssertFalse(html.contains("/_lyn/lyn.js"))
        XCTAssertEqual(app.handle(Request(method: "GET", uri: "/assets/lyn.js")).status, 200)
    }
}
