import Foundation
import LynSwift

/// The workspace a new database starts with: people, projects, sprints, tasks, comments.
func seedIfEmpty() throws {
    guard try Db.table("users").count() == 0 else { return }
    let now = unixTime()
    let pwHash = try Auth.hash(firstPassword())
    let d: (Int) -> String = { daysFromToday($0) }

    // 6 Users
    let usersSeed: [(String, String, String, String, String, Int)] = [
        ("Maya Lin", "maya@sprintflow.io", "admin", "VP of Engineering", "#6366f1", 18),
        ("Jordan Cruz", "jordan@sprintflow.io", "lead", "Staff Backend Eng", "#0ea5e9", 24),
        ("Aisha Patel", "aisha@sprintflow.io", "lead", "Design Systems Lead", "#ec4899", 20),
        ("Lucas Meyer", "lucas@sprintflow.io", "member", "Full-Stack Engineer", "#10b981", 22),
        ("Nadia Kim", "nadia@sprintflow.io", "member", "Platform & SRE", "#f59e0b", 20),
        ("Rafael Silva", "rafael@sprintflow.io", "member", "QA & Automation", "#8b5cf6", 16)
    ]
    var uIds: [Int] = []
    for u in usersSeed {
        let id = try Db.insertGetId(
            "INSERT INTO users (name, email, password_hash, role, title, avatar_color, capacity_pts) VALUES (?, ?, ?, ?, ?, ?, ?)",
            [.string(u.0), .string(u.1), .string(pwHash), .string(u.2), .string(u.3), .string(u.4), .int(Int64(u.5))]
        )
        uIds.append(id)
    }
    let (maya, jordan, aisha, lucas, nadia, rafael) = (uIds[0], uIds[1], uIds[2], uIds[3], uIds[4], uIds[5])

    // 3 Projects
    let sflId = try Db.insertGetId(
        "INSERT INTO projects (code, name, description, color, lead_id, next_seq, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        [.string("SFL"), .string("SprintFlow Core"), .string("Core web platform, Kanban board, realtime sync, and billing workflows."), .string("#6366f1"), .int(Int64(maya)), .int(117), .int(now - 30 * 86400)]
    )
    let apiId = try Db.insertGetId(
        "INSERT INTO projects (code, name, description, color, lead_id, next_seq, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        [.string("API"), .string("Realtime API & Edge"), .string("High-throughput Redis/Mercure pub-sub gateway, OAuth PKCE, and webhook workers."), .string("#0ea5e9"), .int(Int64(jordan)), .int(209), .int(now - 20 * 86400)]
    )
    let mobId = try Db.insertGetId(
        "INSERT INTO projects (code, name, description, color, lead_id, next_seq, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        [.string("MOB"), .string("Mobile Companion"), .string("Offline-first PWA, push notifications, and quick sprint triage."), .string("#10b981"), .int(Int64(aisha)), .int(305), .int(now - 10 * 86400)]
    )

    // 5 Columns per project
    let colDefs: [(String, String, String, Int, Int, Int)] = [
        ("backlog", "Backlog", "#64748b", 0, 10, 0),
        ("todo", "Ready", "#3b82f6", 5, 20, 0),
        ("in_progress", "In Progress", "#f59e0b", 3, 30, 0),
        ("review", "In Review", "#8b5cf6", 3, 40, 0),
        ("done", "Done", "#10b981", 0, 50, 1)
    ]
    var colsByProj: [Int: [String: Int]] = [:]
    for pid in [sflId, apiId, mobId] {
        var map: [String: Int] = [:]
        for c in colDefs {
            let cid = try Db.insertGetId(
                "INSERT INTO columns (project_id, slug, name, color, wip_limit, position, is_done) VALUES (?, ?, ?, ?, ?, ?, ?)",
                [.int(Int64(pid)), .string(c.0), .string(c.1), .string(c.2), .int(Int64(c.3)), .int(Int64(c.4)), .int(Int64(c.5))]
            )
            map[c.0] = cid
        }
        colsByProj[pid] = map
    }

    // 5 Sprints
    let sp13 = try Db.insertGetId("INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)", [.int(Int64(sflId)), .string("Sprint 13 · Foundations"), .string("Ship auth, migrations, and dark theme"), .string(d(-21)), .string(d(-8)), .string("completed")])
    let sp14 = try Db.insertGetId("INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)", [.int(Int64(sflId)), .string("Sprint 14 · Drag-and-Drop v1"), .string("Zero-JS Kanban DnD, live WIP limits & attachment uploads"), .string(d(-7)), .string(d(6)), .string("active")])
    let sp15 = try Db.insertGetId("INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)", [.int(Int64(sflId)), .string("Sprint 15 · Enterprise Scale"), .string("S3 presigned uploads, OAuth SSO & custom workflows"), .string(d(7)), .string(d(20)), .string("planned")])
    let spApi = try Db.insertGetId("INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)", [.int(Int64(apiId)), .string("Edge Sprint 4 · Mercure Push"), .string("Sub-50ms realtime fan-out on Redis + Mercure"), .string(d(-5)), .string(d(8)), .string("active")])
    let spMob = try Db.insertGetId("INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)", [.int(Int64(mobId)), .string("Mobile Sprint 2 · Triage UI"), .string("Quick swipe actions & push digest"), .string(d(-4)), .string(d(9)), .string("active")])

    func checks(_ items: [(String, Bool)]) -> String {
        LynValue.array(items.map { .object([("text", .string($0.0)), ("done", .bool($0.1))]) }).toJSONString()
    }

    struct TSeed {
        let pid: Int; let col: String; let sp: Int?; let code: String; let title: String; let desc: String
        let prio: String; let type: String; let pts: Int; let assignee: Int?; let reporter: Int
        let due: String; let labels: String; let pos: Int; let checklist: String
    }
    let taskSeeds: [TSeed] = [
        // SFL (16)
        TSeed(pid: sflId, col: "backlog", sp: nil, code: "SFL-101", title: "Custom column color & WIP alert thresholds", desc: "Allow workspace leads to configure custom WIP alerts per column.", prio: "medium", type: "feature", pts: 5, assignee: nil, reporter: maya, due: d(10), labels: "ux,kanban", pos: 10, checklist: checks([("Color picker in column modal", true), ("Alert pulse when over WIP", false)])),
        TSeed(pid: sflId, col: "backlog", sp: sp15, code: "SFL-102", title: "SAML / OIDC workspace SSO provisioning", desc: "Auto-provision workspace members from enterprise identity providers.", prio: "high", type: "feature", pts: 8, assignee: nil, reporter: maya, due: d(14), labels: "auth,enterprise", pos: 20, checklist: checks([("OIDC discovery endpoint", true), ("Role mapping claims", false)])),
        TSeed(pid: sflId, col: "backlog", sp: nil, code: "SFL-103", title: "Keyboard shortcuts cheat sheet modal", desc: "Show '?' modal with board navigation and filter shortcuts.", prio: "low", type: "chore", pts: 2, assignee: nil, reporter: aisha, due: d(12), labels: "ux,a11y", pos: 30, checklist: "[]"),
        TSeed(pid: sflId, col: "todo", sp: sp14, code: "SFL-104", title: "Live attachment progress bar in task drawer", desc: "Stream upload progress 0-100% using Lyn call() 6th slot.", prio: "high", type: "feature", pts: 5, assignee: lucas, reporter: maya, due: d(2), labels: "uploads,frontend", pos: 10, checklist: checks([("Multipart endpoint", true),("LocalDisk storage", true),("Progress bar polish", false)])),
        TSeed(pid: sflId, col: "todo", sp: sp14, code: "SFL-105", title: "Fix duplicate history step on double-click filter", desc: "Debounce shallow SPA history writes when clicking active priority chip.", prio: "urgent", type: "bug", pts: 3, assignee: aisha, reporter: rafael, due: d(1), labels: "routing,bugfix", pos: 20, checklist: checks([("Reproduce in Chrome", true),("Use replace: true on same URL", false)])),
        TSeed(pid: sflId, col: "todo", sp: sp14, code: "SFL-106", title: "Scheduled overdue task digest via Mailer::queue()", desc: "Deliver weekday morning digest summarizing overdue sprint items.", prio: "medium", type: "chore", pts: 3, assignee: nil, reporter: maya, due: d(4), labels: "mail,cron", pos: 30, checklist: "[]"),
        TSeed(pid: sflId, col: "todo", sp: sp14, code: "SFL-107", title: "Audit trail filter by actor and action type", desc: "Allow filtering live activity events on Insights page.", prio: "low", type: "feature", pts: 3, assignee: rafael, reporter: jordan, due: d(5), labels: "analytics", pos: 40, checklist: "[]"),
        TSeed(pid: sflId, col: "in_progress", sp: sp14, code: "SFL-108", title: "Cross-column & vertical drag-and-drop reordering", desc: "Pure HTML5 DnD compiled from .lyns with atomic SQLite re-indexing.", prio: "urgent", type: "feature", pts: 8, assignee: lucas, reporter: maya, due: d(1), labels: "kanban,core", pos: 10, checklist: checks([("Cross-column drop", true),("Vertical beforeTaskId drop", true),("WIP warning banner", true),("Keyboard fallback buttons", false)])),
        TSeed(pid: sflId, col: "in_progress", sp: sp14, code: "SFL-109", title: "Prevent SQLite busy lock under concurrent drags", desc: "Use BEGIN IMMEDIATE transactions and busy_timeout=5000ms.", prio: "high", type: "bug", pts: 5, assignee: jordan, reporter: nadia, due: d(-1), labels: "database,perf", pos: 20, checklist: checks([("Enable WAL + busy_timeout", true),("Stress test 20 concurrent drops", false)])),
        TSeed(pid: sflId, col: "in_progress", sp: sp14, code: "SFL-110", title: "Dark mode token contrast audit (WCAG AA)", desc: "Verify all priority pills and muted labels meet 4.5:1 contrast.", prio: "medium", type: "chore", pts: 3, assignee: aisha, reporter: aisha, due: d(3), labels: "design,a11y", pos: 30, checklist: checks([("Audit light tokens", true),("Audit dark surface-3 borders", false)])),
        TSeed(pid: sflId, col: "review", sp: sp14, code: "SFL-111", title: "Sprint capacity auto-balancer background job", desc: "Assign unassigned tasks to lowest-utilization engineer via Queue.", prio: "high", type: "feature", pts: 5, assignee: jordan, reporter: maya, due: d(2), labels: "queue,planning", pos: 10, checklist: checks([("Greedy load balancer", true),("Live JobProgressBar updates", true)])),
        TSeed(pid: sflId, col: "review", sp: sp14, code: "SFL-112", title: "CSV export job with signed download link", desc: "Export project tasks to LocalDisk CSV and serve owner-scoped download.", prio: "medium", type: "feature", pts: 3, assignee: nadia, reporter: maya, due: d(3), labels: "export,storage", pos: 20, checklist: checks([("RFC 4180 CSV encoder", true),("Owner-scoped download check", true)])),
        TSeed(pid: sflId, col: "done", sp: sp14, code: "SFL-113", title: "Zero-JS reactive Page::title() & dark Page::head()", desc: "Sync document.title and dark CSS tokens reactively across SPA nav.", prio: "medium", type: "feature", pts: 3, assignee: aisha, reporter: maya, due: d(-2), labels: "core,ui", pos: 10, checklist: checks([("Dynamic title binding", true),("Theme-color meta update", true)])),
        TSeed(pid: sflId, col: "done", sp: sp14, code: "SFL-114", title: "Eliminate async/await from .lyns event handlers", desc: "Compile server RPC calls automatically without async keyword.", prio: "high", type: "spike", pts: 5, assignee: jordan, reporter: maya, due: d(-3), labels: "compiler", pos: 20, checklist: checks([("Auto-await RPC transpiler", true),("Reject explicit async in JSX", true)])),
        TSeed(pid: sflId, col: "done", sp: sp13, code: "SFL-115", title: "Subtask checklist & threaded comments", desc: "Interactive checklist toggles and live comments inside task drawer.", prio: "medium", type: "feature", pts: 5, assignee: lucas, reporter: aisha, due: d(-9), labels: "collaboration", pos: 30, checklist: checks([("Checklist JSON column", true),("Comments table & feed", true)])),
        TSeed(pid: sflId, col: "done", sp: sp13, code: "SFL-116", title: "End-to-end AppTester + BrowserSession suite", desc: "Cover SSR, RPC, auth gates, and hydrated browser clicks.", prio: "high", type: "chore", pts: 5, assignee: rafael, reporter: maya, due: d(-8), labels: "testing,ci", pos: 40, checklist: checks([("HTTP AppTester tests", true),("Headless DOM hydration test", true)])),
        // API (6)
        TSeed(pid: apiId, col: "backlog", sp: nil, code: "API-201", title: "Rate-limit burst headers (X-RateLimit-Remaining)", desc: "Expose remaining quota headers on all rate-limited endpoints.", prio: "medium", type: "feature", pts: 3, assignee: nil, reporter: jordan, due: d(8), labels: "api,security", pos: 10, checklist: "[]"),
        TSeed(pid: apiId, col: "todo", sp: spApi, code: "API-202", title: "Redis Pub/Sub transport soak test at 10k msg/s", desc: "Benchmark multi-node Live event fan-out latency.", prio: "high", type: "spike", pts: 5, assignee: nadia, reporter: jordan, due: d(3), labels: "redis,realtime", pos: 10, checklist: checks([("RESP2 client pool", true),("10k msg/s load test", false)])),
        TSeed(pid: apiId, col: "in_progress", sp: spApi, code: "API-203", title: "Mercure private topic JWT key rotation", desc: "Support dual-key rotation without dropping active SSE streams.", prio: "urgent", type: "feature", pts: 5, assignee: jordan, reporter: maya, due: d(1), labels: "mercure,security", pos: 10, checklist: checks([("HS256 signer", true),("Graceful overlap window", false)])),
        TSeed(pid: apiId, col: "review", sp: spApi, code: "API-204", title: "AWS SigV4 presigned PUT upload verification", desc: "Validate canonical headers and SHA256 payload hashing on R2/MinIO.", prio: "high", type: "feature", pts: 5, assignee: nadia, reporter: jordan, due: d(2), labels: "s3,storage", pos: 10, checklist: "[]"),
        TSeed(pid: apiId, col: "done", sp: spApi, code: "API-205", title: "Native SSE stream mode on /_lyn/live?stream=1", desc: "Keep-alive Server-Sent Events stream with ETag fallback.", prio: "medium", type: "feature", pts: 3, assignee: jordan, reporter: maya, due: d(-1), labels: "sse,realtime", pos: 10, checklist: "[]"),
        TSeed(pid: apiId, col: "done", sp: spApi, code: "API-206", title: "OAuth 2.0 PKCE S256 for GitHub & Google", desc: "Zero-dependency PKCE S256 flow with verified email enforcement.", prio: "high", type: "feature", pts: 5, assignee: lucas, reporter: maya, due: d(-2), labels: "oauth,auth", pos: 20, checklist: "[]"),
        // MOB (4)
        TSeed(pid: mobId, col: "todo", sp: spMob, code: "MOB-301", title: "Touch-friendly quick move buttons on mobile cards", desc: "Provide left/right quick column buttons on touch viewports.", prio: "high", type: "feature", pts: 3, assignee: aisha, reporter: maya, due: d(4), labels: "mobile,ux", pos: 10, checklist: "[]"),
        TSeed(pid: mobId, col: "in_progress", sp: spMob, code: "MOB-302", title: "Compact sprint burn widget for small viewports", desc: "Single-line completion bar for phones and tablets.", prio: "medium", type: "feature", pts: 3, assignee: aisha, reporter: aisha, due: d(2), labels: "responsive", pos: 10, checklist: "[]"),
        TSeed(pid: mobId, col: "review", sp: spMob, code: "MOB-303", title: "PWA manifest & theme-color sync", desc: "Keep mobile status bar synced with dark/light theme.", prio: "low", type: "chore", pts: 2, assignee: lucas, reporter: aisha, due: d(5), labels: "pwa", pos: 10, checklist: "[]"),
        TSeed(pid: mobId, col: "done", sp: spMob, code: "MOB-304", title: "Offline empty-state banner", desc: "Gracefully notify users when offline before retrying RPCs.", prio: "medium", type: "bug", pts: 2, assignee: rafael, reporter: aisha, due: d(-1), labels: "offline", pos: 10, checklist: "[]")
    ]

    var taskIdByCode: [String: Int] = [:]
    for t in taskSeeds {
        let colId = colsByProj[t.pid]?[t.col] ?? 1
        let tid = try Db.insertGetId(
            """
            INSERT INTO tasks (project_id, column_id, sprint_id, code, title, description, priority, type, story_points, assignee_id, reporter_id, due_date, labels, position, checklist_json, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .int(Int64(t.pid)), .int(Int64(colId)), t.sp.map { .int(Int64($0)) } ?? .null,
                .string(t.code), .string(t.title), .string(t.desc), .string(t.prio), .string(t.type),
                .int(Int64(t.pts)), t.assignee.map { .int(Int64($0)) } ?? .null, .int(Int64(t.reporter)),
                .string(t.due), .string(t.labels), .int(Int64(t.pos)), .string(t.checklist),
                .int(now - 4 * 86400), .int(now - 3600)
            ]
        )
        taskIdByCode[t.code] = tid
    }

    // 4 Seeded Comments
    if let t108 = taskIdByCode["SFL-108"] {
        _ = try Db.insertGetId("INSERT INTO task_comments (task_id, user_id, body, created_at) VALUES (?, ?, ?, ?)", [.int(Int64(t108)), .int(Int64(lucas)), .string("Cross-column and card-over-card drop targets are wired with atomic SQLite position re-indexing."), .int(now - 7200)])
        _ = try Db.insertGetId("INSERT INTO task_comments (task_id, user_id, body, created_at) VALUES (?, ?, ?, ?)", [.int(Int64(t108)), .int(Int64(maya)), .string("Tested WIP limit alert pulse — looks crisp in both light and dark modes!"), .int(now - 3600)])
    }
    if let t109 = taskIdByCode["SFL-109"] {
        _ = try Db.insertGetId("INSERT INTO task_comments (task_id, user_id, body, created_at) VALUES (?, ?, ?, ?)", [.int(Int64(t109)), .int(Int64(jordan)), .string("Switched moveTask to BEGIN IMMEDIATE so concurrent column drops serialize cleanly."), .int(now - 5400)])
    }
    if let t104 = taskIdByCode["SFL-104"] {
        _ = try Db.insertGetId("INSERT INTO task_comments (task_id, user_id, body, created_at) VALUES (?, ?, ?, ?)", [.int(Int64(t104)), .int(Int64(aisha)), .string("Upload box matches the drawer styling — ready to connect the 0-100% progress bar."), .int(now - 4200)])
    }

    // 4 Seeded Activities
    Board.logActivity(projectId: sflId, taskId: taskIdByCode["SFL-108"], actor: "Lucas Meyer", action: "moved_task", summary: "Moved SFL-108 to In Progress")
    Board.logActivity(projectId: sflId, taskId: taskIdByCode["SFL-111"], actor: "Jordan Cruz", action: "moved_task", summary: "Moved SFL-111 to In Review")
    Board.logActivity(projectId: sflId, taskId: taskIdByCode["SFL-114"], actor: "Jordan Cruz", action: "moved_task", summary: "Completed SFL-114 in Done")
    Board.logActivity(projectId: apiId, taskId: taskIdByCode["API-203"], actor: "Jordan Cruz", action: "created_task", summary: "Created API-203 in Edge Sprint 4")
}
