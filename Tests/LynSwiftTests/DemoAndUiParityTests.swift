import XCTest
@testable import LynSwift

final class DemoAndUiParityTests: XCTestCase {
    private var repoRoot: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent().path
    }

    private func makeTempDir(_ prefix: String) throws -> String {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    private func resetFrameworkState() {
        ComponentRegistry.reset()
        ServerRegistry.reset()
        Permissions.reset()
        Admin.reset()
        Auth.reset()
        Live.reset()
        Queue.reset()
        Schedule.reset()
        Mailer.reset()
        Storage.reset()
        Db.reset()
        Session.reset()
    }

    override func tearDown() {
        Env.set("KANBAN_DATA_DIR", nil)
        Env.set("ROSTER_DATA_DIR", nil)
        Env.set("COOP_DATA_DIR", nil)
        resetFrameworkState()
        super.tearDown()
    }

    // MARK: - 1. Site (Tea Shop) Full Parity + Browser Hydration

    func testSiteDemoFullParityAndBrowserHydration() throws {
        resetFrameworkState()
        let project = LynProject(rootDir: (repoRoot as NSString).appendingPathComponent("examples/site"))
        XCTAssertTrue(project.check().isEmpty)
        _ = try project.refresh(force: true)
        let app = LynApp(project: project)
        let tester = AppTester(app)

        // Home page & static stylesheet
        let home = tester.get("/")
        try home.assertOk()
        try home.assertSee("Welcome")
        try home.assertSee("Tea, and things to make it in.")
        try home.assertSee("/site.css")
        try home.assertSee("Cart:")

        let css = tester.get("/site.css")
        try css.assertOk()
        try css.assertSee(".site.dark")

        // Static About page (0-byte component JS)
        let about = tester.get("/about")
        try about.assertOk()
        try about.assertSee("About us")
        try about.assertSee("ships no JavaScript")
        try about.assertDontSee("register(\"SiteAbout\"")

        // Products index, sort, filter, empty state
        let products = tester.get("/products")
        try products.assertOk()
        try products.assertSee("Green tea")
        try products.assertSee("Teapot")

        let sorted = tester.get("/products?sort=price")
        try sorted.assertOk()
        let blackIdx = sorted.body.range(of: "Black tea")!.lowerBound
        let teapotIdx = sorted.body.range(of: "Teapot")!.lowerBound
        XCTAssertLessThan(blackIdx, teapotIdx, "sort=price should order Black tea ($3.90) before Teapot ($34.00)")

        let filtered = tester.get("/products?q=mug")
        try filtered.assertOk()
        try filtered.assertSee("Mug")
        try filtered.assertDontSee("Teapot")

        let empty = tester.get("/products?q=doesnotexist")
        try empty.assertOk()
        try empty.assertSee("No products match")

        // Redirect `/products/tea` -> `/products/green-tea`
        let redir = tester.get("/products/tea")
        try redir.assertRedirect("/products/green-tea")

        // Product detail & 404
        let greenTea = tester.get("/products/green-tea")
        try greenTea.assertOk()
        try greenTea.assertSee("Sencha from Shizuoka.")
        try greenTea.assertSee("$4.50 each")

        let missing = tester.get("/products/nope")
        try missing.assertStatus(404)
        try missing.assertSee("Nothing here")

        let nowhere = tester.get("/nowhere")
        try nowhere.assertStatus(404)
        try nowhere.assertSee("/nowhere")

        // Real lyn.js browser hydration + shared context('cart') + dark mode toggle
        let br = try tester.browser("/products/green-tea")
            .assertSee("Green tea")
            .assertSee("Cart: 0")
            .clickText("+")
            .click("button.add")
            .assertSee("2 in your cart")
            .assertSee("Cart: 2")
            .clickText("Dark")
            .assertSee("Light")
            .assertNoErrors()
            .run(repoRoot: repoRoot)
        XCTAssertTrue(br.errors.isEmpty, "Site browser errors: \(br.errors)")
    }

    // MARK: - 2. Kanban (SprintFlow) Full Parity + Studio + Admin + Browser Hydration

    func testKanbanDemoFullParityRpcsRestAdminStudioAndBrowser() throws {
        resetFrameworkState()
        let tmp = try makeTempDir("lyn-kanban-test")
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        Env.set("KANBAN_DATA_DIR", tmp)

        let project = LynProject(rootDir: (repoRoot as NSString).appendingPathComponent("examples/kanban"))
        XCTAssertTrue(project.check().isEmpty)
        _ = try project.refresh(force: true)
        let app = LynApp(project: project)
        _ = try app.enableStudio()
        _ = try app.enableAdmin(AdminPanelConfig(title: "SprintFlow Admin", requireLogin: false))
        let tester = AppTester(app)

        // All pages + exact phpeir stylesheet
        for path in ["/", "/?project=API", "/sprints", "/team", "/insights", "/login"] {
            let r = tester.get(path)
            XCTAssertEqual(r.status, 200, "Kanban GET \(path) returned \(r.status)")
            try r.assertSee("/style.css")
        }
        try tester.get("/jobs/999999").assertStatus(404)
        try tester.get("/style.css").assertOk().assertSee(".kanban-board")
        try tester.get("/").assertSee("SprintFlow").assertSee("SFL-108")
        try tester.get("/does-not-exist").assertStatus(404).assertSee("Board Not Found")

        // REST endpoints + list_projects RPC
        let healthRes = tester.get("/api/health")
        try healthRes.assertOk().assertSee("SprintFlow").assertSee("\"projects\":3")
        try tester.rpc("list_projects").assertOk().assertSee("SprintFlow Core").assertSee("API").assertSee("MOB")
        let metRes = tester.get("/api/projects/metrics?project=SFL")
        try metRes.assertOk().assertSee("completionPct").assertSee("totalTasks")

        // Seeded RPC reads & mutations
        let created = tester.rpc("quick_create_task", args: [.int(1), .int(2), .string("Verify Swift E2E drag-drop"), .int(2)])
        try created.assertOk().assertSee("SFL-117")
        let taskId = (try created.rpcResult())["id"]?.intValue ?? 0
        XCTAssertGreaterThan(taskId, 0)

        let moved = tester.rpc("move_kanban_task", args: [.int(Int64(taskId)), .int(3), .int(0)])
        try moved.assertOk().assertSee("In Progress")

        let addedCk = tester.rpc("add_checklist_item", args: [.int(Int64(taskId)), .string("Run swift test")])
        try addedCk.assertOk().assertSee("Run swift test")
        let toggledCk = tester.rpc("toggle_checklist_item", args: [.int(Int64(taskId)), .int(0)])
        try toggledCk.assertOk().assertSee("\"done\":true")

        let commented = tester.rpc("add_task_comment", args: [.int(Int64(taskId)), .string("Looks great!")])
        try commented.assertOk().assertSee("Looks great!")

        // Multipart attachment upload + download
        let uploadRes = tester.upload(
            "/api/tasks/\(taskId)/attachments",
            files: [UploadedFile(fieldName: "file", originalName: "spec.txt", clientMime: "text/plain", data: Data("SprintFlow attachment payload".utf8))]
        )
        try uploadRes.assertStatus(201).assertSee("spec.txt")
        let attId = (try uploadRes.json())["id"]?.intValue ?? 0
        XCTAssertGreaterThan(attId, 0)
        let dlRes = tester.get("/api/attachments/\(attId)/download")
        try dlRes.assertOk().assertSee("SprintFlow attachment payload")

        // Queue jobs (auto-balance & CSV export + download) + Mailer digest + Cron trigger
        let balRes = tester.rpc("dispatch_auto_balance", args: [.int(1)])
        try balRes.assertOk()
        let expRes = tester.rpc("dispatch_project_export", args: [.int(1)])
        try expRes.assertOk()
        let expJobId = (try expRes.rpcResult())["jobId"]?.intValue ?? 0
        XCTAssertGreaterThan(expJobId, 0)
        try tester.rpc("process_kanban_jobs", args: [.int(5)]).assertOk()
        let jobPage = tester.get("/jobs/\(expJobId)")
        XCTAssertEqual(jobPage.status, 200, "Kanban GET /jobs/\(expJobId) returned \(jobPage.status)")
        try jobPage.assertSee("Job #\(expJobId)")
        let csvDl = tester.get("/api/exports/\(expJobId)/download")
        XCTAssertEqual(csvDl.status, 200, "Kanban GET /api/exports/\(expJobId)/download returned \(csvDl.status): \(csvDl.body)")
        try csvDl.assertSee("SFL-108")

        try tester.rpc("send_sprint_digest", args: [.string("maya@sprintflow.io")]).assertOk()
        try tester.rpc("trigger_scheduled_tasks").assertOk().assertSee("overdue-task-audit")

        // Application Admin Console 1:1 parity (13 panels across 4 groups + RBAC)
        let adminHtml = tester.get("/_lyn/admin")
        try adminHtml.assertOk().assertSee("SprintFlow Admin").assertSee("rbacData")
        let adminHdr = ["X-Lyn-Admin": "1"]
        let schemaRes = tester.get("/_lyn/admin/api/schema", headers: adminHdr)
        try schemaRes.assertOk()
        let schemaJson = try schemaRes.json()
        let items = schemaJson["items"]?.arrayValue ?? []
        let groups = schemaJson["groups"]?.arrayValue ?? []
        XCTAssertGreaterThanOrEqual(items.count, 13, "Expected all 13 Kanban Admin panels, got \(items.count)")
        XCTAssertGreaterThanOrEqual(groups.count, 4, "Expected 4 Kanban Admin groups")
        let rbacRes = tester.get("/_lyn/admin/api/rbac", headers: adminHdr)
        try rbacRes.assertOk().assertSee("Administrator").assertSee("Workspace Admins")

        // Lyn Studio 1:1 parity (overview, routes, DB browser, profiler, impersonation, Docs dock)
        let studioHtml = tester.get("/_lyn/studio")
        try studioHtml.assertOk().assertSee("Lyn Studio").assertSee("docs/README.md")
        try tester.get("/_lyn/studio/api/overview").assertOk().assertSee("dbTables")
        try tester.get("/_lyn/studio/api/routes").assertOk().assertSee("/sprints")
        try tester.get("/_lyn/studio/api/db/tables").assertOk().assertSee("tasks")
        try tester.get("/_lyn/studio/api/db/rows?table=tasks").assertOk().assertSee("SFL-108")
        try tester.get("/_lyn/studio/api/impersonation").assertOk().assertSee("maya@sprintflow.io")

        // Real lyn.js browser hydration + interactive filter + dark mode toggle
        let br = try tester.browser("/", extraUris: ["/api/projects/metrics?project=SFL"])
            .assertSee("SprintFlow")
            .assertSee("SFL-108")
            .clickText("Urgent")
            .assertSee("SFL-108")
            .clickText("Dark Theme")
            .assertSee("Light Theme")
            .assertNoErrors()
            .run(repoRoot: repoRoot)
        XCTAssertTrue(br.errors.isEmpty, "Kanban browser errors: \(br.errors)")
    }

    // MARK: - 3. Roster (ShiftGrid) Full Parity + Compliance + Jobs + Browser Hydration

    func testRosterDemoFullParityComplianceJobsAndBrowser() throws {
        resetFrameworkState()
        let tmp = try makeTempDir("lyn-roster-test")
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        Env.set("ROSTER_DATA_DIR", tmp)

        let project = LynProject(rootDir: (repoRoot as NSString).appendingPathComponent("examples/roster"))
        XCTAssertTrue(project.check().isEmpty)
        _ = try project.refresh(force: true)
        let app = LynApp(project: project)
        let tester = AppTester(app)

        for path in ["/", "/requests", "/staff", "/analytics", "/login"] {
            try tester.get(path).assertOk().assertSee("/style.css")
        }
        try tester.get("/jobs/999999").assertStatus(404)
        try tester.get("/style.css").assertOk().assertSee(".roster-table")
        try tester.get("/").assertSee("ShiftGrid").assertSee("Elena Vance")

        // REST endpoints
        try tester.get("/api/roster/forecast").assertOk().assertSee("projectedCost")
        try tester.get("/api/holidays").assertOk().assertSee("date")

        // Compliance engine + mutations
        let roster = tester.rpc("list_week_roster", args: [.string("")])
        try roster.assertOk().assertSee("departments").assertSee("employees")
        let week = (try roster.rpcResult())["week"]?.stringValue ?? ""
        XCTAssertFalse(week.isEmpty)

        let prev = tester.rpc("preview_shift_conflicts", args: [.int(1), .string(week), .string("07:00"), .string("15:30"), .int(30), .int(0)])
        try prev.assertOk().assertSee("hours")

        // Create open shift, then claim it as staff
        let savedOpen = tester.rpc("save_shift", args: [
            .int(0), .int(0), .int(1), .string(week), .string("14:00"), .string("22:00"), .int(30), .string("evening"), .string("open"), .string("E2E test shift")
        ])
        try savedOpen.assertOk()
        let openShiftId = (try savedOpen.rpcResult())["id"]?.intValue ?? 0
        XCTAssertGreaterThan(openShiftId, 0)

        try tester.rpc("publish_week", args: [.string(week)]).assertOk()

        // Payroll export background job + CSV download
        let payJob = tester.rpc("dispatch_payroll_export", args: [.string(week)])
        try payJob.assertOk()
        let payId = (try payJob.rpcResult())["jobId"]?.intValue ?? 0
        XCTAssertGreaterThan(payId, 0)
        try tester.rpc("process_queued_jobs", args: [.int(5)]).assertOk()
        try tester.get("/jobs/\(payId)").assertOk().assertSee("Job #\(payId)")
        try tester.get("/api/payroll/\(payId)/download").assertOk().assertSee("Elena Vance")

        // Swap & Time-Off request workflow
        let ptoRes = tester.rpc("create_time_off", args: [.string("2026-12-28"), .string("2026-12-29"), .string("pto"), .string("Year-end break")])
        try ptoRes.assertOk()
        let ptoId = (try ptoRes.rpcResult()).intValue ?? 0
        try tester.rpc("review_time_off", args: [.int(Int64(ptoId)), .string("approved")]).assertOk()

        // Real lyn.js browser hydration + view toggle + dark mode toggle
        let yearStr = String(week.prefix(4))
        let br = try tester.browser("/", extraUris: [
            "/api/roster/forecast?week=\(week)",
            "/api/holidays?year=\(yearStr)&country=US"
        ])
            .assertSee("ShiftGrid")
            .assertSee("Weekly Roster")
            .clickText("Coverage")
            .assertSee("Daily Staffing Coverage")
            .clickText("Switch to Dark")
            .assertSee("Switch to Light")
            .assertNoErrors()
            .run(repoRoot: repoRoot)
        XCTAssertTrue(br.errors.isEmpty, "Roster browser errors: \(br.errors)")
    }

    // MARK: - 4. Coop (BayaniCoop) Full Parity + Financials + CSV + Browser Hydration

    func testCoopDemoFullParityFinancialsAndBrowser() throws {
        resetFrameworkState()
        let tmp = try makeTempDir("lyn-coop-test")
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        Env.set("COOP_DATA_DIR", tmp)

        let project = LynProject(rootDir: (repoRoot as NSString).appendingPathComponent("examples/coop"))
        XCTAssertTrue(project.check().isEmpty)
        _ = try project.refresh(force: true)
        let app = LynApp(project: project)
        let tester = AppTester(app)

        // All active portal pages + stylesheet + favicon (signed in as Elena Santos)
        for path in ["/", "/balances", "/savings", "/loans", "/appliances", "/store", "/raffles", "/approvals", "/employees", "/board", "/petty-cash"] {
            try tester.get(path).assertOk().assertSee("/style.css")
        }
        // Active member visiting /pending redirects to /; after signOut, /login and /signup render 200
        try tester.get("/pending").assertRedirect("/")
        try tester.rpc("signOut").assertOk()
        try tester.get("/login").assertOk().assertSee("BayaniCoop")
        try tester.get("/signup").assertOk().assertSee("Membership")
        try tester.rpc("signIn", args: [.string("elena@coop.local"), .string("coop1234")]).assertOk()
        try tester.get("/style.css").assertOk().assertSee("--primary: #0f6b4a")
        try tester.get("/favicon.svg").assertOk().assertSee("<svg")

        // Public v1 REST API + CSV Ledger export
        try tester.get("/api/v1/health").assertOk().assertSee("bayanicoop-api")
        try tester.get("/api/v1/summary").assertOk().assertSee("activeMembers")
        try tester.get("/api/v1/loan-configs").assertOk().assertSee("Regular Multi-Purpose Loan")
        try tester.get("/api/v1/loan-quote?configId=1&principal=30000&termMonths=6").assertOk().assertSee("monthlyPayment")
        try tester.get("/api/v1/store/products").assertOk().assertSee("FrostFree Inverter Refrigerator")
        try tester.get("/api/v1/raffles").assertOk().assertSee("Annual General Assembly Grand Raffle")
        let csvRes = tester.get("/export/ledger.csv")
        try csvRes.assertOk().assertSee("id,date,reference,account,type,amount,balance_after,note")

        // Financial RPC workflows (deposit -> withdrawal -> petty cash -> board resolution -> raffle ticket)
        try tester.rpc("savingsDeposit", args: [.int(1), .string("regular"), .double(2500), .string("Payroll savings")]).assertOk()
        try tester.rpc("savingsWithdraw", args: [.string("regular"), .double(500), .string("ATM cashout")]).assertOk()
        try tester.rpc("submitPettyVoucher", args: [.string("OfficeMart"), .string("Stationery"), .string("Printer ink"), .double(1200), .string("OR-123")]).assertOk()
        try tester.rpc("submitResolution", args: [.string("Launch Mobile Savings Alerts"), .string("Member Services"), .string("Enable SMS alerts for deposits.")]).assertOk()
        try tester.rpc("submitRaffleTickets", args: [.int(1), .int(1), .int(2), .string("Bonus saver tickets")]).assertOk()

        // Real lyn.js browser hydration on BayaniCoop dashboard
        let br = try tester.browser("/")
            .assertSee("BayaniCoop")
            .assertSee("Elena Santos")
            .assertSee("Member Services")
            .assertNoErrors()
            .run(repoRoot: repoRoot)
        XCTAssertTrue(br.errors.isEmpty, "Coop browser errors: \(br.errors)")
    }
}
