import Foundation
import LynSwift

/// Runs once, before the first request (and before `queue:work` and `schedule:run`).
func bootstrap(_ app: LynApp) throws {
    try Migrator.migrate(directory: "database/migrations")
    try Queue.ensureTables()
    try seedIfEmpty()
    Storage.register("local", disk: try LocalDisk(root: "storage", baseUrl: "/storage", signingKey: secret("APP_KEY", inDemo: "shiftgrid-dev-signing-key")))

    configureAuth()

    // live() pages follow the tables they read, and the row of who is signed in (employees:3); this says who may listen
    for table in ["shifts", "swap_requests", "time_off", "employees", "employees:{id}", "departments", "audit_logs", "_lyn_job_progress"] {
        Live.channel(table) { user, _ in user != nil }
    }

    Queue.register("auto_schedule_week") { payload, job in try Jobs.runAutoScheduleJob(payload: payload, job: job) }
    Queue.register("export_payroll_csv") { payload, job in try Jobs.runPayrollExportJob(payload: payload, job: job) }
    Schedule.call("prune-live-events", expression: "0 * * * *", description: "Prune expired realtime live() cursor events") {
        Live.prune(olderThanSeconds: 3600)
    }.withoutOverlapping()

    // /_lyn/admin (its panels are in ui/api/admin.lyns): open on this machine in development, and in production only with a password
    Admin.group("Roster Overview", icon: "dashboard", order: 1, description: "ShiftGrid health and the weekly budget forecast.")
    if !Env.isProduction() || Env.get("ADMIN_PASSWORD") != nil { try app.enableAdmin(AdminPanelConfig(title: "ShiftGrid Admin", requireLogin: Env.isProduction())) }
}

private func configureAuth() {
    Auth.configure(
        table: "employees", passwordColumn: "password_hash", identifierColumn: "email", loginRedirect: "/login",
        userLoader: { idOrEmail in
            (try? Db.query("SELECT * FROM employees WHERE id = ? OR LOWER(email) = LOWER(?) LIMIT 1", [.string(idOrEmail), .string(idOrEmail)]))?.first
        },
        accountsLoader: { limit in
            ((try? Db.query("SELECT * FROM employees ORDER BY id LIMIT ?", [.int(Int64(limit))])) ?? []).map { Auth.stripPassword($0) }
        },
        sessionUserResolver: {
            if let id = Session.get("roster_uid")?.intValue { return try? Db.table("employees").where("id", id).where("active", 1).first().map { Auth.stripPassword($0) } }
            // In the demo a visitor is the operations manager, until they sign out
            if Env.isProduction() || Session.get("roster_signed_out")?.boolValue == true { return nil }
            return try? Db.table("employees").where("role", "manager").orderBy("id").first().map { Auth.stripPassword($0) }
        }
    )
    Auth.defineGate("manage_roster") { user, _ in ["manager", "lead"].contains(user["role"]?.stringValue) }
}
