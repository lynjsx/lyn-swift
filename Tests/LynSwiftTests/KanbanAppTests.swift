import XCTest
@testable import LynSwift

/// examples/kanban, compiled and served: its pages, functions, endpoints, jobs, admin console and Studio.
final class KanbanAppTests: LynTestCase {
    func testSprintFlow() throws {
        let app = try RunningApp.example("kanban")
        defer { app.stop() }
        let tester = app.visitor()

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
        try studioHtml.assertOk().assertSee("Lyn Studio").assertSee("CRUD Generator")
        try tester.get("/_lyn/studio/api/overview").assertOk().assertSee("tablesCount")
        try tester.get("/_lyn/studio/api/routes").assertOk().assertSee("/sprints")
        try tester.get("/_lyn/studio/api/db/tables").assertOk().assertSee("tasks")
        try tester.get("/_lyn/studio/api/db/rows?table=tasks").assertOk().assertSee("SFL-108")
        try tester.get("/_lyn/studio/api/impersonation").assertOk().assertSee("maya@sprintflow.io")

        try tester.get("/").assertOk().assertSee("SFL-108")
        // Real lyn.js browser hydration + interactive filter + dark mode toggle
        let br = try tester.browser("/", extraUris: ["/api/projects/metrics?project=SFL"])
            .assertSee("SprintFlow")
            .assertSee("SFL-108")
            .clickText("Urgent")
            .assertSee("SFL-108")
            .clickText("Dark Theme")
            .assertSee("Light Theme")
            .clickText("All Priorities")
            .dragAndDrop("[data-task-id=\"1\"]", "[data-col-id=\"3\"]")
            .assertSee("Moved to In Progress — WIP limit exceeded")
            .clickText("+ New Task")
            .type(".quick-input", "Typed in a browser")
            .submit(".quick-form")
            .assertSee("Created SFL-118")
            .assertNoErrors()
            .run(repoRoot: RunningApp.repo)
        XCTAssertTrue(br.errors.isEmpty, "Kanban browser errors: \(br.errors)")

        // Who may do what: a member can't edit columns, and somebody signed out sees nothing
        try tester.rpc("switch_user", args: [.int(4)]).assertOk()
        try tester.get("/").assertOk().assertSee("Lucas Meyer").assertDontSee("+ Add Column")
        for path in ["/", "/sprints", "/team"] { try tester.assertLive(path) }
        try tester.rpc("save_board_column", args: [.int(1), .int(0), .string("Mine"), .string("#000000"), .int(0)]).assertStatus(403)
        try tester.get("/api/exports/\(expJobId)/download").assertStatus(404)
        try tester.rpc("sign_out_user").assertOk()
        try tester.get("/").assertRedirect("/login")
        try tester.get("/login").assertOk().assertDontSee("SFL-108")
        try tester.rpc("load_kanban_board", args: [.string("SFL")]).assertStatus(401)
        try tester.rpc("sign_in_user", args: [.string("jordan@sprintflow.io"), .string("demo1234")]).assertOk()
        try tester.get("/").assertOk().assertSee("Jordan Cruz")
    }

    func testInProductionItIsNoDemo() throws {
        try RunningApp.assertNoDemo("kanban", switching: ("switch_user", 1), signIn: ("sign_in_user", "jordan@sprintflow.io"), demo: "demo1234", see: "Jordan Cruz", reads: "load_team_workload")
    }
}
