import XCTest
@testable import LynSwift

/// examples/roster, compiled and served: its pages, the rules for a shift, requests, jobs, and who may do what.
final class RosterAppTests: LynTestCase {
    func testShiftGrid() throws {
        let app = try RunningApp.example("roster")
        defer { app.stop() }
        let tester = app.visitor()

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
            .int(0), .int(0), .int(1), .string(week), .string("14:00"), .string("22:00"), .int(30), .string("afternoon"), .string("open"), .string("E2E test shift")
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
            .clickText("Grid")
            .clickText("+ New Shift")
            .assertSee("Schedule New Shift")
            .submit("form")
            .assertSee("Shift scheduled")
            .clickText("Publish Drafts")
            .assertSee("No draft shifts to publish.")
            .assertNoErrors()
            .run(repoRoot: RunningApp.repo)
        XCTAssertTrue(br.errors.isEmpty, "Roster browser errors: \(br.errors)")

        // The rules: no second shift at the same time, and none for who has the day off
        let busy = tester.rpc("preview_shift_conflicts", args: [.int(2), .string(week), .string("08:00"), .string("16:30"), .int(30), .int(0)])
        try busy.assertOk().assertSee("Overlaps existing shift")
        try tester.rpc("save_shift", args: [
            .int(0), .int(2), .int(1), .string(week), .string("08:00"), .string("16:30"), .int(30), .string("morning"), .string("draft"), .string("")
        ]).assertStatus(422).assertSee("Overlaps existing shift")
        try tester.rpc("save_shift", args: [
            .int(0), .int(0), .int(1), .string(week), .string("25:00"), .string("16:30"), .int(30), .string("morning"), .string("open"), .string("")
        ]).assertStatus(422)

        // The admin console has the app's panels, and their functions answer nobody else
        try tester.get("/_lyn/admin").assertOk().assertSee("ShiftGrid Admin")
        try tester.get("/_lyn/admin/api/schema", headers: ["X-Lyn-Admin": "1"]).assertOk().assertSee("ShiftGrid Health").assertSee("Weekly Budget Forecast")
        try app.visitor().rpc("admin_forecast").assertStatus(404)

        // Staff claim shifts and ask, and don't decide
        let priya = app.visitor()
        try priya.rpc("switch_persona", args: [.int(3)]).assertOk()
        try priya.get("/").assertOk().assertSee("Staff View · Claim").assertDontSee("class=\"cell-add\"")
        try priya.rpc("delete_shift", args: [.int(Int64(openShiftId))]).assertStatus(403)
        // Pay is for who manages the roster: for the others it isn't only hidden
        try tester.get("/staff").assertSee(">Rate<").assertSee("href=\"/analytics\"")
        try priya.get("/staff").assertOk().assertDontSee(">Rate<").assertDontSee("href=\"/analytics\"")
        for (who, isShown) in [(tester, true), (priya, false)] {
            let rates = try XCTUnwrap(try who.rpc("list_staff_directory").assertOk().rpcResult()["employees"]?.arrayValue).compactMap { $0["hourly_rate"]?.doubleValue }
            XCTAssertGreaterThan(rates.count, 5); XCTAssertEqual(rates.contains { $0 > 0 }, isShown)
        }
        try priya.get("/analytics").assertRedirect("/")
        try priya.rpc("get_analytics", args: [.string("")]).assertStatus(403)
        try priya.rpc("dispatch_payroll_export", args: [.string(week)]).assertStatus(403)
        try priya.rpc("review_time_off", args: [.int(Int64(ptoId)), .string("rejected")]).assertStatus(403)
        try priya.rpc("create_swap_request", args: [.int(1), .int(0), .string("Not my shift")]).assertStatus(404)
        try priya.get("/api/payroll/\(payId)/download").assertStatus(404)
        try priya.get("/jobs/\(payId)").assertStatus(404)
        try priya.rpc("sign_out_employee").assertOk()
        try priya.get("/").assertRedirect("/login")
        try priya.get("/login").assertOk()
        try priya.rpc("list_week_roster", args: [.string("")]).assertStatus(401)
        try priya.get("/api/roster/forecast").assertStatus(401)
        try priya.rpc("sign_in_employee", args: [.string("marcus@shiftgrid.io"), .string("demo1234")]).assertOk()
        try priya.get("/").assertOk().assertSee("Marcus Reyes").assertSee("class=\"cell-add\"")
    }

    func testInProductionItIsNoDemo() throws {
        try RunningApp.assertNoDemo("roster", switching: ("switch_persona", 1), signIn: ("sign_in_employee", "elena@shiftgrid.io"), demo: "demo1234", see: "Elena", reads: "list_requests")
    }
}
