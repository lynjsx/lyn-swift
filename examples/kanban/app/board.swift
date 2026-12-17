import Foundation
import LynSwift

/// The board: what it reads from the database, and what changes it.
enum Board {
    static func logActivity(projectId: Int, taskId: Int?, actor: String, action: String, summary: String) {
        let now = unixTime()
        _ = try? Db.execute(
            "INSERT INTO activities (project_id, task_id, actor_name, action, summary, created_at) VALUES (?, ?, ?, ?, ?, ?)",
            [.int(Int64(projectId)), taskId.map { .int(Int64($0)) } ?? .null, .string(actor), .string(action), .string(summary), .int(now)]
        )
        Live.publish(channel: "activities")
    }

    static func moveTask(taskId: Int, targetColumnId: Int, beforeTaskId: Int, actorName: String) throws -> [String: LynValue] {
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
        let now = unixTime()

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

    static func task(_ id: Int) throws -> [String: LynValue] {
        guard let row = try Db.table("tasks").where("id", id).first() else { throw RpcError("Task not found", status: 404) }
        return row
    }

    static func log(_ user: [String: LynValue], _ action: String, _ task: [String: LynValue], _ summary: String) {
        logActivity(projectId: asInt(task["project_id"], default: 1), taskId: task["id"]?.intValue, actor: user["name"]?.stringValue ?? "Member", action: action, summary: summary)
    }

    static func createTask(projectId: Int, columnId: Int, title: String, sprintId: Int, by user: [String: LynValue]) throws -> CreatedTask {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try validate(["title": .string(name)], ["title": "required|min:2|max:180"])
        var id = 0, code = ""
        try Db.transaction(immediate: true) {
            guard let project = try Db.table("projects").where("id", projectId).first() else { throw RpcError("Project not found", status: 404) }
            let number = asInt(project["next_seq"], default: 101)
            code = "\(project["code"]?.stringValue ?? "SFL")-\(number)"
            try Db.execute("UPDATE projects SET next_seq = ? WHERE id = ?", [.int(Int64(number + 1)), .int(Int64(projectId))])
            let last = try Db.query("SELECT COALESCE(MAX(position), 0) AS p FROM tasks WHERE column_id = ?", [.int(Int64(columnId))]).first?["p"]
            id = try Db.insertGetId(
                "INSERT INTO tasks (project_id, column_id, sprint_id, code, title, reporter_id, position, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                [.int(Int64(projectId)), .int(Int64(columnId)), sprintId > 0 ? .int(Int64(sprintId)) : .null, .string(code), .string(name), user["id"] ?? .null, .int(Int64(asInt(last) + 10)), .int(unixTime()), .int(unixTime())]
            )
        }
        logActivity(projectId: projectId, taskId: id, actor: user["name"]?.stringValue ?? "Member", action: "created_task", summary: "Created \(code): \(name)")
        Live.publish(channel: "tasks")
        return CreatedTask(id: id, code: code)
    }

    static func checklist(_ task: [String: LynValue]) throws -> [ChecklistItem] {
        try LynJson.decode(LynValue.parseJSON(task["checklist_json"]?.stringValue ?? "[]"))
    }

    static func saveChecklist(_ taskId: Int, _ items: [ChecklistItem]) throws -> [ChecklistItem] {
        try Db.execute("UPDATE tasks SET checklist_json = ?, updated_at = ? WHERE id = ?", [.string(LynJson.encode(items).toJSONString()), .int(unixTime()), .int(Int64(taskId))])
        Live.publish(channel: "tasks")
        return items
    }

    /// Starting a sprint completes the active one; completing one moves its unfinished tasks to the next planned sprint, or to the backlog.
    static func transitionSprint(_ id: Int, to status: String, by user: [String: LynValue]) throws -> SprintChange {
        guard ["active", "completed"].contains(status) else { throw RpcError("A sprint can be started or completed.", status: 422) }
        guard let sprint = try Db.table("sprints").where("id", id).first() else { throw RpcError("Sprint not found", status: 404) }
        let project = asInt(sprint["project_id"], default: 1)
        var rolled = 0
        try Db.transaction(immediate: true) {
            if status == "active" { try Db.execute("UPDATE sprints SET status = 'completed' WHERE project_id = ? AND status = 'active'", [.int(Int64(project))]) }
            try Db.execute("UPDATE sprints SET status = ? WHERE id = ?", [.string(status), .int(Int64(id))])
            guard status == "completed" else { return }
            let next = try Db.query("SELECT id FROM sprints WHERE project_id = ? AND status = 'planned' ORDER BY id LIMIT 1", [.int(Int64(project))]).first?["id"]
            let unfinished = try Db.query("SELECT t.id FROM tasks t JOIN columns c ON c.id = t.column_id WHERE t.sprint_id = ? AND c.is_done = 0", [.int(Int64(id))])
            rolled = unfinished.count
            for row in unfinished { try Db.execute("UPDATE tasks SET sprint_id = ? WHERE id = ?", [next ?? .null, row["id"] ?? .null]) }
        }
        logActivity(
            projectId: project, taskId: nil, actor: user["name"]?.stringValue ?? "Lead", action: "sprint_transition",
            summary: "Marked \(sprint["name"]?.stringValue ?? "Sprint") as \(status)" + (rolled > 0 ? " (rolled over \(rolled) unfinished task(s))" : "")
        )
        Live.publish(channel: "sprints")
        Live.publish(channel: "tasks")
        return SprintChange(status: status, rolledOver: rolled)
    }

    static func start(_ job: String, _ projectId: Int, by user: [String: LynValue]) throws -> StartedJob {
        let id = try Queue.dispatch(job, payload: ["project_id": .int(Int64(projectId)), "actor": user["name"] ?? "Member"], queue: "default", owner: user["id"]?.coercedString)
        return StartedJob(jobId: Int(id))
    }

    // MARK: - Queries & Data Loaders

    static func requireUser() throws -> [String: LynValue] {
        guard let u = Auth.user() else { throw RpcError("Please sign in first.", status: 401) }
        return u
    }

    static func requireLead() throws -> [String: LynValue] {
        let u = try requireUser()
        guard Auth.can("manage_board", user: u) else { throw RpcError("Team Lead or Admin permission required.", status: 403) }
        return u
    }

    static func demoUsers() -> [[String: LynValue]] {
        ((try? Db.query("SELECT * FROM users ORDER BY id ASC")) ?? []).map { Auth.stripPassword($0) }
    }

    static func listProjects() -> [[String: LynValue]] {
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

    static func loadKanbanBoard(projectCode: String = "SFL") -> [String: LynValue] {
        let allProjects = listProjects()
        let project = allProjects.first(where: { ($0["code"]?.stringValue ?? "").uppercased() == projectCode.uppercased() }) ?? allProjects.first ?? [:]
        let pid = project["id"]?.intValue ?? 1
        let today = formatDate(Date())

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
            m["assignee_initials"] = .string(uName.isEmpty ? "" : initials(uName))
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

    static func projectMetricsData(projectCode: String = "SFL") -> [String: LynValue]? {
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

    static func getTaskDetail(taskId: Int) throws -> [String: LynValue] {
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
                ("at", .string(formatShortDateTime(r["created_at"]?.int64Value ?? 0)))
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

    static func loadSprintsOverview(projectCode: String = "SFL") -> [String: LynValue] {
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

    static func loadTeamWorkload() -> [String: LynValue] {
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
        let logText = (try? String(contentsOfFile: mailLog, encoding: .utf8)) ?? ""
        let blocks = logText.components(separatedBy: "---- MAIL ----").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return [
            "members": .array(members),
            "unassignedCount": .int(Int64(unassignedCount)),
            "unassignedPts": .int(Int64(unassignedPts)),
            "sentDigestsCount": .int(Int64(blocks.count)),
            "lastDigest": .string(blocks.last ?? "No sprint workload digests queued yet. Click \"Queue Digest Email\" above to send one.")
        ]
    }

    /// The signed-in user's own jobs, newest first.
    static func myRecentJobs(limit: Int = 8) -> [LynValue] {
        guard let me = Auth.id() else { return [] }
        let rows = (try? Db.query("SELECT job_id FROM _lyn_job_progress WHERE owner = ? ORDER BY updated_at DESC LIMIT ?", [.string(me), .int(Int64(limit))])) ?? []
        return rows.compactMap { $0["job_id"]?.intValue }.compactMap(jobState)
    }

    /// How far a job is, with what it left as its result.
    static func jobState(_ jobId: Int) -> LynValue? {
        guard var row = Queue.jobProgress(Int64(jobId)) else { return nil }
        if let text = row["result"]?.stringValue { row["result"] = (try? LynValue.parseJSON(text)) ?? .null }
        return .object(row)
    }

    static func loadInsights(projectCode: String = "SFL") -> [String: LynValue] {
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
                ("at", .string(formatShortDateTime(a["created_at"]?.int64Value ?? 0)))
            ])
        }
        let scheds: [LynValue] = Schedule.list().map { s in
            .object([
                ("name", .string(s.name)),
                ("expression", .string(s.cron.expression)),
                ("description", .string(s.description)),
                ("nextRun", .string(s.cron.nextRunDate().map { formatDateTime(Int64($0.timeIntervalSince1970)) } ?? "never"))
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
}
