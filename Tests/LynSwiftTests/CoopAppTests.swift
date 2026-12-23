import XCTest
@testable import LynSwift

/// examples/coop, compiled and served: its pages, endpoints, money, votes, and who may do what.
final class CoopAppTests: LynTestCase {
    func testBayaniCoop() throws {
        let app = try RunningApp.example("coop")
        defer { app.stop() }
        let tester = app.visitor()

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
        try tester.rpc("savingsDeposit", args: [.int(1), .string("regular_savings"), .double(2500), .string("Payroll savings")]).assertOk()
        try tester.rpc("savingsWithdraw", args: [.string("regular_savings"), .double(500), .string("ATM cashout")]).assertOk()
        try tester.rpc("submitPettyVoucher", args: [.string("OfficeMart"), .string("Stationery"), .string("Printer ink"), .double(1200), .string("OR-123")]).assertOk()
        try tester.rpc("submitResolution", args: [.string("Launch Mobile Savings Alerts"), .string("Member Services"), .string("Enable SMS alerts for deposits.")]).assertOk()
        try tester.rpc("submitRaffleTickets", args: [.int(1), .int(1), .int(2), .string("Bonus saver tickets")]).assertOk()

        // In the browser: a deposit, and the frame around the page follows it
        let br = try tester.browser("/")
            .assertSee("BayaniCoop")
            .assertSee("Elena Santos")
            .assertSee("Member Services")
            .assertNoErrors()
            .run(repoRoot: RunningApp.repo)
        XCTAssertTrue(br.errors.isEmpty, "\(br.errors)")
        let chair = app.visitor()
        let paid = try chair.browser("/savings")
            .assertSee("₱44,000.00") // (what she has after the deposit and the withdrawal above)
            .type("[name=\"amount\"]", "250.5")
            .submit("form")
            .assertSee("Deposit posted!")
            .assertSee("₱44,250.50")
            .clickText("Withdraw")
            .type("[name=\"amount\"]", "9999999")
            .submit("form")
            .assertSee("Insufficient balance.")
            .run(repoRoot: RunningApp.repo)
        XCTAssertTrue(paid.errors.isEmpty, "\(paid.errors)")
        try chair.get("/export/ledger.csv").assertSee("regular_savings,deposit,250.50,44250.50")

        // A member sees no queues, and can't decide in them
        let member = app.visitor()
        try member.rpc("switchDemo", args: [.string("carla@coop.local")]).assertOk()
        try member.get("/approvals").assertOk().assertSee("Only staff and directors see").assertDontSee("PCV-2026-013")
        try member.get("/employees").assertOk().assertDontSee("38,000").assertDontSee("passwordHash")
        let refused: [(String, [LynValue])] = [
            ("submitStaffLoanDecision", [.int(2), .string("approve")]), ("submitBoardLoanDecision", [.int(3), .string("approve")]), ("submitDisburseLoan", [.int(3)]),
            ("submitMemberDecision", [.int(7), .string("approve")]), ("submitRaffleDraw", [.int(1), .int(0)]), ("submitRaffleTickets", [.int(1), .int(3), .int(5), .string("me")]),
            ("employeesSaveLoanConfig", [.int(1), .double(0), .double(1e6), .int(0), .double(1e6), .bool(true)]), ("employeesSaveProduct", [.int(1), .double(1), .int(1)]),
            ("employeesSaveRoles", [.int(3), .bool(true), .string("manager"), .double(1), .bool(true), .string("chair")]), ("savingsPostDividends", [.double(2), .double(4)]),
            ("savingsDeposit", [.int(1), .string("regular_savings"), .double(5), .string("")]), ("savingsDeposit", [.int(3), .string("share_capital"), .double(5), .string("")]),
            ("loansRepay", [.int(1), .string("cash")]), ("submitReplenish", [.double(5), .string("")]), ("submitResolutionVote", [.int(2), .string("approve")])
        ]
        for (fn, args) in refused { XCTAssertEqual(member.rpc(fn, args: args).status, 403, fn) }
        XCTAssertEqual(member.rpc("loansRepay", args: [.int(2), .string("cash")]).status, 404, "somebody else's loan")
        try member.rpc("loansRepay", args: [.int(1), .string("savings")]).assertOk()
        try member.get("/savings").assertOk().assertSee(">Withdraw<").assertDontSee(">Deposit<")
        let loans = try member.browser("/loans").clickText("My Loans").clickText("Pay Installment (Savings)").assertSee("LN-2026-0001").run(repoRoot: RunningApp.repo)
        XCTAssertEqual(loans.errors, [])
        XCTAssertThrowsError(try member.browser("/loans").clickText("My Loans").clickText("Pay (Cash)").run(repoRoot: RunningApp.repo), "no such button")
        // What management reads is empty for a member, not only hidden
        for (fn, lists) in [("loadApprovals", ["applicants", "staffLoans", "boardLoans", "vouchers"]), ("loadBoard", ["resolutions", "loans"]), ("loadPettyCash", ["vouchers"]), ("loadEmployees", ["audit"])] {
            let mine = try member.rpc(fn).assertOk().rpcResult(), all = try tester.rpc(fn).assertOk().rpcResult()
            for list in lists { XCTAssertEqual(mine[list], [], "\(fn) \(list)") }
            XCTAssertTrue(lists.contains { all[$0]?.arrayValue?.isEmpty == false }, fn)
            for sum in [mine["cashOnHand"], mine["fund"]?["balance"]] { if let sum { XCTAssertEqual(sum.doubleValue, 0, fn) } }
        }
        XCTAssertEqual(member.rpc("savingsWithdraw", args: [.string("share_capital"), .double(31500), .string("")]).status, 422, "share capital keeps ₱1,000")

        // A loan's way: co-maker, staff, money. Each step once.
        try member.rpc("loansCoMakerDecision", args: [.int(3), .string("accept")]).assertOk()
        try member.rpc("loansCoMakerDecision", args: [.int(3), .string("decline")]).assertStatus(422)
        let officer = app.visitor()
        try officer.rpc("switchDemo", args: [.string("marco@coop.local")]).assertOk()
        try officer.rpc("submitDisburseLoan", args: [.int(2)]).assertStatus(422)
        try officer.rpc("submitStaffLoanDecision", args: [.int(2), .string("approve")]).assertOk()
        try officer.rpc("submitDisburseLoan", args: [.int(2)]).assertOk()
        try officer.rpc("submitDisburseLoan", args: [.int(2)]).assertStatus(422)
        try officer.rpc("submitBoardLoanDecision", args: [.int(3), .string("approve")]).assertStatus(403)
        // Two of three directors are a quorum: Elena has voted
        let treasurer = app.visitor()
        try treasurer.rpc("switchDemo", args: [.string("david@coop.local")]).assertOk()
        try treasurer.rpc("submitBoardLoanDecision", args: [.int(3), .string("approve")]).assertOk()
        try treasurer.rpc("submitDisburseLoan", args: [.int(3)]).assertOk()

        // Who applied waits outside, and who signed out sees nothing
        let applicant = app.visitor()
        try applicant.rpc("signUp", args: [.string("Ana Cruz"), .string("ana@x.ph"), .string("secret1"), .string(""), .string("Ops"), .string(""), .double(5000)]).assertOk().assertSee("/pending")
        try applicant.get("/savings").assertRedirect("/pending")
        try applicant.rpc("loadSavings").assertStatus(403)
        try applicant.rpc("signOut").assertOk()
        try applicant.get("/savings").assertRedirect("/login")
        try applicant.rpc("loadSavings").assertStatus(401)
        try applicant.get("/export/ledger.csv").assertStatus(401)
    }

    func testInProductionItIsNoDemo() throws {
        try RunningApp.assertNoDemo("coop", switching: ("switchDemo", "elena@coop.local"), signIn: ("signIn", "elena@coop.local"), demo: "coop1234", see: "Elena Santos", reads: "loadDashboard")
    }
}
