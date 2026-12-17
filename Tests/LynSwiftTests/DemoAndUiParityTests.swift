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


    // MARK: - 2. Kanban (SprintFlow) Full Parity + Studio + Admin + Browser Hydration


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
