import Foundation
import LynSwift

/// Runs once, before the first request (and before `queue:work` and `schedule:run`).
func bootstrap(_ app: LynApp) throws {
    try Migrator.migrate(directory: "database/migrations")
    try Queue.ensureTables()
    try Permissions.ensureTables()
    try seedIfEmpty()

    Storage.register("local", disk: try LocalDisk(root: "storage", baseUrl: "/storage", signingKey: secret("APP_KEY", inDemo: "sprintflow-dev-signing-key")))
    Mailer.useLog(path: mailLog) // in production: Mailer.useSmtp(...) or Mailer.useResend(...)
    try Mailer.defaultFrom("digest@sprintflow.io", name: "SprintFlow Digest")

    configureAuth()
    try seedRoles()
    registerBackgroundWork()
    registerAdmin(app.routes)
    // /_lyn/admin: open on this machine in development, and in production only with a password
    if !Env.isProduction() || Env.get("ADMIN_PASSWORD") != nil { try app.enableAdmin(AdminPanelConfig(title: "SprintFlow Admin", requireLogin: Env.isProduction())) }
}

let mailLog = "storage/mail.log"

private func configureAuth() {
    Auth.configure(
        table: "users", passwordColumn: "password_hash", identifierColumn: "email", loginRedirect: "/login",
        userLoader: { idOrEmail in
            (try? Db.query("SELECT * FROM users WHERE id = ? OR LOWER(email) = LOWER(?) LIMIT 1", [.string(idOrEmail), .string(idOrEmail)]))?.first
        },
        accountsLoader: { limit in
            ((try? Db.query("SELECT * FROM users ORDER BY id LIMIT ?", [.int(Int64(limit))])) ?? []).map { Auth.stripPassword($0) }
        },
        sessionUserResolver: {
            if let id = Session.get("kanban_uid")?.intValue { return try? Db.table("users").where("id", id).first().map { Auth.stripPassword($0) } }
            // In the demo a visitor is the workspace's admin, until they sign out
            if Env.isProduction() || Session.get("kanban_signed_out")?.boolValue == true { return nil }
            return try? Db.table("users").where("role", "admin").orderBy("id").first().map { Auth.stripPassword($0) }
        }
    )
    Auth.defineGate("manage_board") { user, _ in ["admin", "lead"].contains(user["role"]?.stringValue) }
    Auth.defineGate("admin_workspace") { user, _ in user["role"]?.stringValue == "admin" }
}

/// Roles, groups and who is in them: what the permission="..." attributes and isAllowed() ask. Edit them in /_lyn/admin.
private func seedRoles() throws {
    guard Permissions.allRoles().isEmpty else { return }
    let roles: [(slug: String, name: String, about: String, may: [String], group: (name: String, slug: String, about: String)?)] = [
        ("admin", "Administrator", "Full workspace access", ["*"], ("Workspace Admins", "workspace_admins", "Administrators")),
        ("lead", "Team Lead", "Manage board columns, tasks, insights, and team", [
            "tasks.create", "tasks.edit", "tasks.delete", "board.manage_columns", "insights.view", "insights.export_csv", "insights.run_cron", "users.manage"
        ], ("Engineering Leads", "engineering_leads", "Team Leads")),
        ("member", "Workspace Member", "Create and edit tasks, view insights", ["tasks.create", "tasks.edit", "insights.view", "insights.export_csv"], ("Product & QA Team", "product_qa", "Members")),
        ("viewer", "Read-Only Viewer", "View insights only", ["insights.view"], nil)
    ]
    for r in roles {
        let role = try Permissions.createRole(name: r.name, slug: r.slug, description: r.about, permissions: r.may, isSystem: r.slug == "admin")
        guard let group = r.group else { continue }
        let members = try Db.table("users").where("role", r.slug).orderBy("id").get().compactMap { $0["id"]?.coercedString }
        _ = try Permissions.createUserGroup(name: group.name, slug: group.slug, description: group.about, roleIds: [role.id], memberIds: members)
    }
}

private func registerBackgroundWork() {
    // live() pages follow the tables they read, and the row of who is signed in (users:2); this says who may listen
    for table in ["projects", "columns", "sprints", "tasks", "users", "users:{id}", "task_comments", "task_attachments", "activities", "_lyn_job_progress"] {
        Live.channel(table) { user, _ in user != nil }
    }

    Queue.register("auto_balance_sprint") { payload, job in try Jobs.runAutoBalanceJob(payload: payload, job: job) }
    Queue.register("export_project_csv") { payload, job in try Jobs.runExportCsvJob(payload: payload, job: job) }

    Schedule.call("prune-live-events", expression: "0 * * * *", description: "Prune expired realtime live() cursor events") {
        Live.prune(olderThanSeconds: 3600)
    }.withoutOverlapping()
    Schedule.call("overdue-task-audit", expression: "30 8 * * 1-5", description: "Log weekday morning overdue-task audit") {
        let rows = try Db.query("SELECT COUNT(*) AS c FROM tasks t JOIN columns c ON c.id = t.column_id WHERE c.is_done = 0 AND t.due_date <> '' AND t.due_date < ?", [.string(formatDate(Date()))])
        Board.logActivity(projectId: 1, taskId: nil, actor: "Cron Scheduler", action: "cron_check", summary: "Scheduled overdue audit found \(asInt(rows.first?["c"])) task(s) past due date")
    }.withoutOverlapping()
}
