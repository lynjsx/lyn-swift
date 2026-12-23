import XCTest
@testable import LynSwift

/// What examples/coop keeps for staff and directors, and examples/roster for managers and leads, wherever it could show: in other pages,
/// in the menu's numbers, in the public endpoints and in what a page carries for its scripts.
final class DemoRulesTests: XCTestCase {
    /// A page as it is read: without its scripts, which hold the texts of all that it could show.
    private func text(_ page: TestResponse) throws -> String {
        try page.assertOk().body.replacingOccurrences(of: "(?s)<script.*?</script>", with: "", options: .regularExpression)
    }

    func testWhatTheCoopKeepsForStaffAndDirectors() throws {
        let app = try RunningApp.example("coop")
        defer { app.stop() }
        let elena = app.visitor(), marco = app.visitor(), carla = app.visitor(), nobody = app.visitor()
        for (person, name) in [(elena, "elena"), (marco, "marco"), (carla, "carla")] { try person.rpc("switchDemo", args: [.string("\(name)@coop.local")]).assertOk() }
        try nobody.rpc("signOut").assertOk()
        try carla.rpc("loansCoMakerDecision", args: [.int(3), .string("accept")]).assertOk()

        // The dashboard: no votes for a member, and of the audit trail what she did herself
        func actors(_ data: LynValue) -> Set<String> { Set((data["activity"]?.arrayValue ?? []).compactMap { $0["actorName"]?.stringValue }) }
        let hers = try carla.rpc("loadDashboard").rpcResult(), staffs = try marco.rpc("loadDashboard").rpcResult()
        XCTAssertEqual(hers["resolutions"]?.arrayValue?.count, 0)
        XCTAssertEqual(staffs["resolutions"]?.arrayValue?.count, 2)
        XCTAssertEqual(actors(hers), ["Carla Mendoza"])
        XCTAssertTrue(actors(staffs).isSuperset(of: ["Carla Mendoza", "Elena Santos", "Lia Navarro"]))

        // The menu: how long a queue is belongs to the queue
        let menu = try carla.rpc("loadShell").rpcResult(), staffMenu = try marco.rpc("loadShell").rpcResult()
        for queue in ["approvals", "board"] {
            XCTAssertEqual(menu[queue]?.intValue, 0, queue)
            XCTAssertGreaterThan(staffMenu[queue]?.intValue ?? 0, 0, queue)
        }

        // The public summary counts for all, and has the balance sheet for staff
        for visitor in [carla, nobody] {
            XCTAssertFalse(try visitor.get("/api/v1/summary").assertOk().assertSee("activeMembers").body.contains("cashOnHand"), "the balance sheet")
        }
        try marco.get("/api/v1/summary").assertOk().assertSee("cashOnHand")

        // A page that isn't for her says so: "₱0.00" and "please replenish" would be untrue
        for (path, what) in [("/approvals", "the approvals queue"), ("/board", "the board"), ("/petty-cash", "the petty cash")] {
            let page = try text(carla.get(path))
            XCTAssertTrue(page.contains("Only staff and directors see"), path)
            XCTAssertTrue(page.contains(what), path)
            for untrue in ["₱0.00", "Please replenish", "No pending"] { XCTAssertFalse(page.contains(untrue), "\(path) says \(untrue)") }
            XCTAssertFalse(try text(marco.get(path)).contains("Only staff and directors see"), path)
        }
        XCTAssertFalse(try text(carla.get("/employees")).contains(">Audit Trail<"))
        XCTAssertTrue(try text(marco.get("/employees")).contains(">Audit Trail<"))

        // Nor is it in what the pages carry for their scripts, where staff's have it
        let kept: [(path: String, secrets: [String])] = [
            ("/", ["RES-2026-02", "MEMBER_SIGNUP"]), ("/approvals", ["Lia Navarro", "PCV-2026-013"]), ("/board", ["RES-2026-02", "420,000.00"]),
            ("/petty-cash", ["PCV-2026-011", "18,450.00"]), ("/employees", ["MEMBER_SIGNUP", "38000"])
        ]
        for (path, secrets) in kept {
            let staffPage = try marco.get(path).assertOk(), page = try carla.get(path).assertOk()
            for secret in secrets {
                try staffPage.assertSee(secret)
                XCTAssertFalse(page.body.contains(secret), "\(path) has \(secret)")
            }
            for person in [carla, marco] { XCTAssertEqual(try person.browser(path).run(repoRoot: RunningApp.repo).errors, [], path) }
        }

        // For staff the pages work as they did: a member let in, and a voucher asked for
        _ = try marco.browser("/approvals").clickText("Approve").run(repoRoot: RunningApp.repo)
        XCTAssertEqual(try marco.rpc("loadApprovals").rpcResult()["applicants"]?.arrayValue?.count, 0)
        _ = try marco.browser("/petty-cash").type("[name=\"payee\"]", "OfficeMart").submit("form.voucher").run(repoRoot: RunningApp.repo)
        XCTAssertEqual(try marco.rpc("loadPettyCash").rpcResult()["vouchers"]?.arrayValue?.first?["payee"]?.stringValue, "OfficeMart")

        // Who is made staff sees it at once, and who no longer is no more
        func make(staff: Bool) throws {
            try elena.rpc("employeesSaveRoles", args: [.int(3), .bool(staff), .string(staff ? "store_clerk" : "none"), .double(staff ? 20000 : 0), .bool(false), .string("none")]).assertOk()
        }
        try make(staff: true)
        try carla.get("/petty-cash").assertOk().assertSee("PCV-2026-011")
        try carla.get("/api/v1/summary").assertOk().assertSee("cashOnHand")
        try make(staff: false)
        XCTAssertFalse(try carla.get("/petty-cash").assertOk().body.contains("PCV-2026-011"), "no staff any more")
        XCTAssertFalse(try carla.get("/api/v1/summary").assertOk().body.contains("cashOnHand"), "no staff any more")
    }

    func testWhatTheRosterKeepsForManagersAndLeads() throws {
        let app = try RunningApp.example("roster")
        defer { app.stop() }
        let elena = app.visitor(), marcus = app.visitor(), priya = app.visitor()
        for (person, id) in [(elena, 1), (marcus, 2), (priya, 3)] { try person.rpc("switch_persona", args: [.int(Int64(id))]).assertOk() }

        // In a week that one person works, what the week costs says what that person earns: 8 hours of Devon's
        let next = try XCTUnwrap(elena.rpc("list_week_roster", args: [.string("")]).rpcResult()["nextWeek"]?.stringValue)
        try elena.rpc("save_shift", args: [
            .int(0), .int(4), .int(1), .string(next), .string("07:00"), .string("15:30"), .int(30), .string("morning"), .string("published"), .string("")
        ]).assertOk()
        for (person, cost) in [(elena, 248.0), (marcus, 248), (priya, 0)] {
            let summary = try person.rpc("list_week_roster", args: [.string(next)]).rpcResult()["summary"]
            XCTAssertEqual(summary?["hours"]?.doubleValue, 8)
            XCTAssertEqual(summary?["cost"]?.doubleValue, cost)
            let forecast = try person.get("/api/roster/forecast?week=\(next)").assertOk().json()
            XCTAssertEqual(forecast["projectedCost"]?.doubleValue, cost)
            XCTAssertEqual(forecast["budgetPct"]?.doubleValue == 0, cost == 0)
            XCTAssertGreaterThan(forecast["understaffedDays"]?.intValue ?? 0, 0)
        }

        // The pages: gaps in the plan for staff where managers and leads see the budget
        for (person, isShown) in [(elena, true), (marcus, true), (priya, false)] {
            let home = try text(person.get("/")), staff = try text(person.get("/staff"))
            XCTAssertEqual(home.contains("Projected Budget"), isShown)
            XCTAssertEqual(home.contains("Understaffed Days"), !isShown)
            XCTAssertEqual(staff.contains("pay rates"), isShown)
            for path in ["/", "/staff"] { XCTAssertEqual(try person.browser(path).run(repoRoot: RunningApp.repo).errors, [], path) }
        }

        // Who becomes a lead sees it at once, and then no more; and no zero is ever saved as somebody's rate
        func cost() throws -> Double? { try priya.rpc("list_week_roster", args: [.string(next)]).rpcResult()["summary"]?["cost"]?.doubleValue }
        func make(_ role: String) throws {
            try marcus.rpc("save_employee", args: [
                .int(3), .string("Priya Nair"), .string("priya@shiftgrid.io"), .int(1), .string(role), .string("ER RN"), .double(36), .int(36), .string("ACLS,Triage")
            ]).assertOk()
        }
        try make("lead")
        XCTAssertEqual(try cost(), 248, "a lead now")
        try make("staff")
        XCTAssertEqual(try cost(), 0, "no lead any more")
        let rates = try elena.rpc("list_staff_directory").rpcResult()["employees"]?.arrayValue?.compactMap { $0["hourly_rate"]?.doubleValue } ?? []
        XCTAssertEqual(rates.count, 12)
        XCTAssertFalse(rates.contains(0))
    }
}
