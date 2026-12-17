import Foundation
import LynSwift

/// The admin console: 13 panels in 4 groups. (@Admin on a function in a .lyns file makes one too; here they choose their fields.)
func registerAdmin(_ routes: RouteTable) {
    Admin.group("Dashboard", icon: "dashboard", order: 1, description: "Workspace health, KPI metrics, WIP alerts, and task distribution.")
    Admin.group("Users & Team", icon: "users", order: 2, description: "Manage team members, roles, and bulk CSV member onboarding.")
    Admin.group("Tasks & Audit", icon: "tasks", order: 3, description: "Browse tasks across projects, bulk CSV task import, and audit trail.")
    Admin.group("Operations", icon: "settings", order: 4, description: "System info, overdue task audit, and realtime live event cleanup.")

    Admin.registerEndpoint(
        id: "endpoint:GET:/api/health", method: "GET", path: "/api/health", fn: "health",
        spec: AdminSpec(group: "Dashboard", type: .stats, title: "Workspace Health", description: "Live counts of projects, tasks, users, and pending jobs.", order: 1),
        isPublic: true
    )

    Admin.registerEndpoint(
        id: "endpoint:GET:/api/projects/metrics", method: "GET", path: "/api/projects/metrics", fn: "project_metrics",
        spec: AdminSpec(group: "Dashboard", type: .stats, title: "Project Metrics & WIP", description: "Story points, completion %, overdue tasks, and column WIP limits.", order: 2),
        params: [RpcParamSpec("project", type: .string, optional: true, defaultValue: .string("SFL"))],
        fields: [AdminFieldSpec(name: "project", label: "Project", input: "select", options: ["SFL", "API", "MOB"], defaultValue: .string("SFL"))],
        isPublic: true
    )

    Admin.register(
        "admin_column_chart", group: "Dashboard", type: .chart, title: "Tasks by Column",
        description: "Task count distribution across Kanban columns.", order: 3,
        params: [RpcParamSpec("project", type: .string, optional: true, defaultValue: .string("SFL"))],
        fields: [AdminFieldSpec(name: "project", label: "Project", input: "select", options: ["SFL", "API", "MOB"], defaultValue: .string("SFL"))]
    ) { args, _ in
        let code = args["project"]?.stringValue ?? "SFL"
        let m = Board.projectMetricsData(projectCode: code)
        let cols = m?["columns"]?.arrayValue ?? []
        return .array(cols.map { c in
            .object([("label", c["name"] ?? .string("")), ("value", c["count"] ?? .int(0)), ("color", c["color"] ?? .string("#4f46e5"))])
        })
    }

    routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/admin/users", name: "list_admin_users") { _, args in
        let role = (args["role"]?.stringValue ?? "").lowercased()
        let search = (args["search"]?.stringValue ?? "").lowercased()
        let users = Board.demoUsers().filter { u in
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
        fields: [AdminFieldSpec(name: "role", label: "Role", input: "select", options: ["", "admin", "lead", "member"]), AdminFieldSpec(name: "search", label: "Search", placeholder: "Name or email")]
    )

    Admin.register(
        "create_admin_member", group: "Users & Team", type: .form, title: "Create Member",
        description: "Provision a new workspace user, with password \(isDemo ? demoPassword : "FIRST_PASSWORD").", order: 2,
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
            [.string(name), .string(email), .string(Auth.hash(firstPassword())), .string(role), .string(title)]
        )
        return .object(["id": .int(Int64(id)), "name": .string(name), "email": .string(email), "role": .string(role), "title": .string(title)])
    }

    routes.addEndpoint(EndpointRoute(method: "PATCH", pattern: "/api/admin/users/{userId}/role", name: "update_admin_user_role") { _, args in
        let uid = asInt(args["userId"])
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
        fields: [AdminFieldSpec(name: "role", label: "Role", input: "select", options: ["member", "lead", "admin"], defaultValue: .string("member"))]
    )

    routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/api/admin/users/import", name: "import_admin_users", acceptsRawRequestOrUpload: true) { req, args in
        let dryRun = args["dryRun"]?.boolValue ?? (req.formFields["dryRun"] == "true" || req.formFields["dryRun"] == "1")
        let rawCsv = req.files["file"].flatMap { String(data: $0.data, encoding: .utf8) } ?? req.formFields["csv"] ?? args["csv"]?.stringValue ?? ""
        let parsed = Csv.parse(rawCsv)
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
                _ = try Db.insertGetId("INSERT INTO users (name, email, password_hash, role, title, avatar_color, capacity_pts) VALUES (?, ?, ?, ?, ?, '#0ea5e9', 16)", [.string(name), .string(email), .string(Auth.hash(firstPassword())), .string(role), .string(title)])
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
        fields: [AdminFieldSpec(name: "file", label: "CSV File", input: "file"), AdminFieldSpec(name: "dryRun", label: "Dry Run (validate only)", input: "checkbox", defaultValue: .bool(false))]
    )

    routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/admin/tasks", name: "list_admin_tasks") { _, args in
        let code = (args["project"]?.stringValue ?? "SFL").uppercased()
        let prio = (args["priority"]?.stringValue ?? "").lowercased()
        let board = Board.loadKanbanBoard(projectCode: code)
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
        ]
    )

    routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/api/admin/tasks/import", name: "import_admin_tasks", acceptsRawRequestOrUpload: true) { req, args in
        let projCode = (args["project"]?.stringValue ?? req.formFields["project"] ?? "SFL").uppercased()
        let dryRun = args["dryRun"]?.boolValue ?? (req.formFields["dryRun"] == "true" || req.formFields["dryRun"] == "1")
        let rawCsv = req.files["file"].flatMap { String(data: $0.data, encoding: .utf8) } ?? req.formFields["csv"] ?? ""
        guard let proj = try Db.query("SELECT * FROM projects WHERE UPPER(code) = ?", [.string(projCode)]).first,
              let pid = proj["id"]?.intValue else {
            return Response.json(["error": .string("Project not found")], status: 404)
        }
        let cols = try Db.query("SELECT id FROM columns WHERE project_id = ? ORDER BY position ASC", [.int(Int64(pid))])
        let readyColId = (cols.count > 1 ? cols[1]["id"]?.intValue : cols.first?["id"]?.intValue) ?? 1
        let parsed = Csv.parse(rawCsv)
        var imported = 0, skipped = 0
        var created: [LynValue] = []
        var errors: [LynValue] = []
        var nextSeq = proj["next_seq"]?.intValue ?? 101
        let now = unixTime()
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
        ]
    )

    routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/admin/audit", name: "admin_activity_log") { _, args in
        let limit = max(1, min(200, asInt(args["limit"], default: 30)))
        let rows = (try? Db.query("SELECT * FROM activities ORDER BY created_at DESC, id DESC LIMIT ?", [.int(Int64(limit))])) ?? []
        let list: [LynValue] = rows.map { r in
            .object([
                ("id", r["id"] ?? .int(0)),
                ("actor", r["actor_name"] ?? .string("")),
                ("action", r["action"] ?? .string("")),
                ("summary", r["summary"] ?? .string("")),
                ("created_at", .string(formatDateTime(r["created_at"]?.int64Value ?? 0)))
            ])
        }
        return Response.json(LynValue.array(list))
    })
    Admin.registerEndpoint(
        id: "endpoint:GET:/api/admin/audit", method: "GET", path: "/api/admin/audit", fn: "admin_activity_log",
        spec: AdminSpec(group: "Tasks & Audit", type: .log, title: "Activity & Audit Log", order: 3),
        params: [RpcParamSpec("limit", type: .int, optional: true, defaultValue: .int(30))]
    )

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

    routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/api/admin/ops/overdue-audit", name: "admin_run_overdue_audit") { _, _ in
        let today = formatDate(Date())
        let cnt = (try? Db.query("SELECT COUNT(*) AS c FROM tasks t JOIN columns c ON c.id = t.column_id WHERE c.is_done = 0 AND t.due_date IS NOT NULL AND t.due_date <> '' AND t.due_date < ?", [.string(today)]).first?["c"]?.intValue) ?? 0
        Board.logActivity(projectId: 1, taskId: nil, actor: Auth.user()?["name"]?.stringValue ?? "Admin", action: "overdue_audit", summary: "Manual overdue audit found \(cnt) overdue task(s)")
        return Response.json(["ok": .bool(true), "date": .string(today), "overdueTasks": .int(Int64(cnt))])
    })
    Admin.registerEndpoint(
        id: "endpoint:POST:/api/admin/ops/overdue-audit", method: "POST", path: "/api/admin/ops/overdue-audit", fn: "admin_run_overdue_audit",
        spec: AdminSpec(group: "Operations", type: .action, title: "Run Overdue Task Audit", order: 2, submitLabel: "Run Audit Now")
    )

    Admin.register(
        "admin_prune_live_events", group: "Operations", type: .action, title: "Prune Realtime Live Events",
        order: 3, confirm: "Prune expired live() cursor events from the event buffer?", danger: true, submitLabel: "Prune Live Events",
        params: [RpcParamSpec("olderThanSeconds", type: .int, optional: true, defaultValue: .int(3600))]
    ) { args, _ in
        let sec = asInt(args["olderThanSeconds"], default: 3600)
        Live.prune(olderThanSeconds: sec)
        return .object(["ok": .bool(true), "pruned": .bool(true), "olderThanSeconds": .int(Int64(sec))])
    }
}
