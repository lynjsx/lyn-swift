import XCTest
import Foundation
@testable import LynSwift

final class CompilerAndReactivityTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Env.reset()
        ComponentRegistry.reset()
        ServerRegistry.reset()
        Permissions.reset()
        Context.resetAll()
        ZIndex.reset()
    }

    func testStaticComponentEmitsZeroBytesOfJs() throws {
        let src = """
        import LynSwift

        @Route("/about")
        func About() -> LynNode {
            Page.title("Static About")
            return (
                <article class="card">
                    <h1>Hello Static Swift</h1>
                    <p>Zero JS shipped.</p>
                </article>
            )
        }
        """
        let compiled = try FileCompiler.compile(source: src, filePath: "About.lyns")
        XCTAssertEqual(compiled.components.count, 1)
        XCTAssertFalse(compiled.components[0].isInteractive)
        XCTAssertEqual(compiled.jsCode, "")
        XCTAssertTrue(compiled.swiftCode.contains("ComponentRegistry.register"))
    }

    func testInteractiveComponentCompilesStateEventsDerivedRpcAndSourceMap() throws {
        let src = """
        import LynSwift

        func save_cart(sku: String, qty: Int) -> Int {
            let secretSql = "SELECT * FROM secret_keys"
            return qty
        }

        @Route("/")
        @Permission("shop.view", label: "View Shop", group: "Shop")
        func ProductCard(sku: String = "TEA-1", price: Double = 29.0) -> LynNode {
            var qty = state(1)
            var inCart = state(0)
            let total = Double(qty) * price
            return (
                <article class="card" permission="shop.view">
                    <p>{qty} × ${formatNumber(price, 2)} = <b>${formatNumber(total, 2)}</b></p>
                    <button onClick={() => qty = max(1, qty - 1)}>−</button>
                    <button onClick={() => qty = qty + 1}>+</button>
                    <button onClick={() => inCart = save_cart(sku, qty)}>Add</button>
                    {inCart > 0 ? <p>{inCart} added</p> : nil}
                </article>
            )
        }
        """
        let compiled = try FileCompiler.compile(source: src, filePath: "ProductCard.lyns")
        XCTAssertEqual(compiled.components.count, 1)
        XCTAssertTrue(compiled.components[0].isInteractive)
        XCTAssertTrue(compiled.jsCode.contains("window.__lyn&&window.__lyn.register(\"ProductCard\""))
        XCTAssertTrue(compiled.jsCode.contains("await window.__lyn.callServer(\"save_cart\""))
        XCTAssertTrue(compiled.jsCode.contains("__pe.swift.formatNumber("))
        XCTAssertTrue(compiled.jsCode.contains("__pe.swift.max("))
        XCTAssertEqual(compiled.components[0].calledServerFunctions, ["save_cart"])
        // Source map redacts server function bodies so backend SQL never leaks
        XCTAssertFalse(compiled.sourceMapJson.contains("secret_keys"))
        // Tree-shaking ships ONLY called Swift stdlib helpers (formatNumber, max)
        let prelude = BrowserRuntime.inlinePrelude(for: compiled.jsCode)
        XCTAssertTrue(prelude.contains("formatNumber"))
        XCTAssertTrue(prelude.contains("max"))
        XCTAssertFalse(prelude.contains("nl2br"))
    }

    func testJsxSecurityCompileErrorsH25() {
        // srcdoc={...} forbidden
        let srcdocSource = """
        func BadFrame(x: String) -> LynNode {
            return (<iframe srcdoc={x}></iframe>)
        }
        """
        XCTAssertThrowsError(try FileCompiler.compile(source: srcdocSource, filePath: "Bad.lyns")) { err in
            XCTAssertTrue(err.localizedDescription.lowercased().contains("srcdoc"))
        }

        // lowercase on*={...} forbidden
        let lowercaseEvent = """
        func BadClick(x: String) -> LynNode {
            return (<button onclick={x}>Click</button>)
        }
        """
        XCTAssertThrowsError(try FileCompiler.compile(source: lowercaseEvent, filePath: "Bad.lyns")) { err in
            XCTAssertTrue(err.localizedDescription.contains("onClick"))
        }

        // async forbidden in components
        let asyncComp = """
        func BadAsync() -> LynNode {
            var x = state(1)
            return (<button onClick={async () => x = 2}>Go</button>)
        }
        """
        XCTAssertThrowsError(try FileCompiler.compile(source: asyncComp, filePath: "Bad.lyns")) { err in
            XCTAssertTrue(err.localizedDescription.lowercased().contains("async"))
        }

        // html={...} with children forbidden
        let htmlWithKids = """
        func BadHtml(h: String) -> LynNode {
            return (<div html={h}><span>oops</span></div>)
        }
        """
        XCTAssertThrowsError(try FileCompiler.compile(source: htmlWithKids, filePath: "Bad.lyns"))

        // Hook inside conditional block forbidden
        let badHook = """
        func BadHook(flag: Bool) -> LynNode {
            if flag {
                var x = state(1)
            }
            return (<div>hi</div>)
        }
        """
        XCTAssertThrowsError(try FileCompiler.compile(source: badHook, filePath: "Bad.lyns"))
    }

    func testAllFourShowcaseAppsCompileWithZeroErrorsAndRenderPages() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent().path

        for appName in ["site", "kanban", "roster", "coop"] {
            ComponentRegistry.reset()
            ServerRegistry.reset()
            Permissions.reset()
            let appDir = (root as NSString).appendingPathComponent("examples/\(appName)")
            let project = LynProject(rootDir: appDir)
            let errors = project.check()
            XCTAssertTrue(errors.isEmpty, "examples/\(appName) had compile errors: \(errors)")
            _ = try project.refresh(force: true)

            let app = LynApp(project: project)
            let tester = AppTester(app)
            let res = tester.get("/")
            try res.assertOk()
            try res.assertSee("<lyn-slot data-pe-slot=\"\">")
            try res.assertSee("data-pe-id=")
            try res.assertHeader("X-Content-Type-Options", "nosniff")
            try res.assertHeader("Cross-Origin-Opener-Policy", "same-origin")
        }

        // Specifically verify 0-byte component JS on static examples/site/about
        ComponentRegistry.reset()
        let siteProject = LynProject(rootDir: (root as NSString).appendingPathComponent("examples/site"))
        _ = try siteProject.refresh(force: true)
        let siteTester = AppTester(LynApp(project: siteProject))
        let aboutRes = siteTester.get("/about")
        try aboutRes.assertOk()
        try aboutRes.assertSee("ships no JavaScript")
        try aboutRes.assertDontSee("window.__lyn&&window.__lyn.register(\"SiteAbout\"")
    }

    func testPermissionStrippingInSsrAndMetaTag() throws {
        Permissions.define("tasks.create", label: "Create Tasks", category: "Tasks")
        let src = """
        func TaskBar() -> LynNode {
            return (
                <div>
                    <button permission="tasks.create">New Task</button>
                    <span>Always Visible</span>
                </div>
            )
        }
        """
        let compiled = try FileCompiler.compile(source: src, filePath: "TaskBar.lyns")
        let fn = compiled.components[0]
        ComponentRegistry.register(ComponentRegistry.Entry(name: "TaskBar", renderer: { props, ctx in
            try FileCompiler.renderCompiledComponent(fn, props: props, ctx: ctx)
        }))

        // Without permission: stripped completely and no `permission=` attribute leaks
        Permissions.grant([])
        let hiddenHtml = try ComponentRegistry.render("TaskBar")
        XCTAssertFalse(hiddenHtml.contains("New Task"))
        XCTAssertFalse(hiddenHtml.contains("permission="))
        XCTAssertTrue(hiddenHtml.contains("Always Visible"))

        // With wildcard permission: rendered, still no `permission=` attribute leak!
        Permissions.grant(["tasks.*"])
        let visibleHtml = try ComponentRegistry.render("TaskBar")
        XCTAssertTrue(visibleHtml.contains("New Task"))
        XCTAssertFalse(visibleHtml.contains("permission="))
    }

    func testNodeJsBrowserSessionHydratesAndMutatesState() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent().path

        let src = """
        import LynSwift

        func double_count(n: Int) -> Int {
            return n * 2
        }

        @Route("/")
        func Counter() -> LynNode {
            Page.title("Counter E2E")
            var count = state(1)
            var remote = state(0)
            return (
                <main>
                    <h1>Count is {count}</h1>
                    <button id="inc" onClick={() => count = count + 1}>Increment</button>
                    <button id="rpc" onClick={() => remote = double_count(count)}>Double on Server</button>
                    <p>Remote: {remote}</p>
                </main>
            )
        }
        """
        let compiled = try FileCompiler.compile(source: src, filePath: "Counter.lyns")
        let fn = compiled.components[0]
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "Counter",
            renderer: { props, ctx in try FileCompiler.renderCompiledComponent(fn, props: props, ctx: ctx) },
            minifiedJs: fn.minifiedJs,
            isInteractive: true
        ))
        let routes = RouteTable()
        routes.addPage(PageRoute(pattern: "/", componentName: "Counter"))
        let app = LynApp(routes: routes)
        let tester = AppTester(app)

        let result = try tester.browser("/")
            .mockRpc("double_count", result: .int(4))
            .assertSee("Count is 1")
            .click("#inc")
            .assertSee("Count is 2")
            .click("#rpc")
            .wait(30)
            .assertSee("Remote: 4")
            .assertNoErrors()
            .run(repoRoot: root)

        XCTAssertTrue(result.errors.isEmpty, "Unexpected browser errors: \(result.errors)")
        XCTAssertTrue(result.bodyText.contains("Count is 2"))
        XCTAssertTrue(result.bodyText.contains("Remote: 4"))
    }
}
