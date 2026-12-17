import Foundation

/// Full-stack SQLite-backed backend engine for `examples/kanban` (SprintFlow),
/// matching `phpeir/examples/kanban` 1:1 (schema, seeded data, BoardEngine, Auth, Gates,
/// Granular RBAC, Storage, Mailer, Queue jobs, Cron schedules, 31 RPCs, 5 REST endpoints, 13 Admin panels).
public enum KanbanDemo {
    private static let state = Locked<(dataDir: String, booted: Bool)>(("", false))

    public static func install(routes: RouteTable, projectDir: String) throws {
        let dataDir = Env.get("KANBAN_DATA_DIR") ?? (projectDir as NSString).appendingPathComponent("data")
        let storageDir = (dataDir as NSString).appendingPathComponent("storage")
        try FileManager.default.createDirectory(atPath: storageDir, withIntermediateDirectories: true)
        state.withLock { $0.dataDir = dataDir }

        let dbPath = (dataDir as NSString).appendingPathComponent("kanban.sqlite")
        _ = try Db.connect("sqlite:\(dbPath)")
        try migrateAndSeed()

        Storage.register("local", disk: try LocalDisk(root: storageDir, baseUrl: "/storage", signingKey: Env.get("APP_KEY") ?? "sprintflow-dev-signing-key"))
        Mailer.useLog(path: (dataDir as NSString).appendingPathComponent("mail.log"))
        try? Mailer.defaultFrom("digest@sprintflow.io", name: "SprintFlow Digest")

        configureAuthAndRbac()
        configureLiveAndQueueAndSchedule()

        routes.clear()
        routes.navigationMode = "spa"
        registerEndpointsAndAdmin(routes: routes)
        registerRpcs()
        registerPages(routes: routes)
    }

    // MARK: - Schema & Exact Seed Data

    private static func migrateAndSeed() throws {
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                email TEXT NOT NULL UNIQUE,
                password_hash TEXT NOT NULL,
                role TEXT NOT NULL DEFAULT 'member',
                title TEXT NOT NULL DEFAULT 'Engineer',
                avatar_color TEXT NOT NULL DEFAULT '#6366f1',
                capacity_pts INTEGER NOT NULL DEFAULT 20
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS projects (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                code TEXT NOT NULL UNIQUE,
                name TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                color TEXT NOT NULL DEFAULT '#6366f1',
                lead_id INTEGER NULL,
                next_seq INTEGER NOT NULL DEFAULT 101,
                created_at INTEGER NOT NULL
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS columns (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                project_id INTEGER NOT NULL,
                slug TEXT NOT NULL,
                name TEXT NOT NULL,
                color TEXT NOT NULL DEFAULT '#64748b',
                wip_limit INTEGER NOT NULL DEFAULT 0,
                position INTEGER NOT NULL DEFAULT 0,
                is_done INTEGER NOT NULL DEFAULT 0
            )
        """)
        try Db.execute("CREATE INDEX IF NOT EXISTS idx_columns_proj_pos ON columns (project_id, position)")
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS sprints (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                project_id INTEGER NOT NULL,
                name TEXT NOT NULL,
                goal TEXT NOT NULL DEFAULT '',
                start_date TEXT NOT NULL,
                end_date TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'planned'
            )
        """)
        try Db.execute("CREATE INDEX IF NOT EXISTS idx_sprints_proj_status ON sprints (project_id, status)")
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                project_id INTEGER NOT NULL,
                column_id INTEGER NOT NULL,
                sprint_id INTEGER NULL,
                code TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                priority TEXT NOT NULL DEFAULT 'medium',
                type TEXT NOT NULL DEFAULT 'feature',
                story_points INTEGER NOT NULL DEFAULT 3,
                assignee_id INTEGER NULL,
                reporter_id INTEGER NULL,
                due_date TEXT NULL,
                labels TEXT NOT NULL DEFAULT '',
                position INTEGER NOT NULL DEFAULT 0,
                checklist_json TEXT NOT NULL DEFAULT '[]',
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
            )
        """)
        try Db.execute("CREATE INDEX IF NOT EXISTS idx_tasks_col_pos ON tasks (project_id, column_id, position)")
        try Db.execute("CREATE INDEX IF NOT EXISTS idx_tasks_sprint ON tasks (sprint_id)")
        try Db.execute("CREATE INDEX IF NOT EXISTS idx_tasks_assignee ON tasks (assignee_id)")
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS task_comments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                task_id INTEGER NOT NULL,
                user_id INTEGER NOT NULL,
                body TEXT NOT NULL,
                created_at INTEGER NOT NULL
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS task_attachments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                task_id INTEGER NOT NULL,
                user_id INTEGER NOT NULL,
                file_name TEXT NOT NULL,
                storage_path TEXT NOT NULL,
                mime_type TEXT NOT NULL,
                size_bytes INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS activities (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                project_id INTEGER NOT NULL,
                task_id INTEGER NULL,
                actor_name TEXT NOT NULL,
                action TEXT NOT NULL,
                summary TEXT NOT NULL,
                created_at INTEGER NOT NULL
            )
        """)
        try Queue.ensureTables()
        try Permissions.ensureTables()

        let existing = (try? Db.table("users").count()) ?? 0
        guard existing == 0 else { return }

        let now = Int64(Date().timeIntervalSince1970)
        let pwHash = Auth.hash("demo1234")
        let d: (Int) -> String = { DemoBootstrap.dateAddingDays(days: $0) }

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
        logActivity(projectId: sflId, taskId: taskIdByCode["SFL-108"], actor: "Lucas Meyer", action: "moved_task", summary: "Moved SFL-108 to In Progress")
        logActivity(projectId: sflId, taskId: taskIdByCode["SFL-111"], actor: "Jordan Cruz", action: "moved_task", summary: "Moved SFL-111 to In Review")
        logActivity(projectId: sflId, taskId: taskIdByCode["SFL-114"], actor: "Jordan Cruz", action: "moved_task", summary: "Completed SFL-114 in Done")
        logActivity(projectId: apiId, taskId: taskIdByCode["API-203"], actor: "Jordan Cruz", action: "created_task", summary: "Created API-203 in Edge Sprint 4")
    }

    // MARK: - Auth, Gates & Granular RBAC

    private static func configureAuthAndRbac() {
        Auth.configure(
            table: "users",
            passwordColumn: "password_hash",
            identifierColumn: "email",
            loginRedirect: "/login",
            userLoader: { idOrEmail in
                (try? Db.query("SELECT * FROM users WHERE id = ? OR LOWER(email) = LOWER(?) LIMIT 1", [.string(idOrEmail), .string(idOrEmail)]))?.first
            },
            accountsLoader: { limit in
                ((try? Db.query("SELECT * FROM users ORDER BY id ASC LIMIT ?", [.int(Int64(limit))])) ?? []).map { Auth.stripPassword($0) }
            },
            sessionUserResolver: {
                if let signedOut = Session.get("kanban_signed_out")?.boolValue, signedOut { return nil }
                if let uid = Session.get("kanban_uid")?.intValue ?? Session.get("lyn_auth_id")?.intValue,
                   let row = (try? Db.query("SELECT * FROM users WHERE id = ?", [.int(Int64(uid))]))?.first {
                    return Auth.stripPassword(row)
                }
                if let adminRow = (try? Db.query("SELECT * FROM users WHERE role = 'admin' ORDER BY id ASC LIMIT 1"))?.first
                    ?? (try? Db.query("SELECT * FROM users ORDER BY id ASC LIMIT 1"))?.first {
                    return Auth.stripPassword(adminRow)
                }
                return nil
            }
        )

        Auth.defineGate("manage_board") { user, _ in
            let r = (user["role"]?.stringValue ?? "").lowercased()
            return r == "admin" || r == "lead"
        }
        Auth.defineGate("admin_workspace") { user, _ in
            (user["role"]?.stringValue ?? "").lowercased() == "admin"
        }

        // Seed Granular RBAC roles & groups matching phpeir/examples/kanban/bootstrap.php
        if Permissions.allRoles().isEmpty {
            let rAdmin = try? Permissions.createRole(name: "Administrator", slug: "admin", description: "Full workspace access", permissions: ["*"], isSystem: true)
            let rLead = try? Permissions.createRole(name: "Team Lead", slug: "lead", description: "Manage board columns, tasks, insights, and team", permissions: ["tasks.create", "tasks.edit", "tasks.delete", "board.manage_columns", "insights.view", "insights.export_csv", "insights.run_cron", "users.manage"])
            let rMember = try? Permissions.createRole(name: "Workspace Member", slug: "member", description: "Create and edit tasks, view insights", permissions: ["tasks.create", "tasks.edit", "insights.view", "insights.export_csv"])
            _ = try? Permissions.createRole(name: "Read-Only Viewer", slug: "viewer", description: "View insights only", permissions: ["insights.view"])

            let users = (try? Db.query("SELECT id, role FROM users ORDER BY id ASC")) ?? []
            let admins = users.filter { $0["role"]?.stringValue == "admin" }.compactMap { $0["id"]?.coercedString }
            let leads = users.filter { $0["role"]?.stringValue == "lead" }.compactMap { $0["id"]?.coercedString }
            let members = users.filter { $0["role"]?.stringValue == "member" }.compactMap { $0["id"]?.coercedString }
            if let rAdmin { _ = try? Permissions.createUserGroup(name: "Workspace Admins", slug: "workspace_admins", description: "Administrators", roleIds: [rAdmin.id], memberIds: admins) }
            if let rLead { _ = try? Permissions.createUserGroup(name: "Engineering Leads", slug: "engineering_leads", description: "Team Leads", roleIds: [rLead.id], memberIds: leads) }
            if let rMember { _ = try? Permissions.createUserGroup(name: "Product & QA Team", slug: "product_qa", description: "Members", roleIds: [rMember.id], memberIds: members) }
        }
        for key in ["tasks.create", "tasks.edit", "tasks.delete", "board.manage_columns", "insights.view", "insights.export_csv", "insights.run_cron", "users.manage"] {
            Permissions.define(key)
        }
    }

    private static func configureLiveAndQueueAndSchedule() {
        for ch in ["projects", "columns", "sprints", "tasks", "users", "task_comments", "task_attachments", "activities", "_lyn_job_progress"] {
            Live.channel(ch) { user, _ in user != nil || Auth.user() != nil }
        }
        Live.channel("job:{id}") { user, _ in user != nil || Auth.user() != nil }

        Queue.register("auto_balance_sprint") { payload, job in
            try runAutoBalanceJob(payload: payload, job: job)
        }
        Queue.register("export_project_csv") { payload, job in
            try runExportCsvJob(payload: payload, job: job)
        }

        if Schedule.list().isEmpty {
            Schedule.call("prune-live-events", expression: "0 * * * *", description: "Prune expired realtime live() cursor events") {
                Live.prune(olderThanSeconds: 3600)
            }.withoutOverlapping()

            Schedule.call("overdue-task-audit", expression: "30 8 * * 1-5", description: "Log weekday morning overdue-task audit") {
                let today = DemoBootstrap.formatDate(Date())
                let rows = (try? Db.query("SELECT COUNT(*) AS c FROM tasks t JOIN columns c ON c.id = t.column_id WHERE c.is_done = 0 AND t.due_date IS NOT NULL AND t.due_date <> '' AND t.due_date < ?", [.string(today)])) ?? []
                let overdue = rows.first?["c"]?.intValue ?? 0
                logActivity(projectId: 1, taskId: nil, actor: "Cron Scheduler", action: "cron_check", summary: "Scheduled overdue audit found \(overdue) task(s) past due date")
            }.withoutOverlapping()
        }
    }

    // MARK: - BoardEngine Core Operations

    public static func logActivity(projectId: Int, taskId: Int?, actor: String, action: String, summary: String) {
        let now = Int64(Date().timeIntervalSince1970)
        _ = try? Db.execute(
            "INSERT INTO activities (project_id, task_id, actor_name, action, summary, created_at) VALUES (?, ?, ?, ?, ?, ?)",
            [.int(Int64(projectId)), taskId.map { .int(Int64($0)) } ?? .null, .string(actor), .string(action), .string(summary), .int(now)]
        )
        Live.publish(channel: "activities")
    }

    public static func moveTask(taskId: Int, targetColumnId: Int, beforeTaskId: Int, actorName: String) throws -> [String: LynValue] {
        guard let task = try Db.query("SELECT * FROM tasks WHERE id = ?", [.int(Int64(taskId))]).first else {
            throw RpcError("Task not found", status: 404)
        }
        guard let targetCol = try Db.query("SELECT * FROM columns WHERE id = ?", [.int(Int64(targetColumnId))]).first else {
            throw RpcError("Target column not found", status: 404)
        }
        let projId = task["project_id"]?.intValue ?? 1
        let srcColId = task["column_id"]?.intValue ?? targetColumnId
        let code = task["code"]?.stringValue ?? "#\(taskId)"
        let colName = targetCol["name"]?.stringValue ?? "Column"
        let wipLimit = targetCol["wip_limit"]?.intValue ?? 0
        let now = Int64(Date().timeIntervalSince1970)

        var newCount = 0
        try Db.transaction(immediate: true) {
            let destRows = try Db.query("SELECT id FROM tasks WHERE column_id = ? AND id <> ? ORDER BY position ASC, id ASC", [.int(Int64(targetColumnId)), .int(Int64(taskId))])
            var ids = destRows.compactMap { $0["id"]?.intValue }
            if beforeTaskId > 0, let idx = ids.firstIndex(of: beforeTaskId) {
                ids.insert(taskId, at: idx)
            } else {
                ids.append(taskId)
            }
            newCount = ids.count
            for (idx, id) in ids.enumerated() {
                let pos = (idx + 1) * 10
                if id == taskId {
                    try Db.execute("UPDATE tasks SET column_id = ?, position = ?, updated_at = ? WHERE id = ?", [.int(Int64(targetColumnId)), .int(Int64(pos)), .int(now), .int(Int64(id))])
                } else {
                    try Db.execute("UPDATE tasks SET position = ? WHERE id = ?", [.int(Int64(pos)), .int(Int64(id))])
                }
            }
            if srcColId != targetColumnId {
                let srcRows = try Db.query("SELECT id FROM tasks WHERE column_id = ? ORDER BY position ASC, id ASC", [.int(Int64(srcColId))])
                for (idx, r) in srcRows.enumerated() {
                    if let sid = r["id"]?.intValue {
                        try Db.execute("UPDATE tasks SET position = ? WHERE id = ?", [.int(Int64((idx + 1) * 10)), .int(Int64(sid))])
                    }
                }
            }
        }
        let action = srcColId == targetColumnId ? "reordered_task" : "moved_task"
        let summary = srcColId == targetColumnId ? "Reordered \(code) inside \(colName)" : "Moved \(code) to \(colName)"
        logActivity(projectId: projId, taskId: taskId, actor: actorName, action: action, summary: summary)
        Live.publish(channel: "tasks")
        return [
            "moved": .bool(true),
            "wipExceeded": .bool(wipLimit > 0 && newCount > wipLimit),
            "wipLimit": .int(Int64(wipLimit)),
            "columnCount": .int(Int64(newCount)),
            "columnName": .string(colName)
        ]
    }

    private static func runAutoBalanceJob(payload: [String: LynValue], job: JobContext) throws {
        let projectId = payload["project_id"]?.intValue ?? 1
        let actor = payload["actor"]?.stringValue ?? "SprintFlow Worker"
        job.progress(10, message: "Analyzing team capacity and unassigned tasks...")

        let users = try Db.query("SELECT id, name, capacity_pts FROM users ORDER BY id ASC")
        var loadByUser: [Int: Int] = [:]
        var capByUser: [Int: Int] = [:]
        var nameByUser: [Int: String] = [:]
        for u in users {
            guard let uid = u["id"]?.intValue else { continue }
            loadByUser[uid] = 0
            capByUser[uid] = max(1, u["capacity_pts"]?.intValue ?? 20)
            nameByUser[uid] = u["name"]?.stringValue ?? "Member"
        }
        let assignedOpen = try Db.query("SELECT t.assignee_id, t.story_points FROM tasks t JOIN columns c ON c.id = t.column_id WHERE c.is_done = 0 AND t.assignee_id IS NOT NULL")
        for r in assignedOpen {
            if let uid = r["assignee_id"]?.intValue {
                loadByUser[uid, default: 0] += r["story_points"]?.intValue ?? 0
            }
        }
        let activeSprint = try Db.query("SELECT id FROM sprints WHERE project_id = ? AND status = 'active' LIMIT 1", [.int(Int64(projectId))]).first?["id"]?.intValue
        let unassigned = try Db.query("SELECT t.id, t.code, t.priority, t.story_points, t.sprint_id FROM tasks t JOIN columns c ON c.id = t.column_id WHERE t.project_id = ? AND c.is_done = 0 AND t.assignee_id IS NULL", [.int(Int64(projectId))])
        let rank: [String: Int] = ["urgent": 0, "high": 1, "medium": 2, "low": 3]
        let sorted = unassigned.sorted { (rank[$0["priority"]?.stringValue ?? "medium"] ?? 2) < (rank[$1["priority"]?.stringValue ?? "medium"] ?? 2) }

        var assignments: [String] = []
        let total = max(1, sorted.count)
        let now = Int64(Date().timeIntervalSince1970)
        for (i, t) in sorted.enumerated() {
            guard let tid = t["id"]?.intValue else { continue }
            let pts = t["story_points"]?.intValue ?? 3
            let code = t["code"]?.stringValue ?? "#\(tid)"
            let bestUid = loadByUser.keys.min { a, b in
                Double(loadByUser[a, default: 0] + pts) / Double(capByUser[a, default: 20])
                    < Double(loadByUser[b, default: 0] + pts) / Double(capByUser[b, default: 20])
            }
            if let uid = bestUid {
                let targetSp = t["sprint_id"]?.intValue ?? activeSprint
                try Db.execute("UPDATE tasks SET assignee_id = ?, sprint_id = ?, updated_at = ? WHERE id = ?", [.int(Int64(uid)), targetSp.map { .int(Int64($0)) } ?? .null, .int(now), .int(Int64(tid))])
                loadByUser[uid, default: 0] += pts
                assignments.append("\(code) -> \(nameByUser[uid] ?? "Member") (\(pts) pts)")
            }
            let pct = 15 + Int((Double(i + 1) / Double(total)) * 80.0)
            job.progress(min(95, pct), message: "Assigned \(code)...")
        }

        let summary = assignments.isEmpty
            ? "No unassigned open tasks found."
            : "Balanced \(assignments.count) unassigned task(s) across the team."
        logActivity(projectId: projectId, taskId: nil, actor: actor, action: "auto_balance", summary: summary)
        Live.publish(channel: "tasks")
        job.progress(100, message: summary, result: .object([
            "assigned": .int(Int64(assignments.count)),
            "projectId": .int(Int64(projectId)),
            "assignments": .array(assignments.map { .string($0) }),
            "summary": .string(summary)
        ]))
    }

    private static func runExportCsvJob(payload: [String: LynValue], job: JobContext) throws {
        let projectId = payload["project_id"]?.intValue ?? 1
        let actor = payload["actor"]?.stringValue ?? "SprintFlow Worker"
        job.progress(20, message: "Querying project tasks...")

        let proj = try Db.query("SELECT * FROM projects WHERE id = ?", [.int(Int64(projectId))]).first
        let code = proj?["code"]?.stringValue ?? "SFL"
        let rows = try Db.query("""
            SELECT t.code, t.title, c.name AS col_name, COALESCE(s.name, 'Backlog') AS sprint_name,
                   t.type, t.priority, t.story_points, COALESCE(u.name, 'Unassigned') AS assignee_name,
                   COALESCE(t.due_date, '') AS due_date, t.labels
            FROM tasks t
            LEFT JOIN columns c ON c.id = t.column_id
            LEFT JOIN sprints s ON s.id = t.sprint_id
            LEFT JOIN users u ON u.id = t.assignee_id
            WHERE t.project_id = ?
            ORDER BY c.position ASC, t.position ASC
        """, [.int(Int64(projectId))])

        job.progress(65, message: "Encoding \(rows.count) tasks to RFC 4180 CSV...")
        var csv = "Code,Title,Column,Sprint,Type,Priority,Points,Assignee,Due Date,Labels\n"
        for r in rows {
            let line = [
                r["code"]?.coercedString ?? "",
                r["title"]?.coercedString ?? "",
                r["col_name"]?.coercedString ?? "",
                r["sprint_name"]?.coercedString ?? "",
                r["type"]?.coercedString ?? "",
                r["priority"]?.coercedString ?? "",
                r["story_points"]?.coercedString ?? "0",
                r["assignee_name"]?.coercedString ?? "",
                r["due_date"]?.coercedString ?? "",
                r["labels"]?.coercedString ?? ""
            ].map(DemoBootstrap.csvEscape).joined(separator: ",")
            csv += line + "\n"
        }

        let relPath = "exports/project_\(code.lowercased())_job_\(job.id).csv"
        try Storage.disk("local").put(relPath, data: Data(csv.utf8))
        let downloadUrl = "/api/exports/\(job.id)/download"
        let summary = "Exported \(rows.count) task(s) for \(code) to CSV."
        logActivity(projectId: projectId, taskId: nil, actor: actor, action: "export_csv", summary: summary)
        job.progress(100, message: summary, result: .object([
            "projectCode": .string(code),
            "rows": .int(Int64(rows.count)),
            "storagePath": .string(relPath),
            "downloadUrl": .string(downloadUrl),
            "summary": .string(summary)
        ]))
    }

    // MARK: - Queries & Data Loaders

    public static func currentUser() -> [String: LynValue]? { Auth.user() }

    public static func requireUser() throws -> [String: LynValue] {
        guard let u = currentUser() else { throw RpcError("Please sign in first.", status: 401) }
        return u
    }

    public static func requireLead() throws -> [String: LynValue] {
        let u = try requireUser()
        guard Auth.can("manage_board", user: u) else { throw RpcError("Team Lead or Admin permission required.", status: 403) }
        return u
    }

    public static func demoUsers() -> [[String: LynValue]] {
        ((try? Db.query("SELECT * FROM users ORDER BY id ASC")) ?? []).map { Auth.stripPassword($0) }
    }

    public static func listProjects() -> [[String: LynValue]] {
        let projects = (try? Db.query("SELECT * FROM projects ORDER BY id ASC")) ?? []
        return projects.map { p in
            let pid = p["id"]?.intValue ?? 0
            let openCnt = (try? Db.query("SELECT COUNT(*) AS c FROM tasks t JOIN columns c ON c.id = t.column_id WHERE t.project_id = ? AND c.is_done = 0", [.int(Int64(pid))]).first?["c"]?.intValue) ?? 0
            let totalCnt = (try? Db.query("SELECT COUNT(*) AS c FROM tasks WHERE project_id = ?", [.int(Int64(pid))]).first?["c"]?.intValue) ?? 0
            var out = p
            out["open_count"] = .int(Int64(openCnt))
            out["total_count"] = .int(Int64(totalCnt))
            return out
        }
    }

    public static func loadKanbanBoard(projectCode: String = "SFL") -> [String: LynValue] {
        let allProjects = listProjects()
        let project = allProjects.first(where: { ($0["code"]?.stringValue ?? "").uppercased() == projectCode.uppercased() }) ?? allProjects.first ?? [:]
        let pid = project["id"]?.intValue ?? 1
        let today = DemoBootstrap.formatDate(Date())

        let rawCols = (try? Db.query("SELECT * FROM columns WHERE project_id = ? ORDER BY position ASC, id ASC", [.int(Int64(pid))])) ?? []
        let cols: [[String: LynValue]] = rawCols.enumerated().map { idx, c in
            var m = c
            m["is_done"] = .bool((c["is_done"]?.intValue ?? 0) != 0)
            m["prev_col_id"] = idx > 0 ? (rawCols[idx - 1]["id"] ?? .int(0)) : .int(0)
            m["next_col_id"] = idx + 1 < rawCols.count ? (rawCols[idx + 1]["id"] ?? .int(0)) : .int(0)
            return m
        }
        let doneColIds = Set(cols.filter { $0["is_done"]?.boolValue == true }.compactMap { $0["id"]?.intValue })

        let sprints = (try? Db.query("SELECT * FROM sprints WHERE project_id = ? ORDER BY CASE status WHEN 'active' THEN 0 WHEN 'planned' THEN 1 ELSE 2 END, id DESC", [.int(Int64(pid))])) ?? []
        let activeSprintId = sprints.first(where: { $0["status"]?.stringValue == "active" })?["id"]?.intValue ?? 0
        let users = demoUsers()
        var userById: [Int: [String: LynValue]] = [:]
        for u in users { if let id = u["id"]?.intValue { userById[id] = u } }

        let commentCountsRows = (try? Db.query("SELECT task_id, COUNT(*) AS c FROM task_comments GROUP BY task_id")) ?? []
        var commentCounts: [Int: Int] = [:]
        for r in commentCountsRows { if let tid = r["task_id"]?.intValue { commentCounts[tid] = r["c"]?.intValue ?? 0 } }

        let attCountsRows = (try? Db.query("SELECT task_id, COUNT(*) AS c FROM task_attachments GROUP BY task_id")) ?? []
        var attCounts: [Int: Int] = [:]
        for r in attCountsRows { if let tid = r["task_id"]?.intValue { attCounts[tid] = r["c"]?.intValue ?? 0 } }

        let rawTasks = (try? Db.query("SELECT * FROM tasks WHERE project_id = ? ORDER BY position ASC, id ASC", [.int(Int64(pid))])) ?? []
        let tasks: [LynValue] = rawTasks.map { t in
            var m = t
            let tid = t["id"]?.intValue ?? 0
            let colId = t["column_id"]?.intValue ?? 0
            let aid = t["assignee_id"]?.intValue ?? 0
            let u = aid > 0 ? userById[aid] : nil
            let uName = u?["name"]?.stringValue ?? ""
            let due = t["due_date"]?.stringValue ?? ""
            let isOverdue = !due.isEmpty && due < today && !doneColIds.contains(colId)
            let labelsCsv = t["labels"]?.stringValue ?? ""
            let labelsArr = labelsCsv.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let checklistVal = (try? LynValue.parseJSON(t["checklist_json"]?.stringValue ?? "[]")) ?? .array([])
            let checks = checklistVal.arrayValue ?? []
            let checkDone = checks.filter { $0["done"]?.boolValue == true }.count

            m["assignee_name"] = .string(uName)
            m["assignee_initials"] = .string(uName.isEmpty ? "" : DemoBootstrap.initials(uName))
            m["assignee_color"] = .string(u?["avatar_color"]?.stringValue ?? "#64748b")
            m["is_overdue"] = .bool(isOverdue)
            m["labels_csv"] = .string(labelsCsv)
            m["labels"] = .array(labelsArr.map { .string($0) })
            m["checklist"] = checklistVal
            m["check_total"] = .int(Int64(checks.count))
            m["check_done"] = .int(Int64(checkDone))
            m["comments_count"] = .int(Int64(commentCounts[tid] ?? 0))
            m["attachments_count"] = .int(Int64(attCounts[tid] ?? 0))
            return .object(m)
        }

        return [
            "project": .object(project),
            "projects": .array(allProjects.map { .object($0) }),
            "columns": .array(cols.map { .object($0) }),
            "sprints": .array(sprints.map { .object($0) }),
            "activeSprintId": .int(Int64(activeSprintId)),
            "tasks": .array(tasks),
            "users": .array(users.map { .object($0) })
        ]
    }

    public static func projectMetricsData(projectCode: String = "SFL") -> [String: LynValue]? {
        let board = loadKanbanBoard(projectCode: projectCode)
        guard let proj = board["project"]?.dictionaryValue, !proj.isEmpty else { return nil }
        let cols = board["columns"]?.arrayValue ?? []
        let tasks = board["tasks"]?.arrayValue ?? []
        var doneColIds = Set<Int>()
        for c in cols where c["is_done"]?.boolValue == true {
            if let id = c["id"]?.intValue { doneColIds.insert(id) }
        }
        var totalPts = 0, donePts = 0, doneTasks = 0, overdue = 0, unassigned = 0
        var countByCol: [Int: Int] = [:]
        for t in tasks {
            let cid = t["column_id"]?.intValue ?? 0
            let pts = t["story_points"]?.intValue ?? 0
            countByCol[cid, default: 0] += 1
            totalPts += pts
            if doneColIds.contains(cid) {
                doneTasks += 1; donePts += pts
            } else {
                if (t["assignee_id"]?.intValue ?? 0) == 0 { unassigned += 1 }
                if t["is_overdue"]?.boolValue == true { overdue += 1 }
            }
        }
        var wipAlerts = 0
        let colSummary: [LynValue] = cols.map { c in
            let cid = c["id"]?.intValue ?? 0
            let cnt = countByCol[cid] ?? 0
            let wip = c["wip_limit"]?.intValue ?? 0
            let exceeded = wip > 0 && cnt > wip
            if exceeded { wipAlerts += 1 }
            return .object([
                ("id", .int(Int64(cid))),
                ("name", c["name"] ?? .string("")),
                ("color", c["color"] ?? .string("#64748b")),
                ("count", .int(Int64(cnt))),
                ("wipLimit", .int(Int64(wip))),
                ("exceeded", .bool(exceeded))
            ])
        }
        let pct = totalPts > 0 ? Int((Double(donePts) / Double(totalPts) * 100.0).rounded()) : 0
        return [
            "projectCode": proj["code"] ?? .string(projectCode),
            "projectName": proj["name"] ?? .string(""),
            "totalTasks": .int(Int64(tasks.count)),
            "openTasks": .int(Int64(tasks.count - doneTasks)),
            "doneTasks": .int(Int64(doneTasks)),
            "totalPoints": .int(Int64(totalPts)),
            "donePoints": .int(Int64(donePts)),
            "completionPct": .int(Int64(pct)),
            "overdueTasks": .int(Int64(overdue)),
            "unassignedTasks": .int(Int64(unassigned)),
            "wipAlerts": .int(Int64(wipAlerts)),
            "columns": .array(colSummary)
        ]
    }

    public static func getTaskDetail(taskId: Int) throws -> [String: LynValue] {
        guard let t = try Db.query("SELECT * FROM tasks WHERE id = ?", [.int(Int64(taskId))]).first else {
            throw RpcError("Task not found", status: 404)
        }
        var out = t
        out["checklist"] = (try? LynValue.parseJSON(t["checklist_json"]?.stringValue ?? "[]")) ?? .array([])
        let comments = (try? Db.query("""
            SELECT c.id, u.name AS author, u.avatar_color, c.body, c.created_at
            FROM task_comments c LEFT JOIN users u ON u.id = c.user_id
            WHERE c.task_id = ? ORDER BY c.created_at ASC
        """, [.int(Int64(taskId))])) ?? []
        out["comments"] = .array(comments.map { r in
            .object([
                ("id", r["id"] ?? .int(0)),
                ("author", r["author"] ?? .string("Member")),
                ("avatar_color", r["avatar_color"] ?? .string("#6366f1")),
                ("body", r["body"] ?? .string("")),
                ("at", .string(DemoBootstrap.formatShortDateTime(r["created_at"]?.int64Value ?? 0)))
            ])
        })
        let atts = (try? Db.query("SELECT * FROM task_attachments WHERE task_id = ? ORDER BY created_at DESC", [.int(Int64(taskId))])) ?? []
        out["attachments"] = .array(atts.map { r in
            let aid = r["id"]?.intValue ?? 0
            let sz = r["size_bytes"]?.intValue ?? 0
            let kb = max(1, (sz + 512) / 1024)
            return .object([
                ("id", .int(Int64(aid))),
                ("file_name", r["file_name"] ?? .string("")),
                ("mime_type", r["mime_type"] ?? .string("")),
                ("size_kb", .int(Int64(kb))),
                ("download_url", .string("/api/attachments/\(aid)/download"))
            ])
        })
        return out
    }

    public static func loadSprintsOverview(projectCode: String = "SFL") -> [String: LynValue] {
        let board = loadKanbanBoard(projectCode: projectCode)
        let cols = board["columns"]?.arrayValue ?? []
        var colMap: [Int: [String: LynValue]] = [:]
        for c in cols { if let id = c["id"]?.intValue, let d = c.dictionaryValue { colMap[id] = d } }
        let allTasks = board["tasks"]?.arrayValue ?? []
        let rawSprints = board["sprints"]?.arrayValue ?? []

        func enrichTask(_ t: LynValue) -> LynValue {
            var m = t.dictionaryValue ?? [:]
            let cid = m["column_id"]?.intValue ?? 0
            m["col_name"] = colMap[cid]?["name"] ?? .string("")
            m["is_done"] = colMap[cid]?["is_done"] ?? .bool(false)
            return .object(m)
        }

        let sprints: [LynValue] = rawSprints.map { sp in
            var m = sp.dictionaryValue ?? [:]
            let sid = m["id"]?.intValue ?? 0
            let spTasks = allTasks.filter { $0["sprint_id"]?.intValue == sid }.map(enrichTask)
            let totalPts = spTasks.reduce(0) { $0 + ($1["story_points"]?.intValue ?? 0) }
            let donePts = spTasks.filter { $0["is_done"]?.boolValue == true }.reduce(0) { $0 + ($1["story_points"]?.intValue ?? 0) }
            let pct = totalPts > 0 ? Int((Double(donePts) / Double(totalPts) * 100.0).rounded()) : 0
            m["tasks"] = .array(spTasks)
            m["total_pts"] = .int(Int64(totalPts))
            m["done_pts"] = .int(Int64(donePts))
            m["pct"] = .int(Int64(pct))
            return .object(m)
        }
        let backlog = allTasks.filter { ($0["sprint_id"]?.intValue ?? 0) == 0 }.map(enrichTask)
        return [
            "project": board["project"] ?? .object([:]),
            "projects": board["projects"] ?? .array([]),
            "sprints": .array(sprints),
            "backlog": .array(backlog),
            "activeSprintId": board["activeSprintId"] ?? .int(0)
        ]
    }

    public static func loadTeamWorkload() -> [String: LynValue] {
        let users = demoUsers()
        let tasks = (try? Db.query("SELECT t.*, c.is_done FROM tasks t LEFT JOIN columns c ON c.id = t.column_id")) ?? []
        var unassignedCount = 0
        var unassignedPts = 0
        for t in tasks where (t["is_done"]?.intValue ?? 0) == 0 && (t["assignee_id"]?.intValue ?? 0) == 0 {
            unassignedCount += 1
            unassignedPts += t["story_points"]?.intValue ?? 0
        }
        let members: [LynValue] = users.map { u in
            let uid = u["id"]?.intValue ?? 0
            let cap = max(1, u["capacity_pts"]?.intValue ?? 20)
            var openTasks = 0, openPts = 0, donePts = 0, urgent = 0, bugs = 0
            for t in tasks where t["assignee_id"]?.intValue == uid {
                let pts = t["story_points"]?.intValue ?? 0
                if (t["is_done"]?.intValue ?? 0) != 0 {
                    donePts += pts
                } else {
                    openTasks += 1; openPts += pts
                    if t["priority"]?.stringValue == "urgent" { urgent += 1 }
                    if t["type"]?.stringValue == "bug" { bugs += 1 }
                }
            }
            let pct = Int((Double(openPts) / Double(cap) * 100.0).rounded())
            let status = pct > 100 ? "overloaded" : (pct >= 75 ? "optimal" : "available")
            var m = u
            m["open_tasks"] = .int(Int64(openTasks))
            m["open_pts"] = .int(Int64(openPts))
            m["done_pts"] = .int(Int64(donePts))
            m["urgent"] = .int(Int64(urgent))
            m["bugs"] = .int(Int64(bugs))
            m["utilization_pct"] = .int(Int64(pct))
            m["status"] = .string(status)
            return .object(m)
        }
        let logPath = (state.current.dataDir as NSString).appendingPathComponent("mail.log")
        let logText = (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? ""
        let blocks = logText.components(separatedBy: "---- MAIL ----").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return [
            "members": .array(members),
            "unassignedCount": .int(Int64(unassignedCount)),
            "unassignedPts": .int(Int64(unassignedPts)),
            "sentDigestsCount": .int(Int64(blocks.count)),
            "lastDigest": .string(blocks.last ?? "No sprint workload digests queued yet. Click \"Queue Digest Email\" above to send one.")
        ]
    }

    public static func myRecentJobs(limit: Int = 8) -> [LynValue] {
        guard let u = currentUser() else { return [] }
        let rows = (try? Db.query("SELECT * FROM _lyn_job_progress ORDER BY updated_at DESC LIMIT ?", [.int(Int64(limit * 4))])) ?? []
        var out: [LynValue] = []
        for r in rows {
            let jid = r["job_id"]?.coercedString ?? ""
            if Queue.isOwner(jobId: jid, user: u) || (r["owner"]?.stringValue ?? "").isEmpty {
                var m = r
                if let resStr = r["result"]?.stringValue, let parsed = try? LynValue.parseJSON(resStr) {
                    m["result"] = parsed
                }
                out.append(.object(m))
                if out.count >= limit { break }
            }
        }
        return out
    }

    public static func ownsJob(_ jobId: Int) -> Bool {
        guard let u = currentUser() else { return false }
        if Queue.isOwner(jobId: String(jobId), user: u) { return true }
        if let row = (try? Db.query("SELECT owner FROM _lyn_job_progress WHERE job_id = ?", [.int(Int64(jobId))]))?.first {
            let owner = row["owner"]?.stringValue ?? ""
            return owner.isEmpty || owner == u["id"]?.coercedString
        }
        return false
    }

    public static func loadInsights(projectCode: String = "SFL") -> [String: LynValue] {
        let board = loadKanbanBoard(projectCode: projectCode)
        let proj = board["project"]?.dictionaryValue ?? [:]
        let pid = proj["id"]?.intValue ?? 1
        let tasks = board["tasks"]?.arrayValue ?? []
        var prios: [String: Int] = ["urgent": 0, "high": 0, "medium": 0, "low": 0]
        var types: [String: Int] = ["feature": 0, "bug": 0, "chore": 0, "spike": 0]
        for t in tasks {
            let p = t["priority"]?.stringValue ?? "medium"
            let ty = t["type"]?.stringValue ?? "feature"
            prios[p, default: 0] += 1
            types[ty, default: 0] += 1
        }
        let acts = (try? Db.query("SELECT * FROM activities WHERE project_id = ? ORDER BY created_at DESC, id DESC LIMIT 20", [.int(Int64(pid))])) ?? []
        let actList: [LynValue] = acts.map { a in
            .object([
                ("id", a["id"] ?? .int(0)),
                ("actor", a["actor_name"] ?? .string("")),
                ("action", a["action"] ?? .string("")),
                ("summary", a["summary"] ?? .string("")),
                ("at", .string(DemoBootstrap.formatShortDateTime(a["created_at"]?.int64Value ?? 0)))
            ])
        }
        let scheds: [LynValue] = Schedule.list().map { s in
            .object([
                ("name", .string(s.name)),
                ("expression", .string(s.cron.expression)),
                ("description", .string(s.description)),
                ("nextRun", .string(DemoBootstrap.formatDateTime(Int64(Date().timeIntervalSince1970 + 3600))))
            ])
        }
        var pObj = OrderedMap()
        for k in ["urgent", "high", "medium", "low"] { pObj[k] = .int(Int64(prios[k] ?? 0)) }
        var tObj = OrderedMap()
        for k in ["feature", "bug", "chore", "spike"] { tObj[k] = .int(Int64(types[k] ?? 0)) }
        return [
            "project": .object(proj),
            "projects": board["projects"] ?? .array([]),
            "totalTasks": .int(Int64(tasks.count)),
            "priorities": .object(pObj),
            "types": .object(tObj),
            "activities": .array(actList),
            "recentJobs": .array(myRecentJobs(limit: 8)),
            "scheduledTasks": .array(scheds)
        ]
    }

    // MARK: - Register All 31 RPCs

    private static func registerRpcs() {
        ServerRegistry.register("current_user", sourceFile: "ui/actions/kanban_actions.lyns") { _ in
            currentUser().map { .object($0) } ?? .null
        }
        ServerRegistry.register("demo_users", sourceFile: "ui/actions/kanban_actions.lyns") { _ in
            .array(demoUsers().map { .object($0) })
        }
        ServerRegistry.register("list_projects", sourceFile: "ui/actions/kanban_actions.lyns") { _ in
            .array(listProjects().map { .object($0) })
        }
        ServerRegistry.register("switch_user", params: [RpcParamSpec("userId", type: .int)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let uid = args.first?.intValue ?? 1
            guard let row = try Db.query("SELECT * FROM users WHERE id = ?", [.int(Int64(uid))]).first else {
                throw RpcError("User not found", status: 404)
            }
            Session.forget(Auth.sessionUserKey)
            Session.forget(Auth.impersonateKey)
            Session.put("kanban_uid", .int(Int64(uid)))
            Session.put("lyn_auth_id", .int(Int64(uid)))
            Session.put("kanban_signed_out", .bool(false))
            return .object(Auth.stripPassword(row))
        }
        ServerRegistry.register("sign_in_user", params: [RpcParamSpec("email", type: .string), RpcParamSpec("password", type: .string)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let email = (args.first?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let password = args.count > 1 ? (args[1].stringValue ?? "") : ""
            _ = try validate(["email": .string(email), "password": .string(password)], ["email": "required|email", "password": "required|min:4"])
            guard let row = try Db.query("SELECT * FROM users WHERE LOWER(email) = LOWER(?)", [.string(email)]).first,
                  Auth.verify(password, against: row["password_hash"]?.stringValue ?? ""),
                  let uid = row["id"]?.intValue
            else {
                throw RpcError("Invalid email or password.", status: 401)
            }
            Session.forget(Auth.sessionUserKey)
            Session.forget(Auth.impersonateKey)
            Session.put("kanban_uid", .int(Int64(uid)))
            Session.put("lyn_auth_id", .int(Int64(uid)))
            Session.put("kanban_signed_out", .bool(false))
            return .object(Auth.stripPassword(row))
        }
        ServerRegistry.register("sign_out_user", sourceFile: "ui/actions/kanban_actions.lyns") { _ in
            Session.forget(Auth.sessionUserKey)
            Session.forget(Auth.impersonateKey)
            Session.forget("kanban_uid")
            Session.forget("lyn_auth_id")
            Session.put("kanban_signed_out", .bool(true))
            return .bool(true)
        }
        ServerRegistry.register("load_kanban_board", params: [RpcParamSpec("projectCode", type: .string, optional: true, defaultValue: .string("SFL"))], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            .object(loadKanbanBoard(projectCode: args.first?.stringValue ?? "SFL"))
        }
        ServerRegistry.register("move_kanban_task", params: [
            RpcParamSpec("taskId", type: .int),
            RpcParamSpec("targetColumnId", type: .int),
            RpcParamSpec("beforeTaskId", type: .int, optional: true, defaultValue: .int(0))
        ], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireUser()
            let tid = args[0].intValue ?? 0
            let cid = args[1].intValue ?? 0
            let before = args.count > 2 ? (args[2].intValue ?? 0) : 0
            return .object(try moveTask(taskId: tid, targetColumnId: cid, beforeTaskId: before, actorName: u["name"]?.stringValue ?? "Member"))
        }
        ServerRegistry.register("quick_create_task", params: [
            RpcParamSpec("projectId", type: .int),
            RpcParamSpec("columnId", type: .int),
            RpcParamSpec("title", type: .string),
            RpcParamSpec("sprintId", type: .int, optional: true, defaultValue: .int(0))
        ], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireUser()
            let pid = args[0].intValue ?? 1
            let cid = args[1].intValue ?? 1
            let title = (args[2].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let spId = args.count > 3 ? (args[3].intValue ?? 0) : 0
            _ = try validate(["title": .string(title)], ["title": "required|min:2|max:180"])

            var createdId = 0
            var createdCode = ""
            let now = Int64(Date().timeIntervalSince1970)
            try Db.transaction(immediate: true) {
                guard let proj = try Db.query("SELECT code, next_seq FROM projects WHERE id = ?", [.int(Int64(pid))]).first else {
                    throw RpcError("Project not found", status: 404)
                }
                let seq = proj["next_seq"]?.intValue ?? 101
                let pCode = proj["code"]?.stringValue ?? "SFL"
                createdCode = "\(pCode)-\(seq)"
                try Db.execute("UPDATE projects SET next_seq = ? WHERE id = ?", [.int(Int64(seq + 1)), .int(Int64(pid))])
                let maxPos = (try Db.query("SELECT COALESCE(MAX(position), 0) AS mp FROM tasks WHERE column_id = ?", [.int(Int64(cid))]).first?["mp"]?.intValue) ?? 0
                createdId = try Db.insertGetId(
                    "INSERT INTO tasks (project_id, column_id, sprint_id, code, title, priority, type, story_points, reporter_id, position, checklist_json, created_at, updated_at) VALUES (?, ?, ?, ?, ?, 'medium', 'feature', 3, ?, ?, '[]', ?, ?)",
                    [.int(Int64(pid)), .int(Int64(cid)), spId > 0 ? .int(Int64(spId)) : .null, .string(createdCode), .string(title), u["id"] ?? .null, .int(Int64(maxPos + 10)), .int(now), .int(now)]
                )
            }
            logActivity(projectId: pid, taskId: createdId, actor: u["name"]?.stringValue ?? "Member", action: "created_task", summary: "Created \(createdCode): \(title)")
            Live.publish(channel: "tasks")
            return .object(["id": .int(Int64(createdId)), "code": .string(createdCode)])
        }
        ServerRegistry.register("get_task_detail", params: [RpcParamSpec("taskId", type: .int)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            .object(try getTaskDetail(taskId: args.first?.intValue ?? 0))
        }
        ServerRegistry.register("save_task_detail", params: [
            RpcParamSpec("taskId", type: .int), RpcParamSpec("title", type: .string), RpcParamSpec("description", type: .string),
            RpcParamSpec("columnId", type: .int), RpcParamSpec("sprintId", type: .int), RpcParamSpec("priority", type: .string),
            RpcParamSpec("type", type: .string), RpcParamSpec("storyPoints", type: .int), RpcParamSpec("assigneeId", type: .int),
            RpcParamSpec("dueDate", type: .string), RpcParamSpec("labels", type: .string)
        ], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireUser()
            let tid = args[0].intValue ?? 0
            let title = (args[1].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = args[2].stringValue ?? ""
            let cid = args[3].intValue ?? 0
            let sid = args[4].intValue ?? 0
            let prio = args[5].stringValue ?? "medium"
            let type = args[6].stringValue ?? "feature"
            let pts = max(0, min(40, args[7].intValue ?? 3))
            let aid = args[8].intValue ?? 0
            let due = (args[9].stringValue ?? "").trimmingCharacters(in: .whitespaces)
            let labels = (args[10].stringValue ?? "").trimmingCharacters(in: .whitespaces)
            _ = try validate(["title": .string(title)], ["title": "required|min:2|max:180"])
            guard let existing = try Db.query("SELECT project_id, code FROM tasks WHERE id = ?", [.int(Int64(tid))]).first else {
                throw RpcError("Task not found", status: 404)
            }
            let now = Int64(Date().timeIntervalSince1970)
            try Db.execute(
                "UPDATE tasks SET title=?, description=?, column_id=?, sprint_id=?, priority=?, type=?, story_points=?, assignee_id=?, due_date=?, labels=?, updated_at=? WHERE id=?",
                [.string(title), .string(desc), .int(Int64(cid)), sid > 0 ? .int(Int64(sid)) : .null, .string(prio), .string(type), .int(Int64(pts)), aid > 0 ? .int(Int64(aid)) : .null, due.isEmpty ? .null : .string(due), .string(labels), .int(now), .int(Int64(tid))]
            )
            logActivity(projectId: existing["project_id"]?.intValue ?? 1, taskId: tid, actor: u["name"]?.stringValue ?? "Member", action: "updated_task", summary: "Updated \(existing["code"]?.stringValue ?? "")")
            Live.publish(channel: "tasks")
            return .bool(true)
        }
        ServerRegistry.register("delete_kanban_task", params: [RpcParamSpec("taskId", type: .int)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireLead()
            let tid = args.first?.intValue ?? 0
            guard let existing = try Db.query("SELECT project_id, code FROM tasks WHERE id = ?", [.int(Int64(tid))]).first else {
                throw RpcError("Task not found", status: 404)
            }
            try Db.transaction(immediate: true) {
                try Db.execute("DELETE FROM task_comments WHERE task_id = ?", [.int(Int64(tid))])
                try Db.execute("DELETE FROM task_attachments WHERE task_id = ?", [.int(Int64(tid))])
                try Db.execute("DELETE FROM tasks WHERE id = ?", [.int(Int64(tid))])
            }
            logActivity(projectId: existing["project_id"]?.intValue ?? 1, taskId: nil, actor: u["name"]?.stringValue ?? "Lead", action: "deleted_task", summary: "Deleted \(existing["code"]?.stringValue ?? "")")
            Live.publish(channel: "tasks")
            return .bool(true)
        }
        ServerRegistry.register("add_checklist_item", params: [RpcParamSpec("taskId", type: .int), RpcParamSpec("text", type: .string)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireUser()
            let tid = args[0].intValue ?? 0
            let text = (args[1].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw RpcError("Checklist item text is required", status: 422) }
            guard let row = try Db.query("SELECT project_id, code, checklist_json FROM tasks WHERE id = ?", [.int(Int64(tid))]).first else {
                throw RpcError("Task not found", status: 404)
            }
            var items = ((try? LynValue.parseJSON(row["checklist_json"]?.stringValue ?? "[]"))?.arrayValue) ?? []
            items.append(.object([("text", .string(text)), ("done", .bool(false))]))
            let encoded = LynValue.array(items).toJSONString()
            try Db.execute("UPDATE tasks SET checklist_json = ?, updated_at = ? WHERE id = ?", [.string(encoded), .int(Int64(Date().timeIntervalSince1970)), .int(Int64(tid))])
            logActivity(projectId: row["project_id"]?.intValue ?? 1, taskId: tid, actor: u["name"]?.stringValue ?? "Member", action: "checklist", summary: "Added subtask on \(row["code"]?.stringValue ?? "")")
            Live.publish(channel: "tasks")
            return .array(items)
        }
        ServerRegistry.register("toggle_checklist_item", params: [RpcParamSpec("taskId", type: .int), RpcParamSpec("index", type: .int)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            _ = try requireUser()
            let tid = args[0].intValue ?? 0
            let idx = args[1].intValue ?? -1
            guard let row = try Db.query("SELECT checklist_json FROM tasks WHERE id = ?", [.int(Int64(tid))]).first else {
                throw RpcError("Task not found", status: 404)
            }
            var items = ((try? LynValue.parseJSON(row["checklist_json"]?.stringValue ?? "[]"))?.arrayValue) ?? []
            if idx >= 0 && idx < items.count, var obj = items[idx].dictionaryValue {
                obj["done"] = .bool(!(obj["done"]?.boolValue ?? false))
                items[idx] = .object(obj)
            }
            try Db.execute("UPDATE tasks SET checklist_json = ?, updated_at = ? WHERE id = ?", [.string(LynValue.array(items).toJSONString()), .int(Int64(Date().timeIntervalSince1970)), .int(Int64(tid))])
            Live.publish(channel: "tasks")
            return .array(items)
        }
        ServerRegistry.register("add_task_comment", params: [RpcParamSpec("taskId", type: .int), RpcParamSpec("body", type: .string)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireUser()
            let tid = args[0].intValue ?? 0
            let body = (args[1].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try validate(["body": .string(body)], ["body": "required|min:1|max:1000"])
            guard let row = try Db.query("SELECT project_id, code FROM tasks WHERE id = ?", [.int(Int64(tid))]).first else {
                throw RpcError("Task not found", status: 404)
            }
            let now = Int64(Date().timeIntervalSince1970)
            _ = try Db.insertGetId("INSERT INTO task_comments (task_id, user_id, body, created_at) VALUES (?, ?, ?, ?)", [.int(Int64(tid)), u["id"] ?? .int(1), .string(body), .int(now)])
            logActivity(projectId: row["project_id"]?.intValue ?? 1, taskId: tid, actor: u["name"]?.stringValue ?? "Member", action: "commented", summary: "Commented on \(row["code"]?.stringValue ?? "")")
            Live.publish(channel: "task_comments")
            return try getTaskDetail(taskId: tid)["comments"] ?? .array([])
        }
        ServerRegistry.register("save_board_column", params: [
            RpcParamSpec("projectId", type: .int), RpcParamSpec("columnId", type: .int),
            RpcParamSpec("name", type: .string), RpcParamSpec("color", type: .string), RpcParamSpec("wipLimit", type: .int)
        ], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireLead()
            let pid = args[0].intValue ?? 1
            let cid = args[1].intValue ?? 0
            let name = (args[2].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let color = args[3].stringValue ?? "#64748b"
            let wip = max(0, min(50, args[4].intValue ?? 0))
            _ = try validate(["name": .string(name)], ["name": "required|min:2|max:40"])
            if cid > 0 {
                try Db.execute("UPDATE columns SET name=?, color=?, wip_limit=? WHERE id=? AND project_id=?", [.string(name), .string(color), .int(Int64(wip)), .int(Int64(cid)), .int(Int64(pid))])
                logActivity(projectId: pid, taskId: nil, actor: u["name"]?.stringValue ?? "Lead", action: "updated_column", summary: "Updated column \(name) (WIP \(wip))")
                Live.publish(channel: "columns")
                return .int(Int64(cid))
            } else {
                let maxPos = (try Db.query("SELECT COALESCE(MAX(position), 0) AS mp FROM columns WHERE project_id = ?", [.int(Int64(pid))]).first?["mp"]?.intValue) ?? 0
                let slug = name.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression)
                let newId = try Db.insertGetId("INSERT INTO columns (project_id, slug, name, color, wip_limit, position, is_done) VALUES (?, ?, ?, ?, ?, ?, 0)", [.int(Int64(pid)), .string(slug), .string(name), .string(color), .int(Int64(wip)), .int(Int64(maxPos + 10))])
                logActivity(projectId: pid, taskId: nil, actor: u["name"]?.stringValue ?? "Lead", action: "created_column", summary: "Added column \(name)")
                Live.publish(channel: "columns")
                return .int(Int64(newId))
            }
        }
        ServerRegistry.register("load_sprints_overview", params: [RpcParamSpec("projectCode", type: .string, optional: true, defaultValue: .string("SFL"))], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            .object(loadSprintsOverview(projectCode: args.first?.stringValue ?? "SFL"))
        }
        ServerRegistry.register("assign_task_sprint", params: [RpcParamSpec("taskId", type: .int), RpcParamSpec("sprintId", type: .int)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireUser()
            let tid = args[0].intValue ?? 0
            let sid = args[1].intValue ?? 0
            guard let t = try Db.query("SELECT project_id, code FROM tasks WHERE id = ?", [.int(Int64(tid))]).first else {
                throw RpcError("Task not found", status: 404)
            }
            try Db.execute("UPDATE tasks SET sprint_id = ?, updated_at = ? WHERE id = ?", [sid > 0 ? .int(Int64(sid)) : .null, .int(Int64(Date().timeIntervalSince1970)), .int(Int64(tid))])
            logActivity(projectId: t["project_id"]?.intValue ?? 1, taskId: tid, actor: u["name"]?.stringValue ?? "Member", action: "sprint_move", summary: sid > 0 ? "Assigned \(t["code"]?.stringValue ?? "") to sprint #\(sid)" : "Moved \(t["code"]?.stringValue ?? "") to Backlog")
            Live.publish(channel: "tasks")
            return .bool(true)
        }
        ServerRegistry.register("create_sprint", params: [
            RpcParamSpec("projectId", type: .int), RpcParamSpec("name", type: .string),
            RpcParamSpec("goal", type: .string), RpcParamSpec("startDate", type: .string), RpcParamSpec("endDate", type: .string)
        ], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireLead()
            let pid = args[0].intValue ?? 1
            let name = (args[1].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let goal = args[2].stringValue ?? ""
            let start = args[3].stringValue ?? DemoBootstrap.dateAddingDays(days: 0)
            let end = args[4].stringValue ?? DemoBootstrap.dateAddingDays(days: 14)
            _ = try validate(["name": .string(name)], ["name": "required|min:2|max:120"])
            let id = try Db.insertGetId("INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, 'planned')", [.int(Int64(pid)), .string(name), .string(goal), .string(start), .string(end)])
            logActivity(projectId: pid, taskId: nil, actor: u["name"]?.stringValue ?? "Lead", action: "created_sprint", summary: "Created sprint \(name)")
            Live.publish(channel: "sprints")
            return .int(Int64(id))
        }
        ServerRegistry.register("transition_sprint", params: [RpcParamSpec("sprintId", type: .int), RpcParamSpec("status", type: .string)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireLead()
            let sid = args[0].intValue ?? 0
            let nextStatus = args[1].stringValue ?? ""
            guard let sp = try Db.query("SELECT * FROM sprints WHERE id = ?", [.int(Int64(sid))]).first else {
                throw RpcError("Sprint not found", status: 404)
            }
            let pid = sp["project_id"]?.intValue ?? 1
            var rolled = 0
            try Db.transaction(immediate: true) {
                if nextStatus == "active" {
                    try Db.execute("UPDATE sprints SET status = 'completed' WHERE project_id = ? AND status = 'active'", [.int(Int64(pid))])
                    try Db.execute("UPDATE sprints SET status = 'active' WHERE id = ?", [.int(Int64(sid))])
                } else if nextStatus == "completed" {
                    try Db.execute("UPDATE sprints SET status = 'completed' WHERE id = ?", [.int(Int64(sid))])
                    let nextPlanned = try Db.query("SELECT id FROM sprints WHERE project_id = ? AND status = 'planned' ORDER BY id ASC LIMIT 1", [.int(Int64(pid))]).first?["id"]?.intValue
                    let unfinished = try Db.query("SELECT t.id FROM tasks t JOIN columns c ON c.id = t.column_id WHERE t.sprint_id = ? AND c.is_done = 0", [.int(Int64(sid))])
                    rolled = unfinished.count
                    for row in unfinished {
                        if let tid = row["id"]?.intValue {
                            try Db.execute("UPDATE tasks SET sprint_id = ? WHERE id = ?", [nextPlanned.map { .int(Int64($0)) } ?? .null, .int(Int64(tid))])
                        }
                    }
                }
            }
            logActivity(projectId: pid, taskId: nil, actor: u["name"]?.stringValue ?? "Lead", action: "sprint_transition", summary: "Marked \(sp["name"]?.stringValue ?? "Sprint") as \(nextStatus)" + (rolled > 0 ? " (rolled over \(rolled) unfinished task(s))" : ""))
            Live.publish(channel: "sprints")
            Live.publish(channel: "tasks")
            return .object(["status": .string(nextStatus), "rolledOver": .int(Int64(rolled))])
        }
        ServerRegistry.register("load_team_workload", sourceFile: "ui/actions/kanban_actions.lyns") { _ in
            .object(loadTeamWorkload())
        }
        ServerRegistry.register("send_sprint_digest", params: [RpcParamSpec("recipientEmail", type: .string)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireLead()
            let to = (args.first?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try validate(["email": .string(to)], ["email": "required|email"])
            let team = loadTeamWorkload()
            let members = team["members"]?.arrayValue ?? []
            var textBody = "SprintFlow Team Workload Digest\n===============================\n"
            for m in members {
                textBody += "- \(m["name"]?.stringValue ?? "") (\(m["title"]?.stringValue ?? "")): \(m["open_pts"]?.intValue ?? 0)/\(m["capacity_pts"]?.intValue ?? 20) pts (\(m["utilization_pct"]?.intValue ?? 0)% — \(m["status"]?.stringValue ?? ""))\n"
            }
            let msg = try MailMessage().to(to).subject("SprintFlow Workload Digest").html("<pre>\(Html.escape(textBody))</pre>").text(textBody)
            let jobId = try Mailer.queue(msg, queueName: "mail")
            _ = try? Queue.work(queue: "mail", maxJobs: 5)
            logActivity(projectId: 1, taskId: nil, actor: u["name"]?.stringValue ?? "Lead", action: "sent_digest", summary: "Queued workload digest email to \(to)")
            return .object(["jobId": .int(jobId), "to": .string(to)])
        }
        ServerRegistry.register("load_insights", params: [RpcParamSpec("projectCode", type: .string, optional: true, defaultValue: .string("SFL"))], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            .object(loadInsights(projectCode: args.first?.stringValue ?? "SFL"))
        }
        ServerRegistry.register("dispatch_auto_balance", params: [RpcParamSpec("projectId", type: .int)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireLead()
            let pid = args.first?.intValue ?? 1
            let jid = try Queue.dispatch("auto_balance_sprint", payload: ["project_id": .int(Int64(pid)), "actor": .string(u["name"]?.stringValue ?? "Lead")], queue: "default", owner: u["id"]?.coercedString)
            return .object(["jobId": .int(jid)])
        }
        ServerRegistry.register("dispatch_project_export", params: [RpcParamSpec("projectId", type: .int)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let u = try requireUser()
            let pid = args.first?.intValue ?? 1
            let jid = try Queue.dispatch("export_project_csv", payload: ["project_id": .int(Int64(pid)), "actor": .string(u["name"]?.stringValue ?? "Member")], queue: "default", owner: u["id"]?.coercedString)
            return .object(["jobId": .int(jid)])
        }
        ServerRegistry.register("process_kanban_jobs", params: [RpcParamSpec("max", type: .int, optional: true, defaultValue: .int(5))], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let maxJ = max(1, min(20, args.first?.intValue ?? 5))
            let ran = (try? Queue.work(queue: "default", maxJobs: maxJ)) ?? 0
            return .object(["processed": .int(Int64(ran)), "recent": .array(myRecentJobs(limit: 8))])
        }
        ServerRegistry.register("my_recent_jobs", params: [RpcParamSpec("limit", type: .int, optional: true, defaultValue: .int(8))], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            .array(myRecentJobs(limit: args.first?.intValue ?? 8))
        }
        ServerRegistry.register("owns_job", params: [RpcParamSpec("jobId", type: .int)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            .bool(ownsJob(args.first?.intValue ?? 0))
        }
        ServerRegistry.register("trigger_scheduled_tasks", sourceFile: "ui/actions/kanban_actions.lyns") { _ in
            _ = try requireLead()
            var ran: [String] = []
            for task in Schedule.list() {
                try task.run()
                ran.append(task.name)
            }
            return .object(["ran": .array(ran.map { .string($0) })])
        }
        ServerRegistry.register("job_progress", params: [RpcParamSpec("jobId", type: .int)], sourceFile: "ui/actions/kanban_actions.lyns") { args in
            let jid = Int64(args.first?.intValue ?? 0)
            guard let snap = Queue.jobProgress(jid) else {
                return .object(["job_id": .int(jid), "status": .string("queued"), "progress": .int(0), "message": .string("Waiting for worker...")])
            }
            var m = snap
            if let resStr = snap["result"]?.stringValue, let parsed = try? LynValue.parseJSON(resStr) {
                m["result"] = parsed
            }
            return .object(m)
        }
    }

    // MARK: - Register All 5 REST Endpoints + All 13 @Admin Panels (4 Groups)

    private static func registerEndpointsAndAdmin(routes: RouteTable) {
        Admin.reset()
        Admin.group("Dashboard", icon: "dashboard", order: 1, description: "Workspace health, KPI metrics, WIP alerts, and task distribution.")
        Admin.group("Users & Team", icon: "users", order: 2, description: "Manage team members, roles, and bulk CSV member onboarding.")
        Admin.group("Tasks & Audit", icon: "tasks", order: 3, description: "Browse tasks across projects, bulk CSV task import, and audit trail.")
        Admin.group("Operations", icon: "settings", order: 4, description: "System info, overdue task audit, and realtime live event cleanup.")

        // 1. GET /api/health (Admin: Dashboard / STATS / 1)
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/health", name: "health", sourceFile: "ui/api/endpoints.lyns") { _, _ in
            let projects = (try? Db.table("projects").count()) ?? 0
            let tasks = (try? Db.table("tasks").count()) ?? 0
            let users = (try? Db.table("users").count()) ?? 0
            let qPending = Queue.stats()["pending"]?.intValue ?? 0
            return Response.json([
                "ok": .bool(true), "app": .string("SprintFlow"),
                "projects": .int(Int64(projects)), "tasks": .int(Int64(tasks)),
                "users": .int(Int64(users)), "queuePending": .int(Int64(qPending))
            ])
        })
        Admin.registerEndpoint(
            id: "endpoint:GET:/api/health", method: "GET", path: "/api/health", fn: "health",
            spec: AdminSpec(group: "Dashboard", type: .stats, title: "Workspace Health", description: "Live counts of projects, tasks, users, and pending jobs.", order: 1),
            source: "ui/api/endpoints.lyns", isPublic: true
        )

        // 2. GET /api/projects/metrics (Admin: Dashboard / STATS / 2)
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/projects/metrics", name: "project_metrics", params: [RpcParamSpec("project", type: .string, optional: true, defaultValue: .string("SFL"))], sourceFile: "ui/api/endpoints.lyns") { _, args in
            let code = args["project"]?.stringValue ?? "SFL"
            guard let data = projectMetricsData(projectCode: code) else {
                return Response.json(["error": .string("Project not found")], status: 404)
            }
            return Response.json(data)
        })
        Admin.registerEndpoint(
            id: "endpoint:GET:/api/projects/metrics", method: "GET", path: "/api/projects/metrics", fn: "project_metrics",
            spec: AdminSpec(group: "Dashboard", type: .stats, title: "Project Metrics & WIP", description: "Story points, completion %, overdue tasks, and column WIP limits.", order: 2),
            params: [RpcParamSpec("project", type: .string, optional: true, defaultValue: .string("SFL"))],
            fields: [AdminFieldSpec(name: "project", label: "Project", input: "select", options: ["SFL", "API", "MOB"], defaultValue: .string("SFL"))],
            source: "ui/api/endpoints.lyns", isPublic: true
        )

        // 3. POST /api/tasks/{taskId}/attachments (multipart upload)
        routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/api/tasks/{taskId}/attachments", name: "upload_task_attachment", params: [RpcParamSpec("taskId", type: .int)], acceptsRawRequestOrUpload: true, sourceFile: "ui/api/endpoints.lyns") { req, args in
            guard let u = currentUser() else { return Response.json(["error": .string("Sign in required")], status: 401) }
            let taskId = DemoBootstrap.asInt(args["taskId"])
            guard let task = try Db.query("SELECT project_id, code FROM tasks WHERE id = ?", [.int(Int64(taskId))]).first else {
                return Response.json(["error": .string("Task not found")], status: 404)
            }
            guard let file = req.files["file"] ?? req.files.values.first else {
                return Response.json(["error": .string("Missing uploaded file")], status: 422)
            }
            try file.validate(maxBytes: 5_242_880, allowedExtensions: ["png", "jpg", "jpeg", "gif", "webp", "pdf", "txt", "md", "csv", "json", "zip"])
            let safe = file.name
            let relPath = "tasks/\(taskId)/\(Int64(Date().timeIntervalSince1970))_\(safe)"
            try Storage.disk("local").put(relPath, data: file.data)
            let now = Int64(Date().timeIntervalSince1970)
            let aid = try Db.insertGetId(
                "INSERT INTO task_attachments (task_id, user_id, file_name, storage_path, mime_type, size_bytes, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                [.int(Int64(taskId)), u["id"] ?? .int(1), .string(safe), .string(relPath), .string(file.sniffedMime), .int(Int64(file.size)), .int(now)]
            )
            logActivity(projectId: task["project_id"]?.intValue ?? 1, taskId: taskId, actor: u["name"]?.stringValue ?? "Member", action: "uploaded_file", summary: "Uploaded \(safe) to \(task["code"]?.stringValue ?? "")")
            Live.publish(channel: "task_attachments")
            return Response.json([
                "id": .int(Int64(aid)), "task_id": .int(Int64(taskId)),
                "file_name": .string(safe), "mime_type": .string(file.sniffedMime),
                "size_bytes": .int(Int64(file.size)), "download_url": .string("/api/attachments/\(aid)/download")
            ], status: 201)
        })

        // 4. GET /api/attachments/{id}/download
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/attachments/{id}/download", name: "download_attachment", params: [RpcParamSpec("id", type: .int)], sourceFile: "ui/api/endpoints.lyns") { _, args in
            let id = DemoBootstrap.asInt(args["id"])
            guard let row = try Db.query("SELECT * FROM task_attachments WHERE id = ?", [.int(Int64(id))]).first,
                  let path = row["storage_path"]?.stringValue,
                  let data = try? Storage.disk("local").get(path)
            else {
                return Response.json(["error": .string("Attachment not found")], status: 404)
            }
            let fname = (row["file_name"]?.stringValue ?? "attachment.bin").replacingOccurrences(of: "\"", with: "")
            let mime = row["mime_type"]?.stringValue ?? "application/octet-stream"
            return Response(status: 200, headers: [
                ("Content-Type", mime),
                ("Content-Disposition", "attachment; filename=\"\(fname)\""),
                ("Cache-Control", "no-store")
            ], body: data)
        })

        // 5. GET /api/exports/{jobId}/download
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/exports/{jobId}/download", name: "download_export", params: [RpcParamSpec("jobId", type: .int)], sourceFile: "ui/api/endpoints.lyns") { _, args in
            let jid = DemoBootstrap.asInt(args["jobId"])
            guard ownsJob(jid),
                  let prog = Queue.jobProgress(Int64(jid)),
                  prog["status"]?.stringValue == "completed"
            else {
                return Response.json(["error": .string("Export not found")], status: 404)
            }
            let resObj: LynValue? = prog["result"]?.dictionaryValue != nil
                ? prog["result"]
                : (prog["result"]?.stringValue.flatMap { try? LynValue.parseJSON($0) })
            guard let resObj,
                  let path = resObj["storagePath"]?.stringValue,
                  let data = try? Storage.disk("local").get(path)
            else {
                return Response.json(["error": .string("Export not found")], status: 404)
            }
            let code = (resObj["projectCode"]?.stringValue ?? "sfl").lowercased()
            return Response(status: 200, headers: [
                ("Content-Type", "text/csv; charset=utf-8"),
                ("Content-Disposition", "attachment; filename=\"sprintflow_\(code)_export.csv\""),
                ("Cache-Control", "no-store")
            ], body: data)
        })

        // --- 11 Additional Admin Endpoints & RPCs (matching ui/Api/AdminEndpoints.lyn 1:1) ---

        // 3. Dashboard / CHART / 3: admin_column_chart
        Admin.register(
            "admin_column_chart", group: "Dashboard", type: .chart, title: "Tasks by Column",
            description: "Task count distribution across Kanban columns.", order: 3,
            params: [RpcParamSpec("project", type: .string, optional: true, defaultValue: .string("SFL"))],
            fields: [AdminFieldSpec(name: "project", label: "Project", input: "select", options: ["SFL", "API", "MOB"], defaultValue: .string("SFL"))]
        ) { args, _ in
            let code = args["project"]?.stringValue ?? "SFL"
            let m = projectMetricsData(projectCode: code)
            let cols = m?["columns"]?.arrayValue ?? []
            return .array(cols.map { c in
                .object([("label", c["name"] ?? .string("")), ("value", c["count"] ?? .int(0)), ("color", c["color"] ?? .string("#4f46e5"))])
            })
        }

        // 4. Users & Team / TABLE / 1: GET /api/admin/users
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/admin/users", name: "list_admin_users", sourceFile: "ui/api/admin_endpoints.lyns") { _, args in
            let role = (args["role"]?.stringValue ?? "").lowercased()
            let search = (args["search"]?.stringValue ?? "").lowercased()
            let users = demoUsers().filter { u in
                if !role.isEmpty && (u["role"]?.stringValue ?? "").lowercased() != role { return false }
                if !search.isEmpty {
                    let hay = ((u["name"]?.stringValue ?? "") + " " + (u["email"]?.stringValue ?? "") + " " + (u["title"]?.stringValue ?? "")).lowercased()
                    if !hay.contains(search) { return false }
                }
                return true
            }.map { u -> LynValue in
                .object([("id", u["id"] ?? .int(0)), ("name", u["name"] ?? .string("")), ("email", u["email"] ?? .string("")), ("role", u["role"] ?? .string("")), ("title", u["title"] ?? .string(""))])
            }
            return Response.json(LynValue.array(users))
        })
        Admin.registerEndpoint(
            id: "endpoint:GET:/api/admin/users", method: "GET", path: "/api/admin/users", fn: "list_admin_users",
            spec: AdminSpec(group: "Users & Team", type: .table, title: "Workspace Members", order: 1, columns: ["id", "name", "email", "role", "title"]),
            params: [RpcParamSpec("role", type: .string, optional: true, defaultValue: .string("")), RpcParamSpec("search", type: .string, optional: true, defaultValue: .string(""))],
            fields: [AdminFieldSpec(name: "role", label: "Role", input: "select", options: ["", "admin", "lead", "member"]), AdminFieldSpec(name: "search", label: "Search", placeholder: "Name or email")],
            source: "ui/api/admin_endpoints.lyns"
        )

        // 5. Users & Team / FORM / 2: create_admin_member
        Admin.register(
            "create_admin_member", group: "Users & Team", type: .form, title: "Create Member",
            description: "Provision a new workspace user with default password demo1234.", order: 2,
            submitLabel: "Create Member",
            params: [
                RpcParamSpec("name", type: .string), RpcParamSpec("email", type: .string),
                RpcParamSpec("role", type: .string, optional: true, defaultValue: .string("member")),
                RpcParamSpec("title", type: .string, optional: true, defaultValue: .string("Engineer"))
            ],
            fields: [
                AdminFieldSpec(name: "role", label: "Role", input: "select", options: ["member", "lead", "admin"], defaultValue: .string("member")),
                AdminFieldSpec(name: "title", label: "Title", defaultValue: .string("Engineer"))
            ]
        ) { args, _ in
            let name = (args["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
            let email = (args["email"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let role = (args["role"]?.stringValue ?? "member").lowercased()
            let title = args["title"]?.stringValue ?? "Engineer"
            _ = try validate(["name": .string(name), "email": .string(email), "role": .string(role)], ["name": "required|min:2", "email": "required|email", "role": "in:admin,lead,member"])
            if !(try Db.query("SELECT id FROM users WHERE LOWER(email) = ?", [.string(email)])).isEmpty {
                throw RpcError("A user with email '\(email)' already exists.", status: 409)
            }
            let id = try Db.insertGetId(
                "INSERT INTO users (name, email, password_hash, role, title, avatar_color, capacity_pts) VALUES (?, ?, ?, ?, ?, '#6366f1', 16)",
                [.string(name), .string(email), .string(Auth.hash("demo1234")), .string(role), .string(title)]
            )
            return .object(["id": .int(Int64(id)), "name": .string(name), "email": .string(email), "role": .string(role), "title": .string(title)])
        }

        // 6. Users & Team / FORM / 3: PATCH /api/admin/users/{userId}/role
        routes.addEndpoint(EndpointRoute(method: "PATCH", pattern: "/api/admin/users/{userId}/role", name: "update_admin_user_role", sourceFile: "ui/api/admin_endpoints.lyns") { _, args in
            let uid = DemoBootstrap.asInt(args["userId"])
            let role = (args["role"]?.stringValue ?? "member").lowercased()
            guard ["admin", "lead", "member"].contains(role) else {
                return Response.json(["error": .string("Invalid role")], status: 422)
            }
            guard let u = try Db.query("SELECT * FROM users WHERE id = ?", [.int(Int64(uid))]).first else {
                return Response.json(["error": .string("User not found")], status: 404)
            }
            try Db.execute("UPDATE users SET role = ? WHERE id = ?", [.string(role), .int(Int64(uid))])
            return Response.json(["id": .int(Int64(uid)), "name": u["name"] ?? .string(""), "email": u["email"] ?? .string(""), "role": .string(role)])
        })
        Admin.registerEndpoint(
            id: "endpoint:PATCH:/api/admin/users/{userId}/role", method: "PATCH", path: "/api/admin/users/{userId}/role", fn: "update_admin_user_role",
            spec: AdminSpec(group: "Users & Team", type: .form, title: "Update Member Role", order: 3, submitLabel: "Update Role"),
            params: [RpcParamSpec("userId", type: .int), RpcParamSpec("role", type: .string, optional: true, defaultValue: .string("member"))],
            fields: [AdminFieldSpec(name: "role", label: "Role", input: "select", options: ["member", "lead", "admin"], defaultValue: .string("member"))],
            source: "ui/api/admin_endpoints.lyns"
        )

        // 7. Users & Team / IMPORT / 4: POST /api/admin/users/import
        routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/api/admin/users/import", name: "import_admin_users", acceptsRawRequestOrUpload: true, sourceFile: "ui/api/admin_endpoints.lyns") { req, args in
            let dryRun = args["dryRun"]?.boolValue ?? (req.formFields["dryRun"] == "true" || req.formFields["dryRun"] == "1")
            let rawCsv = req.files["file"].flatMap { String(data: $0.data, encoding: .utf8) } ?? req.formFields["csv"] ?? args["csv"]?.stringValue ?? ""
            let parsed = DemoBootstrap.parseCsv(rawCsv)
            var imported = 0, skipped = 0
            var created: [LynValue] = []
            var errors: [LynValue] = []
            for (i, row) in parsed.rows.enumerated() {
                let name = row["name"] ?? ""
                let email = (row["email"] ?? "").lowercased()
                let role = ["admin", "lead", "member"].contains((row["role"] ?? "").lowercased()) ? (row["role"] ?? "member").lowercased() : "member"
                let title = (row["title"] ?? "").isEmpty ? "Engineer" : (row["title"] ?? "Engineer")
                if name.isEmpty || !email.contains("@") {
                    skipped += 1
                    errors.append(.object([("row", .int(Int64(i + 2))), ("error", .string("Invalid name or email"))]))
                    continue
                }
                if !(try Db.query("SELECT id FROM users WHERE LOWER(email) = ?", [.string(email)])).isEmpty {
                    skipped += 1
                    errors.append(.object([("row", .int(Int64(i + 2))), ("error", .string("Duplicate email \(email)"))]))
                    continue
                }
                if !dryRun {
                    _ = try Db.insertGetId("INSERT INTO users (name, email, password_hash, role, title, avatar_color, capacity_pts) VALUES (?, ?, ?, ?, ?, '#0ea5e9', 16)", [.string(name), .string(email), .string(Auth.hash("demo1234")), .string(role), .string(title)])
                }
                imported += 1
                created.append(.object([("name", .string(name)), ("email", .string(email)), ("role", .string(role)), ("title", .string(title))]))
            }
            return Response.json(["dryRun": .bool(dryRun), "totalRows": .int(Int64(parsed.rows.count)), "imported": .int(Int64(imported)), "skipped": .int(Int64(skipped)), "created": .array(created), "errors": .array(errors)])
        })
        Admin.registerEndpoint(
            id: "endpoint:POST:/api/admin/users/import", method: "POST", path: "/api/admin/users/import", fn: "import_admin_users",
            spec: AdminSpec(group: "Users & Team", type: .import, title: "Import Members CSV", icon: "upload", order: 4, columns: ["name", "email", "role", "title"]),
            params: [RpcParamSpec("file", type: .any), RpcParamSpec("dryRun", type: .bool, optional: true, defaultValue: .bool(false))],
            fields: [AdminFieldSpec(name: "file", label: "CSV File", input: "file"), AdminFieldSpec(name: "dryRun", label: "Dry Run (validate only)", input: "checkbox", defaultValue: .bool(false))],
            source: "ui/api/admin_endpoints.lyns"
        )

        // 8. Tasks & Audit / TABLE / 1: GET /api/admin/tasks
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/admin/tasks", name: "list_admin_tasks", sourceFile: "ui/api/admin_endpoints.lyns") { _, args in
            let code = (args["project"]?.stringValue ?? "SFL").uppercased()
            let prio = (args["priority"]?.stringValue ?? "").lowercased()
            let board = loadKanbanBoard(projectCode: code)
            let rawTasks = board["tasks"]?.arrayValue ?? []
            var tasks: [LynValue] = []
            for t in rawTasks {
                if !prio.isEmpty && (t["priority"]?.stringValue ?? "").lowercased() != prio { continue }
                var row = OrderedMap()
                row["id"] = t["id"] ?? .int(0)
                row["code"] = t["code"] ?? .string("")
                row["title"] = t["title"] ?? .string("")
                row["priority"] = t["priority"] ?? .string("")
                row["story_points"] = t["story_points"] ?? .int(0)
                row["due_date"] = t["due_date"] ?? .string("")
                tasks.append(.object(row))
            }
            return Response.json(LynValue.array(tasks))
        })
        Admin.registerEndpoint(
            id: "endpoint:GET:/api/admin/tasks", method: "GET", path: "/api/admin/tasks", fn: "list_admin_tasks",
            spec: AdminSpec(group: "Tasks & Audit", type: .table, title: "Project Tasks", order: 1, columns: ["code", "title", "priority", "story_points", "due_date"]),
            params: [RpcParamSpec("project", type: .string, optional: true, defaultValue: .string("SFL")), RpcParamSpec("priority", type: .string, optional: true, defaultValue: .string(""))],
            fields: [
                AdminFieldSpec(name: "project", label: "Project", input: "select", options: ["SFL", "API", "MOB"], defaultValue: .string("SFL")),
                AdminFieldSpec(name: "priority", label: "Priority", input: "select", options: ["", "urgent", "high", "medium", "low"])
            ],
            source: "ui/api/admin_endpoints.lyns"
        )

        // 9. Tasks & Audit / IMPORT / 2: POST /api/admin/tasks/import
        routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/api/admin/tasks/import", name: "import_admin_tasks", acceptsRawRequestOrUpload: true, sourceFile: "ui/api/admin_endpoints.lyns") { req, args in
            let projCode = (args["project"]?.stringValue ?? req.formFields["project"] ?? "SFL").uppercased()
            let dryRun = args["dryRun"]?.boolValue ?? (req.formFields["dryRun"] == "true" || req.formFields["dryRun"] == "1")
            let rawCsv = req.files["file"].flatMap { String(data: $0.data, encoding: .utf8) } ?? req.formFields["csv"] ?? ""
            guard let proj = try Db.query("SELECT * FROM projects WHERE UPPER(code) = ?", [.string(projCode)]).first,
                  let pid = proj["id"]?.intValue else {
                return Response.json(["error": .string("Project not found")], status: 404)
            }
            let cols = try Db.query("SELECT id FROM columns WHERE project_id = ? ORDER BY position ASC", [.int(Int64(pid))])
            let readyColId = (cols.count > 1 ? cols[1]["id"]?.intValue : cols.first?["id"]?.intValue) ?? 1
            let parsed = DemoBootstrap.parseCsv(rawCsv)
            var imported = 0, skipped = 0
            var created: [LynValue] = []
            var errors: [LynValue] = []
            var nextSeq = proj["next_seq"]?.intValue ?? 101
            let now = Int64(Date().timeIntervalSince1970)
            for (i, row) in parsed.rows.enumerated() {
                let title = row["title"] ?? ""
                guard title.count >= 2 else {
                    skipped += 1
                    errors.append(.object([("row", .int(Int64(i + 2))), ("error", .string("Title too short"))]))
                    continue
                }
                let prio = ["urgent", "high", "medium", "low"].contains((row["priority"] ?? "").lowercased()) ? (row["priority"] ?? "medium").lowercased() : "medium"
                let pts = Int(row["story_points"] ?? "3") ?? 3
                let due = row["due_date"] ?? ""
                let code = "\(projCode)-\(nextSeq)"
                nextSeq += 1
                if !dryRun {
                    _ = try Db.insertGetId(
                        "INSERT INTO tasks (project_id, column_id, code, title, priority, type, story_points, due_date, labels, position, checklist_json, created_at, updated_at) VALUES (?, ?, ?, ?, ?, 'feature', ?, ?, 'csv-import', 999, '[]', ?, ?)",
                        [.int(Int64(pid)), .int(Int64(readyColId)), .string(code), .string(title), .string(prio), .int(Int64(pts)), due.isEmpty ? .null : .string(due), .int(now), .int(now)]
                    )
                }
                imported += 1
                created.append(.object([("code", .string(code)), ("title", .string(title)), ("priority", .string(prio)), ("story_points", .int(Int64(pts)))]))
            }
            if !dryRun && imported > 0 {
                try Db.execute("UPDATE projects SET next_seq = ? WHERE id = ?", [.int(Int64(nextSeq)), .int(Int64(pid))])
                Live.publish(channel: "tasks")
            }
            return Response.json(["project": .string(projCode), "dryRun": .bool(dryRun), "totalRows": .int(Int64(parsed.rows.count)), "imported": .int(Int64(imported)), "skipped": .int(Int64(skipped)), "created": .array(created), "errors": .array(errors)])
        })
        Admin.registerEndpoint(
            id: "endpoint:POST:/api/admin/tasks/import", method: "POST", path: "/api/admin/tasks/import", fn: "import_admin_tasks",
            spec: AdminSpec(group: "Tasks & Audit", type: .import, title: "Import Tasks CSV", icon: "upload", order: 2, columns: ["title", "priority", "story_points", "due_date"]),
            params: [RpcParamSpec("file", type: .any), RpcParamSpec("project", type: .string, optional: true, defaultValue: .string("SFL")), RpcParamSpec("dryRun", type: .bool, optional: true, defaultValue: .bool(false))],
            fields: [
                AdminFieldSpec(name: "file", label: "CSV File", input: "file"),
                AdminFieldSpec(name: "project", label: "Project", input: "select", options: ["SFL", "API", "MOB"], defaultValue: .string("SFL")),
                AdminFieldSpec(name: "dryRun", label: "Dry Run", input: "checkbox", defaultValue: .bool(false))
            ],
            source: "ui/api/admin_endpoints.lyns"
        )

        // 10. Tasks & Audit / LOG / 3: GET /api/admin/audit
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/admin/audit", name: "admin_activity_log", sourceFile: "ui/api/admin_endpoints.lyns") { _, args in
            let limit = max(1, min(200, DemoBootstrap.asInt(args["limit"], default: 30)))
            let rows = (try? Db.query("SELECT * FROM activities ORDER BY created_at DESC, id DESC LIMIT ?", [.int(Int64(limit))])) ?? []
            let list: [LynValue] = rows.map { r in
                .object([
                    ("id", r["id"] ?? .int(0)),
                    ("actor", r["actor_name"] ?? .string("")),
                    ("action", r["action"] ?? .string("")),
                    ("summary", r["summary"] ?? .string("")),
                    ("created_at", .string(DemoBootstrap.formatDateTime(r["created_at"]?.int64Value ?? 0)))
                ])
            }
            return Response.json(LynValue.array(list))
        })
        Admin.registerEndpoint(
            id: "endpoint:GET:/api/admin/audit", method: "GET", path: "/api/admin/audit", fn: "admin_activity_log",
            spec: AdminSpec(group: "Tasks & Audit", type: .log, title: "Activity & Audit Log", order: 3),
            params: [RpcParamSpec("limit", type: .int, optional: true, defaultValue: .int(30))],
            source: "ui/api/admin_endpoints.lyns"
        )

        // 11. Operations / DETAIL / 1: admin_workspace_info
        Admin.register("admin_workspace_info", group: "Operations", type: .detail, title: "Workspace Info", order: 1) { _, _ in
            .object([
                "application": .string("SprintFlow (Lyn-Swift)"),
                "runtime": .string("Swift 6"),
                "db_driver": .string("sqlite"),
                "projects": .int(Int64((try? Db.table("projects").count()) ?? 0)),
                "sprints": .int(Int64((try? Db.table("sprints").count()) ?? 0)),
                "tasks": .int(Int64((try? Db.table("tasks").count()) ?? 0)),
                "users": .int(Int64((try? Db.table("users").count()) ?? 0)),
                "activities": .int(Int64((try? Db.table("activities").count()) ?? 0)),
                "queue_stats": .object(Queue.stats())
            ])
        }

        // 12. Operations / ACTION / 2: POST /api/admin/ops/overdue-audit
        routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/api/admin/ops/overdue-audit", name: "admin_run_overdue_audit", sourceFile: "ui/api/admin_endpoints.lyns") { _, _ in
            let today = DemoBootstrap.formatDate(Date())
            let cnt = (try? Db.query("SELECT COUNT(*) AS c FROM tasks t JOIN columns c ON c.id = t.column_id WHERE c.is_done = 0 AND t.due_date IS NOT NULL AND t.due_date <> '' AND t.due_date < ?", [.string(today)]).first?["c"]?.intValue) ?? 0
            logActivity(projectId: 1, taskId: nil, actor: currentUser()?["name"]?.stringValue ?? "Admin", action: "overdue_audit", summary: "Manual overdue audit found \(cnt) overdue task(s)")
            return Response.json(["ok": .bool(true), "date": .string(today), "overdueTasks": .int(Int64(cnt))])
        })
        Admin.registerEndpoint(
            id: "endpoint:POST:/api/admin/ops/overdue-audit", method: "POST", path: "/api/admin/ops/overdue-audit", fn: "admin_run_overdue_audit",
            spec: AdminSpec(group: "Operations", type: .action, title: "Run Overdue Task Audit", order: 2, submitLabel: "Run Audit Now"),
            source: "ui/api/admin_endpoints.lyns"
        )

        // 13. Operations / ACTION / 3: admin_prune_live_events (danger + confirm)
        Admin.register(
            "admin_prune_live_events", group: "Operations", type: .action, title: "Prune Realtime Live Events",
            order: 3, confirm: "Prune expired live() cursor events from the event buffer?", danger: true, submitLabel: "Prune Live Events",
            params: [RpcParamSpec("olderThanSeconds", type: .int, optional: true, defaultValue: .int(3600))]
        ) { args, _ in
            let sec = DemoBootstrap.asInt(args["olderThanSeconds"], default: 3600)
            Live.prune(olderThanSeconds: sec)
            return .object(["ok": .bool(true), "pruned": .bool(true), "olderThanSeconds": .int(Int64(sec))])
        }
    }
}
