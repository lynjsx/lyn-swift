import Foundation
import LynSwift

/// Background jobs: bootstrap.swift registers them, `lyns queue:work` (or `dist/app queue:work`) runs them.
enum Jobs {
    static func runAutoBalanceJob(payload: [String: LynValue], job: JobContext) throws {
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
        let now = unixTime()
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
        Board.logActivity(projectId: projectId, taskId: nil, actor: actor, action: "auto_balance", summary: summary)
        Live.publish(channel: "tasks")
        job.progress(100, message: summary, result: .object([
            "assigned": .int(Int64(assignments.count)),
            "projectId": .int(Int64(projectId)),
            "assignments": .array(assignments.map { .string($0) }),
            "summary": .string(summary)
        ]))
    }

    static func runExportCsvJob(payload: [String: LynValue], job: JobContext) throws {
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
            csv += Csv.line([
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
            ])
        }

        let relPath = "exports/project_\(code.lowercased())_job_\(job.id).csv"
        try Storage.disk("local").put(relPath, data: Data(csv.utf8))
        let downloadUrl = "/api/exports/\(job.id)/download"
        let summary = "Exported \(rows.count) task(s) for \(code) to CSV."
        Board.logActivity(projectId: projectId, taskId: nil, actor: actor, action: "export_csv", summary: summary)
        job.progress(100, message: summary, result: .object([
            "projectCode": .string(code),
            "rows": .int(Int64(rows.count)),
            "storagePath": .string(relPath),
            "downloadUrl": .string(downloadUrl),
            "summary": .string(summary)
        ]))
    }
}
