import XCTest
@testable import LynSwift

/// What examples/coop keeps for staff and directors, and examples/roster for managers and leads, wherever it could show: in other pages,
/// in the menu's numbers, in the public endpoints and in what a page carries for its scripts.
final class DemoRulesTests: XCTestCase {
    /// A page as it is read: without its scripts, which hold the texts of all that it could show.
    private func text(_ page: TestResponse) throws -> String {
        try page.assertOk().body.replacingOccurrences(of: "(?s)<script.*?</script>|<!--.*?-->", with: "", options: .regularExpression)
    }

    func testWhatTheCoopKeepsForStaffAndDirectors() throws {
        let app = try RunningApp.example("coop")
        defer { app.stop() }
        let elena = app.visitor(), marco = app.visitor(), sofia = app.visitor(), carla = app.visitor(), nobody = app.visitor()
        for (person, name) in [(elena, "elena"), (marco, "marco"), (sofia, "sofia"), (carla, "carla")] {
            try person.rpc("switchDemo", args: [.string("\(name)@coop.local")]).assertOk()
        }
        try nobody.rpc("signOut").assertOk()
        let staff = [elena, marco] // (a director who is no employee, and an employee who is no director)
        func make(_ id: Int64, staff: Bool) throws {
            try elena.rpc("employeesSaveRoles", args: [.int(id), .bool(staff), .string(staff ? "store_clerk" : "none"), .double(staff ? 20000 : 0), .bool(false), .string("none")]).assertOk()
        }

        // Carla is a member. The dashboard shows her no votes, and of the audit trail what she did herself
        try carla.rpc("loansCoMakerDecision", args: [.int(3), .string("accept")]).assertOk()
        try carla.rpc("submitStoreOrder", args: [.object([("6", .int(1))]), .string("cash_pickup"), .string("pickup")]).assertOk()
        try carla.rpc("savingsTransfer", args: [.string("regular_savings"), .string("share_capital"), .double(100)]).assertOk()
        func dashboard(_ person: AppTester) throws -> (votes: Int?, actors: Set<String>, page: String) {
            let data = try person.rpc("loadDashboard").rpcResult()
            return (data["resolutions"]?.arrayValue?.count, Set((data["activity"]?.arrayValue ?? []).compactMap { $0["actorName"]?.stringValue }), try text(person.get("/")))
        }
        let hers = try dashboard(carla)
        XCTAssertEqual(hers.votes, 0)
        XCTAssertEqual(hers.actors, ["Carla Mendoza"])
        for shown in ["Your Activity", "COMAKER_ACCEPT", "STORE_ORDER", "SAVINGS_TRANSFER"] { XCTAssertTrue(hers.page.contains(shown), shown) }
        for kept in ["Open Board Resolutions", "Activity Feed"] { XCTAssertFalse(hers.page.contains(kept), kept) }
        for person in staff {
            let theirs = try dashboard(person)
            XCTAssertEqual(theirs.votes, 2)
            XCTAssertTrue(theirs.actors.isSuperset(of: ["Carla Mendoza", "Lia Navarro"]))
            for shown in ["Open Board Resolutions (2)", "Cooperative Activity Feed"] { XCTAssertTrue(theirs.page.contains(shown), shown) }
        }

        // The menu: only staff and directors see how much waits
        for queue in ["approvals", "board", "orders"] {
            XCTAssertEqual(try carla.rpc("loadShell").rpcResult()[queue]?.intValue, 0, queue)
            for person in staff { XCTAssertGreaterThan(try person.rpc("loadShell").rpcResult()[queue]?.intValue ?? 0, 0, queue) }
        }

        // The public summary counts for all, and has the balance sheet for staff
        for visitor in [carla, nobody] {
            XCTAssertFalse(try visitor.get("/api/v1/summary").assertOk().assertSee("activeMembers").body.contains("cashOnHand"), "the balance sheet")
        }
        for person in staff { try person.get("/api/v1/summary").assertOk().assertSee("cashOnHand") }

        // A page that isn't for her says so: "₱0.00" and "please replenish" would be untrue
        for (path, what) in [("/approvals", "the approvals queue"), ("/board", "the board"), ("/petty-cash", "the petty cash")] {
            let page = try text(carla.get(path))
            XCTAssertTrue(page.contains("Only staff and directors see"), path)
            XCTAssertTrue(page.contains(what), path)
            for untrue in ["₱0.00", "Please replenish", "No pending"] { XCTAssertFalse(page.contains(untrue), "\(path) says \(untrue)") }
            for person in staff { XCTAssertFalse(try text(person.get(path)).contains("Only staff and directors see"), path) }
        }
        XCTAssertFalse(try text(carla.get("/employees")).contains(">Audit Trail<"))
        for person in staff { XCTAssertTrue(try text(person.get("/employees")).contains(">Audit Trail<")) }

        // Nor is it in what the pages carry for their scripts, where staff's have it
        let kept: [(path: String, secrets: [String])] = [
            ("/", ["RES-2026-02", "MEMBER_SIGNUP"]), ("/balances", ["420,000.00", "420000"]), ("/approvals", ["Lia Navarro", "PCV-2026-013"]),
            ("/board", ["RES-2026-02", "420,000.00", "420000"]), ("/petty-cash", ["PCV-2026-011", "18,450.00", "18450"]), ("/employees", ["Lia Navarro", "MEMBER_SIGNUP", "38000"])
        ]
        for (path, secrets) in kept {
            let staffPage = try marco.get(path).assertOk(), page = try carla.get(path).assertOk()
            for secret in secrets {
                try staffPage.assertSee(secret)
                XCTAssertFalse(page.body.contains(secret), "\(path) has \(secret)")
            }
            for person in [carla, marco] { XCTAssertEqual(try person.browser(path).run(repoRoot: RunningApp.repo).errors, [], path) }
            // (a page follows the same tables for everybody: open before somebody becomes staff, it goes on with what it shows then)
            XCTAssertEqual(try carla.assertLive(path), try marco.assertLive(path), path)
        }

        // A loan as its borrower gets it: where it stands, and not who reviewed it or how the directors vote on it
        try marco.rpc("submitStaffLoanDecision", args: [.int(2), .string("approve")]).assertOk()
        try make(5, staff: false) // (Sofia, whose loan that is)
        for (person, fn) in [(carla, "loadLoans"), (carla, "loadBalances"), (sofia, "loadAppliances")] {
            let loans = try person.rpc(fn).rpcResult()["loans"]?.arrayValue ?? []
            XCTAssertFalse(loans.isEmpty, fn)
            for loan in loans {
                XCTAssertNil(loan["staffReviewedBy"]?.stringValue, fn)
                XCTAssertEqual(loan["boardVotes"]?.arrayValue?.count, 0, fn)
            }
        }
        try marco.rpc("loadApprovals").assertOk().assertSee("\"staffReviewedBy\":\"Marco Reyes\"").assertSee("Strong repayment history")

        // For staff the pages work as they did: a member let in, and a voucher asked for
        _ = try marco.browser("/approvals").clickText("Approve").run(repoRoot: RunningApp.repo)
        XCTAssertEqual(try marco.rpc("loadApprovals").rpcResult()["applicants"]?.arrayValue?.count, 0)
        _ = try marco.browser("/petty-cash").type("[name=\"payee\"]", "OfficeMart").submit("form.voucher").run(repoRoot: RunningApp.repo)
        XCTAssertEqual(try marco.rpc("loadPettyCash").rpcResult()["vouchers"]?.arrayValue?.first?["payee"]?.stringValue, "OfficeMart")

        // A new role counts at once, in both directions, and the answers say so: an open page follows them
        for isStaff in [true, false] {
            try make(3, staff: isStaff)
            for fn in ["loadDashboard", "loadApprovals", "loadBoard", "loadPettyCash", "loadEmployees"] {
                XCTAssertEqual(try carla.rpc(fn).rpcResult()["isStaff"]?.boolValue, isStaff, fn)
            }
            XCTAssertEqual(try carla.get("/petty-cash").assertOk().body.contains("PCV-2026-011"), isStaff)
            XCTAssertEqual(try carla.get("/api/v1/summary").assertOk().body.contains("cashOnHand"), isStaff)
        }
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
        for (person, isManager) in [(elena, true), (marcus, true), (priya, false)] {
            let summary = try person.rpc("list_week_roster", args: [.string(next)]).rpcResult()["summary"]
            XCTAssertEqual(summary?["hours"]?.doubleValue, 8)
            XCTAssertEqual(summary?["cost"]?.doubleValue, isManager ? 248 : nil)
            let forecast = try person.get("/api/roster/forecast?week=\(next)").assertOk().json()
            XCTAssertEqual(forecast["projectedCost"]?.doubleValue, isManager ? 248 : nil)
            XCTAssertEqual(forecast["budgetPct"]?.intValue, isManager ? 1 : nil)
            XCTAssertEqual(forecast["understaffedDays"]?.intValue, 7)

            // The pages, with what they carry for their scripts: staff see the gaps in the plan where managers and leads see the budget
            let page = try person.get("/?week=\(next)"), home = try text(page), staff = try text(person.get("/staff"))
            XCTAssertEqual(page.body.contains("\"cost\":248"), isManager)
            XCTAssertEqual(home.contains("Projected Budget"), isManager)
            XCTAssertEqual(home.contains("Understaffed Days</div><div class=\"kpi-val\">7</div>"), !isManager)
            XCTAssertEqual(staff.contains("pay rates"), isManager)
            for path in ["/", "/staff", "/requests"] {
                XCTAssertEqual(try person.browser(path).run(repoRoot: RunningApp.repo).errors, [], path)
                try person.assertLive(path)
            }
        }

        // A new role counts at once, in both directions, and the answers say so: an open page follows them
        func make(_ role: String) throws {
            try marcus.rpc("save_employee", args: [
                .int(3), .string("Priya Nair"), .string("priya@shiftgrid.io"), .int(1), .string(role), .string("ER RN"), .double(36), .int(36), .string("ACLS,Triage")
            ]).assertOk()
            for (fn, args) in [("list_week_roster", [LynValue.string(next)]), ("list_requests", []), ("list_staff_directory", [])] {
                XCTAssertEqual(try priya.rpc(fn, args: args).rpcResult()["isManager"]?.boolValue, role != "staff", fn)
            }
        }
        try make("lead")
        let job = try XCTUnwrap(priya.rpc("dispatch_payroll_export", args: [.string(next)]).rpcResult()["jobId"]?.intValue)
        try priya.rpc("process_queued_jobs", args: [.int(5)]).assertOk()
        let file = "/api/payroll/\(job)/download"
        try priya.get(file).assertOk().assertSee("Devon Brooks")
        try priya.get("/jobs/\(job)").assertOk()

        // The export she made as a lead has everybody's pay: it isn't hers any more either
        try make("staff")
        for path in [file, "/jobs/\(job)"] { try priya.get(path).assertStatus(404) }
        try priya.rpc("job_progress", args: [.int(Int64(job))]).assertStatus(404)
    }
}

extension AppTester {
    /// Live updates reach this person: the page may follow all that its live() values ask for. It asks for all at once, so one that is refused stops the others.
    /// The tables it follows.
    @discardableResult func assertLive(_ path: String) throws -> Set<Substring> {
        let lists = try get(path).assertOk().body.components(separatedBy: "\"channels\":[").dropFirst()
        let channels = Set(lists.flatMap { $0.prefix { $0 != "]" }.replacingOccurrences(of: "\"", with: "").split(separator: ",").map(String.init) })
        XCTAssertFalse(channels.isEmpty, "\(path) follows nothing")
        try live(channels: channels.sorted()).assertOk()
        return Set(channels.map { $0.prefix { $0 != ":" } })
    }
}
