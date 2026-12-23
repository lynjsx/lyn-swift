import Foundation
import LynSwift

/// The week's schedule: its calendar, the rules for a shift, and what the pages read from the database.
enum Roster {
    static let minRestHours: Double = 10.0
    static let overtimeMultiplier: Double = 1.5

    // MARK: - Calendar & Compliance Helpers

    static func parseDate(_ iso: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: iso)
    }

    static func mondayOf(_ iso: String? = nil) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let base = iso.flatMap { $0.isEmpty ? nil : parseDate($0) } ?? Date()
        let comps = cal.dateComponents([.year, .month, .day, .weekday], from: base)
        let midnight = cal.date(from: DateComponents(year: comps.year, month: comps.month, day: comps.day)) ?? base
        let weekday = comps.weekday ?? 2 // 1=Sun, 2=Mon..7=Sat
        let delta = weekday == 1 ? -6 : (2 - weekday)
        let mon = cal.date(byAdding: .day, value: delta, to: midnight) ?? midnight
        return formatDate(mon)
    }

    static func shiftWeek(_ monday: String, deltaWeeks: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let base = parseDate(monday) ?? Date()
        let next = cal.date(byAdding: .day, value: deltaWeeks * 7, to: base) ?? base
        return formatDate(next)
    }

    static func weekDays(_ monday: String) -> [[String: LynValue]] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let base = parseDate(monday) ?? Date()
        let today = formatDate(Date())
        let dows = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let f = DateFormatter()
        f.calendar = cal; f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = cal.timeZone; f.dateFormat = "MMM d"
        return (0..<7).map { i in
            let d = cal.date(byAdding: .day, value: i, to: base) ?? base
            let iso = formatDate(d)
            return [
                "date": .string(iso),
                "dow": .string(dows[i]),
                "label": .string(f.string(from: d)),
                "isToday": .bool(iso == today),
                "isWeekend": .bool(i >= 5)
            ]
        }
    }

    static func weekRangeLabel(_ monday: String) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = parseDate(monday) ?? Date()
        let end = cal.date(byAdding: .day, value: 6, to: start) ?? start
        let f1 = DateFormatter(); f1.calendar = cal; f1.locale = Locale(identifier: "en_US_POSIX"); f1.timeZone = cal.timeZone; f1.dateFormat = "MMM d"
        let f2 = DateFormatter(); f2.calendar = cal; f2.locale = Locale(identifier: "en_US_POSIX"); f2.timeZone = cal.timeZone; f2.dateFormat = "MMM d, yyyy"
        return "\(f1.string(from: start)) – \(f2.string(from: end))"
    }

    static func sundayOf(_ monday: String) -> String { weekDays(monday).last?["date"]?.stringValue ?? monday }

    static func isTime(_ text: String) -> Bool { text.wholeMatch(of: /([01]\d|2[0-3]):[0-5]\d/) != nil }

    static func timeToMins(_ hhmm: String) -> Int {
        let parts = hhmm.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return 0 }
        return h * 60 + m
    }

    static func shiftInterval(workDate: String, startTime: String, endTime: String) -> (start: Double, end: Double) {
        let base = parseDate(workDate)?.timeIntervalSince1970 ?? 0
        let sMin = timeToMins(startTime)
        var eMin = timeToMins(endTime)
        if eMin <= sMin { eMin += 1440 }
        return (base + Double(sMin) * 60.0, base + Double(eMin) * 60.0)
    }

    static func paidHours(startTime: String, endTime: String, breakMins: Int) -> Double {
        let sMin = timeToMins(startTime)
        var eMin = timeToMins(endTime)
        if eMin <= sMin { eMin += 1440 }
        let net = max(0, (eMin - sMin) - max(0, breakMins))
        return round2(Double(net) / 60.0)
    }

    static func checkConflicts(
        employeeId: Int,
        workDate: String,
        startTime: String,
        endTime: String,
        breakMins: Int = 30,
        ignoreShiftId: Int = 0
    ) -> (hard: [String], warnings: [String], hours: Double) {
        let hrs = paidHours(startTime: startTime, endTime: endTime, breakMins: breakMins)
        guard employeeId > 0 else { return ([], [], hrs) }
        var hard: [String] = []
        var warnings: [String] = []
        guard let emp = (try? Db.query("SELECT * FROM employees WHERE id = ?", [.int(Int64(employeeId))]))?.first else {
            return (["Employee not found."], [], hrs)
        }
        if (emp["active"]?.intValue ?? 0) != 1 {
            hard.append("\(emp["name"]?.stringValue ?? "Employee") is inactive and cannot be scheduled.")
        }
        // Approved PTO hard conflict
        let ptoRows = (try? Db.query(
            "SELECT * FROM time_off WHERE employee_id = ? AND status = 'approved' AND start_date <= ? AND end_date >= ?",
            [.int(Int64(employeeId)), .string(workDate), .string(workDate)]
        )) ?? []
        if let pto = ptoRows.first {
            hard.append("Approved \( (pto["type"]?.stringValue ?? "PTO").uppercased() ) on \(workDate) (\(pto["start_date"]?.stringValue ?? "")–\(pto["end_date"]?.stringValue ?? "")).")
        }
        // Adjacent shifts [workDate - 1, workDate + 1]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let wd = parseDate(workDate) ?? Date()
        let prevD = formatDate(cal.date(byAdding: .day, value: -1, to: wd) ?? wd)
        let nextD = formatDate(cal.date(byAdding: .day, value: 1, to: wd) ?? wd)
        let cand = shiftInterval(workDate: workDate, startTime: startTime, endTime: endTime)
        let near = (try? Db.query(
            "SELECT * FROM shifts WHERE employee_id = ? AND work_date >= ? AND work_date <= ? AND id <> ?",
            [.int(Int64(employeeId)), .string(prevD), .string(nextD), .int(Int64(ignoreShiftId))]
        )) ?? []
        for s in near {
            let swd = s["work_date"]?.stringValue ?? ""
            let st = s["start_time"]?.stringValue ?? "07:00"
            let et = s["end_time"]?.stringValue ?? "15:30"
            let ex = shiftInterval(workDate: swd, startTime: st, endTime: et)
            if cand.start < ex.end && ex.start < cand.end {
                hard.append("Overlaps existing shift on \(swd) (\(st)–\(et)).")
            } else {
                let gapHrs = cand.start >= ex.end ? (cand.start - ex.end) / 3600.0 : (ex.start - cand.end) / 3600.0
                if gapHrs < minRestHours {
                    warnings.append(String(format: "Clopening rest gap is %.1fh (< %.0fh minimum) near %@ %@–%@.", gapHrs, minRestHours, swd, st, et))
                }
            }
        }
        // Weekly overtime warning
        let mon = mondayOf(workDate)
        let sun = formatDate(cal.date(byAdding: .day, value: 6, to: parseDate(mon) ?? wd) ?? wd)
        let weekShifts = (try? Db.query(
            "SELECT start_time, end_time, break_mins FROM shifts WHERE employee_id = ? AND work_date >= ? AND work_date <= ? AND id <> ?",
            [.int(Int64(employeeId)), .string(mon), .string(sun), .int(Int64(ignoreShiftId))]
        )) ?? []
        var totalH = hrs
        for s in weekShifts {
            totalH += paidHours(startTime: s["start_time"]?.stringValue ?? "07:00", endTime: s["end_time"]?.stringValue ?? "15:30", breakMins: s["break_mins"]?.intValue ?? 30)
        }
        let cap = Double(emp["max_hours_week"]?.intValue ?? 40)
        if totalH > cap {
            warnings.append(String(format: "Weekly total %.1fh exceeds %.0fh cap (+%.1fh at 1.5× overtime applies).", totalH, cap, totalH - cap))
        }
        return (hard, warnings, hrs)
    }

    static func holidaysFor(year: Int, country: String = "US") -> [[String: LynValue]] {
        let y = year > 2000 ? year : Calendar(identifier: .gregorian).component(.year, from: Date())
        let c = country.uppercased()
        var list: [(String, String)]
        switch c {
        case "PH":
            list = [("\(y)-01-01", "New Year's Day"), ("\(y)-04-09", "Araw ng Kagitingan"), ("\(y)-05-01", "Labor Day"), ("\(y)-06-12", "Independence Day"), ("\(y)-08-26", "National Heroes Day"), ("\(y)-11-30", "Bonifacio Day"), ("\(y)-12-25", "Christmas Day")]
        case "GB":
            list = [("\(y)-01-01", "New Year's Day"), ("\(y)-05-04", "Early May Bank Holiday"), ("\(y)-05-25", "Spring Bank Holiday"), ("\(y)-08-31", "Summer Bank Holiday"), ("\(y)-12-25", "Christmas Day")]
        default:
            list = [("\(y)-01-01", "New Year's Day"), ("\(y)-01-19", "MLK Jr. Day"), ("\(y)-05-25", "Memorial Day"), ("\(y)-06-19", "Juneteenth"), ("\(y)-07-04", "Independence Day"), ("\(y)-09-07", "Labor Day"), ("\(y)-11-26", "Thanksgiving"), ("\(y)-12-25", "Christmas Day")]
        }
        let mon = mondayOf()
        let curWeek = weekDays(mon).compactMap { $0["date"]?.stringValue }
        let hasInCurWeek = list.contains { curWeek.contains($0.0) }
        if !hasInCurWeek, curWeek.count > 2, curWeek[2].hasPrefix("\(y)-") {
            list.append((curWeek[2], "Facility Safety Day (1.5×)"))
        }
        return list.map { ["date": .string($0.0), "localName": .string($0.1), "name": .string($0.1)] }
    }

    // MARK: - Changes

    /// The conflicts of a shift that exists, if this employee takes it.
    private static func conflicts(of shift: [String: LynValue], for employeeId: Int, on date: String? = nil) -> (hard: [String], warnings: [String], hours: Double) {
        checkConflicts(
            employeeId: employeeId, workDate: date ?? shift["work_date"]?.stringValue ?? "", startTime: shift["start_time"]?.stringValue ?? "07:00",
            endTime: shift["end_time"]?.stringValue ?? "15:30", breakMins: shift["break_mins"]?.intValue ?? 30, ignoreShiftId: date == nil ? shift["id"]?.intValue ?? 0 : 0
        )
    }

    static func claim(_ shiftId: Int, by me: [String: LynValue]) throws -> SavedShift {
        guard let shift = try Db.query("SELECT * FROM shifts WHERE id = ? AND employee_id IS NULL", [.int(Int64(shiftId))]).first else {
            throw RpcError("Open shift is no longer available.", status: 404)
        }
        let found = conflicts(of: shift, for: me["id"]?.intValue ?? 0)
        guard found.hard.isEmpty else { throw RpcError(found.hard.joined(separator: " "), status: 422) }
        let notes = [shift["notes"]?.stringValue ?? "", "[Claimed by \(me["name"]?.stringValue ?? "Staff")]"].filter { !$0.isEmpty }.joined(separator: " ")
        // (two people can press Claim at once: the first has it)
        guard try Db.execute("UPDATE shifts SET employee_id = ?, status = 'published', notes = ? WHERE id = ? AND employee_id IS NULL", [me["id"] ?? .null, .string(notes), .int(Int64(shiftId))]) == 1 else {
            throw RpcError("Open shift is no longer available.", status: 404)
        }
        audit(by: me, "claimed_shift", "Claimed open shift on \(shift["work_date"]?.stringValue ?? "") \(shift["start_time"]?.stringValue ?? "")–\(shift["end_time"]?.stringValue ?? "")")
        Live.publish(channel: "shifts")
        return SavedShift(id: shiftId, warnings: found.warnings)
    }

    /// Last week's shifts again, a week later, as drafts. Those that would break a rule are left out.
    static func copyPreviousWeek(to monday: String, by manager: [String: LynValue]) throws -> CopiedWeek {
        let before = shiftWeek(monday, deltaWeeks: -1)
        var copied = 0, skipped = 0
        try Db.transaction(immediate: true) {
            for shift in try Db.query("SELECT * FROM shifts WHERE work_date >= ? AND work_date <= ?", [.string(before), .string(sundayOf(before))]) {
                let date = shiftWeek(shift["work_date"]?.stringValue ?? before, deltaWeeks: 1), employee = shift["employee_id"]?.intValue ?? 0
                if employee > 0, !conflicts(of: shift, for: employee, on: date).hard.isEmpty { skipped += 1; continue }
                let same = ["employee_id", "department_id", "start_time", "end_time", "break_mins", "shift_type", "notes"].map { shift[$0] ?? .null }
                _ = try Db.insertGetId(
                    "INSERT INTO shifts (employee_id, department_id, start_time, end_time, break_mins, shift_type, notes, work_date, status) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    same + [.string(date), .string(employee > 0 ? "draft" : "open")]
                )
                copied += 1
            }
        }
        audit(by: manager, "copy_week", "Copied \(copied) shift(s) from \(before) to \(monday) (\(skipped) skipped)")
        Live.publish(channel: "shifts")
        return CopiedWeek(copied: copied, skipped: skipped)
    }

    /// An approved swap gives the shift to the colleague it names, or back to the open ones.
    static func reviewSwap(_ id: Int, _ decision: String, by manager: [String: LynValue]) throws -> Bool {
        _ = try validate(["decision": .string(decision)], ["decision": "required|in:approved,rejected"])
        guard let swap = try Db.table("swap_requests").where("id", id).first() else { throw RpcError("Swap request not found", status: 404) }
        let shiftId = swap["shift_id"] ?? .null, target = swap["target_employee_id"]?.intValue ?? 0
        if decision == "approved", target > 0, let shift = try Db.query("SELECT * FROM shifts WHERE id = ?", [shiftId]).first {
            let found = conflicts(of: shift, for: target)
            guard found.hard.isEmpty else { throw RpcError("Target conflict: \(found.hard.joined(separator: " "))", status: 422) }
        }
        try Db.transaction(immediate: true) {
            try Db.execute("UPDATE swap_requests SET status = ?, reviewed_by = ? WHERE id = ?", [.string(decision), manager["name"] ?? "Manager", .int(Int64(id))])
            guard decision == "approved" else { return }
            try Db.execute(
                "UPDATE shifts SET employee_id = ?, status = ?, notes = notes || ' [Swapped]' WHERE id = ?",
                [target > 0 ? .int(Int64(target)) : .null, .string(target > 0 ? "published" : "open"), shiftId]
            )
        }
        audit(by: manager, "review_swap", "\(decision.capitalized) swap request #\(id)")
        Live.publish(channel: "swap_requests")
        Live.publish(channel: "shifts")
        return true
    }

    static func start(_ job: String, _ week: String, by manager: [String: LynValue]) throws -> StartedJob {
        let monday = mondayOf(week)
        let id = try Queue.dispatch(job, payload: ["week": .string(monday), "actor": manager["name"] ?? "Manager"], queue: "default", owner: manager["id"]?.coercedString)
        return StartedJob(jobId: Int(id), week: monday)
    }

    // MARK: - What the pages read

    static func audit(actor: String, action: String, summary: String) {
        _ = try? Db.execute("INSERT INTO audit_logs (actor_name, action, summary, created_at) VALUES (?, ?, ?, ?)", [.string(actor), .string(action), .string(summary), .int(unixTime())])
        Live.publish(channel: "audit_logs")
    }

    static func audit(by user: [String: LynValue], _ action: String, _ summary: String) {
        audit(actor: user["name"]?.stringValue ?? "Staff", action: action, summary: summary)
    }

    static func demoAccounts() -> [[String: LynValue]] {
        ((try? Db.query("SELECT * FROM employees WHERE active = 1 ORDER BY id ASC")) ?? []).map { Auth.stripPassword($0) }
    }

    static func requireUser() throws -> [String: LynValue] {
        guard let user = Auth.user() else { throw RpcError("Please sign in.", status: 401) }
        return user
    }

    static func requireManager() throws -> [String: LynValue] {
        guard let u = Auth.user(), Auth.can("manage_roster", user: u) else {
            throw RpcError("Manager or Lead permission required.", status: 403)
        }
        return u
    }
    static func pendingApprovalsCount() -> Int {
        let s = (try? Db.query("SELECT COUNT(*) AS c FROM swap_requests WHERE status = 'pending'").first?["c"]?.intValue) ?? 0
        let t = (try? Db.query("SELECT COUNT(*) AS c FROM time_off WHERE status = 'pending'").first?["c"]?.intValue) ?? 0
        return s + t
    }

    /// A week: its shifts, the open ones, how many are missing, and the totals. What it costs is for managers and leads:
    /// in a week that one person works, the cost says what that person earns.
    static func listWeekRoster(week rawWeek: String = "", isManager: Bool) -> [String: LynValue] {
        let mon = mondayOf(rawWeek)
        let days = weekDays(mon)
        let endIso = days.last?["date"]?.stringValue ?? mon
        let year = Int(mon.prefix(4)) ?? 2026
        let depts = (try? Db.query("SELECT * FROM departments ORDER BY id ASC")) ?? []
        var deptById: [Int: [String: LynValue]] = [:]
        var dailyTarget = 0
        for d in depts {
            if let id = d["id"]?.intValue { deptById[id] = d }
            dailyTarget += d["min_daily_staff"]?.intValue ?? 2
        }
        let emps = ((try? Db.query("SELECT * FROM employees WHERE active = 1 ORDER BY department_id ASC, name ASC")) ?? []).map { Auth.stripPassword($0) }
        let shifts = (try? Db.query("SELECT * FROM shifts WHERE work_date >= ? AND work_date <= ? ORDER BY work_date ASC, start_time ASC", [.string(mon), .string(endIso)])) ?? []
        let ptos = (try? Db.query("SELECT * FROM time_off WHERE status = 'approved' AND start_date <= ? AND end_date >= ?", [.string(endIso), .string(mon)])) ?? []

        var openByDate: [String: [LynValue]] = [:]
        var assignedByEmpDate: [String: [LynValue]] = [:]
        var hoursByEmp: [Int: Double] = [:]
        var assignedByDate: [String: Int] = [:]
        var openCountByDate: [String: Int] = [:]
        var assignedTotal = 0, openTotal = 0, draftTotal = 0, publishedTotal = 0

        for sh in shifts {
            var m = sh
            let did = sh["department_id"]?.intValue ?? 0
            let dep = deptById[did]
            let hrs = paidHours(startTime: sh["start_time"]?.stringValue ?? "07:00", endTime: sh["end_time"]?.stringValue ?? "15:30", breakMins: sh["break_mins"]?.intValue ?? 30)
            m["dept_code"] = dep?["code"] ?? .string("")
            m["dept_color"] = dep?["color"] ?? .string("#6366f1")
            m["hours"] = .double(hrs)
            let wd = sh["work_date"]?.stringValue ?? mon
            if let eid = sh["employee_id"]?.intValue, eid > 0 {
                assignedTotal += 1
                if sh["status"]?.stringValue == "published" { publishedTotal += 1 } else { draftTotal += 1 }
                assignedByEmpDate["\(eid):\(wd)", default: []].append(.object(m))
                hoursByEmp[eid, default: 0] += hrs
                assignedByDate[wd, default: 0] += 1
            } else {
                openTotal += 1
                openByDate[wd, default: []].append(.object(m))
                openCountByDate[wd, default: 0] += 1
            }
        }

        var totalHours = 0.0, totalOvertime = 0.0, totalCost = 0.0
        let enrichedEmps: [LynValue] = emps.map { emp in
            var m = emp
            let eid = emp["id"]?.intValue ?? 0
            let did = emp["department_id"]?.intValue ?? 0
            let dep = deptById[did]
            let hrs = round2(hoursByEmp[eid] ?? 0)
            let cap = Double(emp["max_hours_week"]?.intValue ?? 40)
            let rate = emp["hourly_rate"]?.doubleValue ?? 28.0
            let ot = round2(max(0, hrs - cap))
            let cost = round2(min(hrs, cap) * rate + ot * rate * overtimeMultiplier)
            totalHours += hrs; totalOvertime += ot; totalCost += cost

            var empShifts = OrderedMap()
            var empOff = OrderedMap()
            for d in days {
                let iso = d["date"]?.stringValue ?? ""
                empShifts[iso] = .array(assignedByEmpDate["\(eid):\(iso)"] ?? [])
                if let pto = ptos.first(where: { $0["employee_id"]?.intValue == eid && ($0["start_date"]?.stringValue ?? "") <= iso && ($0["end_date"]?.stringValue ?? "") >= iso }) {
                    empOff[iso] = pto["type"] ?? .string("pto")
                }
            }
            m["dept_code"] = dep?["code"] ?? .string("")
            m["dept_name"] = dep?["name"] ?? .string("")
            m["dept_color"] = dep?["color"] ?? .string("#6366f1")
            m["week_hours"] = .double(hrs)
            m["overtime_hours"] = .double(ot)
            m["week_cost"] = .double(cost)
            m["util_pct"] = .int(Int64(cap > 0 ? Int((hrs / cap * 100.0).rounded()) : 0))
            m["shifts"] = .object(empShifts)
            m["off"] = .object(empOff)
            return .object(m)
        }

        var openMap = OrderedMap()
        let coverage: [LynValue] = days.map { d in
            let iso = d["date"]?.stringValue ?? ""
            openMap[iso] = .array(openByDate[iso] ?? [])
            let a = assignedByDate[iso] ?? 0
            let o = openCountByDate[iso] ?? 0
            return .object([
                ("date", .string(iso)), ("dow", d["dow"] ?? .string("")), ("label", d["label"] ?? .string("")),
                ("assigned", .int(Int64(a))), ("open", .int(Int64(o))),
                ("target", .int(Int64(dailyTarget))), ("shortfall", .int(Int64(max(0, dailyTarget - a))))
            ])
        }

        return [
            "isManager": .bool(isManager),
            "week": .string(mon), "year": .int(Int64(year)),
            "prevWeek": .string(shiftWeek(mon, deltaWeeks: -1)),
            "nextWeek": .string(shiftWeek(mon, deltaWeeks: 1)),
            "weekLabel": .string(weekRangeLabel(mon)),
            "days": .array(days.map { .object($0) }),
            "departments": .array(depts.map { .object($0) }),
            "employees": .array(enrichedEmps),
            "openShifts": .object(openMap),
            "coverage": .array(coverage),
            "summary": .object([
                ("assigned", .int(Int64(assignedTotal))), ("open", .int(Int64(openTotal))),
                ("draft", .int(Int64(draftTotal))), ("published", .int(Int64(publishedTotal))),
                ("hours", .double(round2(totalHours))),
                ("overtime", .double(round2(totalOvertime))),
                ("cost", isManager ? .double(round2(totalCost)) : .null)
            ])
        ]
    }

    static func forecastData(week rawWeek: String = "", isManager: Bool) -> [String: LynValue] {
        let roster = listWeekRoster(week: rawWeek, isManager: isManager)
        let depts = roster["departments"]?.arrayValue ?? []
        let totalBudget = depts.reduce(0.0) { $0 + ($1["weekly_budget"]?.doubleValue ?? 0) }
        let summary = roster["summary"]?.dictionaryValue ?? [:]
        let cost = summary["cost"]?.doubleValue ?? 0
        let emps = roster["employees"]?.arrayValue ?? []
        let otEmps = emps.filter { ($0["overtime_hours"]?.doubleValue ?? 0) > 0 }.count
        let cov = roster["coverage"]?.arrayValue ?? []
        let understaffed = cov.filter { ($0["shortfall"]?.intValue ?? 0) > 0 }.count
        return [
            "week": roster["week"] ?? .string(""),
            "weekLabel": roster["weekLabel"] ?? .string(""),
            "totalBudget": .double(round2(totalBudget)),
            "projectedCost": isManager ? .double(round2(cost)) : .null,
            "budgetPct": isManager ? .int(Int64(totalBudget > 0 ? Int((cost / totalBudget * 100.0).rounded()) : 0)) : .null,
            "overtimeHours": summary["overtime"] ?? .double(0),
            "overtimeEmployees": .int(Int64(otEmps)),
            "openCount": summary["open"] ?? .int(0),
            "draftCount": summary["draft"] ?? .int(0),
            "publishedCount": summary["published"] ?? .int(0),
            "understaffedDays": .int(Int64(understaffed)),
            "daily": .array(cov)
        ]
    }

    static func listRequests() -> [String: LynValue] {
        let swaps = (try? Db.query("""
            SELECT sr.*, s.work_date, s.start_time, s.end_time, d.code AS dept_code, d.color AS dept_color,
                   r.name AS requester_name, COALESCE(t.name, 'Open Pool') AS target_name
            FROM swap_requests sr
            JOIN shifts s ON s.id = sr.shift_id
            JOIN departments d ON d.id = s.department_id
            JOIN employees r ON r.id = sr.requester_id
            LEFT JOIN employees t ON t.id = sr.target_employee_id
            ORDER BY sr.created_at DESC LIMIT 40
        """)) ?? []
        let ptos = (try? Db.query("""
            SELECT toff.*, e.name AS employee_name, d.code AS dept_code
            FROM time_off toff
            JOIN employees e ON e.id = toff.employee_id
            JOIN departments d ON d.id = e.department_id
            ORDER BY toff.created_at DESC LIMIT 40
        """)) ?? []
        let meId = Auth.user()?["id"]?.intValue ?? 0
        let today = formatDate(Date())
        let myShifts = (try? Db.query("""
            SELECT s.*, d.code AS dept_code FROM shifts s JOIN departments d ON d.id = s.department_id
            WHERE s.employee_id = ? AND s.work_date >= ? ORDER BY s.work_date ASC, s.start_time ASC LIMIT 20
        """, [.int(Int64(meId)), .string(today)])) ?? []
        return [
            "isManager": .bool(Auth.can("manage_roster")),
            "swaps": .array(swaps.map { .object($0) }),
            "timeOff": .array(ptos.map { .object($0) }),
            "myShifts": .array(myShifts.map { .object($0) }),
            "employees": .array(demoAccounts().map { .object($0) }),
            "pendingCount": .int(Int64(pendingApprovalsCount()))
        ]
    }

    static func listStaffDirectory() -> [String: LynValue] {
        // F-4: hourly pay rate is manager/lead-only. For other staff the real
        // value never leaves the server (zeroed below; the UI also hides it).
        let isManager = Auth.can("manage_roster")
        let mon = mondayOf()
        let endIso = weekDays(mon).last?["date"]?.stringValue ?? mon
        let depts = (try? Db.query("SELECT * FROM departments ORDER BY id ASC")) ?? []
        var deptById: [Int: [String: LynValue]] = [:]
        for d in depts { if let id = d["id"]?.intValue { deptById[id] = d } }
        let emps = ((try? Db.query("SELECT * FROM employees ORDER BY active DESC, department_id ASC, name ASC")) ?? []).map { Auth.stripPassword($0) }
        let shifts = (try? Db.query("SELECT employee_id, start_time, end_time, break_mins FROM shifts WHERE employee_id IS NOT NULL AND work_date >= ? AND work_date <= ?", [.string(mon), .string(endIso)])) ?? []
        var hrsMap: [Int: Double] = [:]
        for s in shifts {
            if let eid = s["employee_id"]?.intValue {
                hrsMap[eid, default: 0] += paidHours(startTime: s["start_time"]?.stringValue ?? "07:00", endTime: s["end_time"]?.stringValue ?? "15:30", breakMins: s["break_mins"]?.intValue ?? 30)
            }
        }
        let enriched: [LynValue] = emps.map { emp in
            var m = emp
            if !isManager { m["hourly_rate"] = .double(0) } // F-4: redact pay for non-managers
            let eid = emp["id"]?.intValue ?? 0
            let dep = deptById[emp["department_id"]?.intValue ?? 0]
            let hrs = round2(hrsMap[eid] ?? 0)
            let cap = Double(emp["max_hours_week"]?.intValue ?? 40)
            let skills = (emp["skills"]?.stringValue ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            m["dept_code"] = dep?["code"] ?? .string("")
            m["dept_name"] = dep?["name"] ?? .string("")
            m["dept_color"] = dep?["color"] ?? .string("#6366f1")
            m["week_hours"] = .double(hrs)
            m["util_pct"] = .int(Int64(cap > 0 ? Int((hrs / cap * 100.0).rounded()) : 0))
            m["skill_list"] = .array(skills.map { .string($0) })
            m["active"] = .bool((emp["active"]?.intValue ?? 1) != 0)
            return .object(m)
        }
        return [
            "isManager": .bool(isManager),
            "weekLabel": .string(weekRangeLabel(mon)),
            "departments": .array(depts.map { .object($0) }),
            "employees": .array(enriched)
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

    static func getAnalytics(week rawWeek: String = "") -> [String: LynValue] {
        let roster = listWeekRoster(week: rawWeek, isManager: true)
        let depts = roster["departments"]?.arrayValue ?? []
        let emps = roster["employees"]?.arrayValue ?? []
        let deptRows: [LynValue] = depts.map { d in
            let did = d["id"]?.intValue ?? 0
            let dEmps = emps.filter { $0["department_id"]?.intValue == did }
            let cost = dEmps.reduce(0.0) { $0 + ($1["week_cost"]?.doubleValue ?? 0) }
            let hrs = dEmps.reduce(0.0) { $0 + ($1["week_hours"]?.doubleValue ?? 0) }
            let ot = dEmps.reduce(0.0) { $0 + ($1["overtime_hours"]?.doubleValue ?? 0) }
            let budget = d["weekly_budget"]?.doubleValue ?? 4000
            return .object([
                ("id", .int(Int64(did))), ("code", d["code"] ?? .string("")), ("name", d["name"] ?? .string("")),
                ("color", d["color"] ?? .string("#6366f1")), ("budget", .double(budget)),
                ("cost", .double(round2(cost))), ("hours", .double(round2(hrs))),
                ("overtime", .double(round2(ot))), ("staffCount", .int(Int64(dEmps.count))),
                ("pct", .int(Int64(budget > 0 ? Int((cost / budget * 100.0).rounded()) : 0)))
            ])
        }
        var otList: [LynValue] = []
        for e in emps {
            if (e["overtime_hours"]?.doubleValue ?? 0) > 0 {
                var item = OrderedMap()
                item["name"] = e["name"] ?? .string("")
                item["dept_code"] = e["dept_code"] ?? .string("")
                item["hours"] = e["week_hours"] ?? .double(0)
                item["cap"] = e["max_hours_week"] ?? .int(40)
                item["overtime"] = e["overtime_hours"] ?? .double(0)
                item["cost"] = e["week_cost"] ?? .double(0)
                otList.append(.object(item))
            }
        }
        let audits = (try? Db.query("SELECT * FROM audit_logs ORDER BY created_at DESC, id DESC LIMIT 15")) ?? []
        let auditList: [LynValue] = audits.map { a in
            .object([
                ("id", a["id"] ?? .int(0)), ("actor", a["actor_name"] ?? .string("")),
                ("action", a["action"] ?? .string("")), ("summary", a["summary"] ?? .string("")),
                ("time", .string(formatShortDateTime(a["created_at"]?.int64Value ?? 0)))
            ])
        }
        return [
            "week": roster["week"] ?? .string(""), "prevWeek": roster["prevWeek"] ?? .string(""),
            "nextWeek": roster["nextWeek"] ?? .string(""), "weekLabel": roster["weekLabel"] ?? .string(""),
            "summary": roster["summary"] ?? .object([:]), "departments": .array(deptRows),
            "overtimeList": .array(otList), "audit": .array(auditList), "jobs": .array(myRecentJobs(limit: 8))
        ]
    }
}
