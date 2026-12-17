import Foundation

/// Full-stack SQLite-backed backend engine for `examples/roster` (ShiftGrid),
/// matching `phpeir/examples/roster` 1:1 (6 tables, 5 departments, 12 employees, 46 shifts,
/// 3 time-off, 2 swaps, compliance engine [hard conflicts + 10h rest gap + 1.5x OT],
/// holidays, Queue auto-scheduler & payroll CSV export, 28 RPCs, 4 REST endpoints).
public enum RosterDemo {
    static let minRestHours: Double = 10.0
    static let overtimeMultiplier: Double = 1.5
    private static let state = Locked<(dataDir: String, exportDir: String)>(("", ""))

    public static func install(routes: RouteTable, projectDir: String) throws {
        let dataDir = Env.get("ROSTER_DATA_DIR") ?? (projectDir as NSString).appendingPathComponent("data")
        let exportDir = (dataDir as NSString).appendingPathComponent("exports")
        try FileManager.default.createDirectory(atPath: exportDir, withIntermediateDirectories: true)
        state.withLock { $0 = (dataDir, exportDir) }

        let dbPath = (dataDir as NSString).appendingPathComponent("roster.sqlite")
        _ = try Db.connect("sqlite:\(dbPath)")
        try migrateAndSeed()
        configureAuthAndLiveAndQueue()

        routes.clear()
        routes.navigationMode = "spa"
        registerEndpointsAndAdmin(routes: routes)
        registerRpcs()
        registerPages(routes: routes)
    }

    // MARK: - Calendar & Compliance Helpers

    public static func parseDate(_ iso: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: iso)
    }

    public static func mondayOf(_ iso: String? = nil) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let base = iso.flatMap { $0.isEmpty ? nil : parseDate($0) } ?? Date()
        let comps = cal.dateComponents([.year, .month, .day, .weekday], from: base)
        let midnight = cal.date(from: DateComponents(year: comps.year, month: comps.month, day: comps.day)) ?? base
        let weekday = comps.weekday ?? 2 // 1=Sun, 2=Mon..7=Sat
        let delta = weekday == 1 ? -6 : (2 - weekday)
        let mon = cal.date(byAdding: .day, value: delta, to: midnight) ?? midnight
        return DemoBootstrap.formatDate(mon)
    }

    public static func shiftWeek(_ monday: String, deltaWeeks: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let base = parseDate(monday) ?? Date()
        let next = cal.date(byAdding: .day, value: deltaWeeks * 7, to: base) ?? base
        return DemoBootstrap.formatDate(next)
    }

    public static func weekDays(_ monday: String) -> [[String: LynValue]] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let base = parseDate(monday) ?? Date()
        let today = DemoBootstrap.formatDate(Date())
        let dows = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let f = DateFormatter()
        f.calendar = cal; f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = cal.timeZone; f.dateFormat = "MMM d"
        return (0..<7).map { i in
            let d = cal.date(byAdding: .day, value: i, to: base) ?? base
            let iso = DemoBootstrap.formatDate(d)
            return [
                "date": .string(iso),
                "dow": .string(dows[i]),
                "label": .string(f.string(from: d)),
                "isToday": .bool(iso == today),
                "isWeekend": .bool(i >= 5)
            ]
        }
    }

    public static func weekRangeLabel(_ monday: String) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = parseDate(monday) ?? Date()
        let end = cal.date(byAdding: .day, value: 6, to: start) ?? start
        let f1 = DateFormatter(); f1.calendar = cal; f1.locale = Locale(identifier: "en_US_POSIX"); f1.timeZone = cal.timeZone; f1.dateFormat = "MMM d"
        let f2 = DateFormatter(); f2.calendar = cal; f2.locale = Locale(identifier: "en_US_POSIX"); f2.timeZone = cal.timeZone; f2.dateFormat = "MMM d, yyyy"
        return "\(f1.string(from: start)) – \(f2.string(from: end))"
    }

    public static func timeToMins(_ hhmm: String) -> Int {
        let parts = hhmm.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return 0 }
        return h * 60 + m
    }

    public static func shiftInterval(workDate: String, startTime: String, endTime: String) -> (start: Double, end: Double) {
        let base = parseDate(workDate)?.timeIntervalSince1970 ?? 0
        let sMin = timeToMins(startTime)
        var eMin = timeToMins(endTime)
        if eMin <= sMin { eMin += 1440 }
        return (base + Double(sMin) * 60.0, base + Double(eMin) * 60.0)
    }

    public static func paidHours(startTime: String, endTime: String, breakMins: Int) -> Double {
        let sMin = timeToMins(startTime)
        var eMin = timeToMins(endTime)
        if eMin <= sMin { eMin += 1440 }
        let net = max(0, (eMin - sMin) - max(0, breakMins))
        return DemoBootstrap.round2(Double(net) / 60.0)
    }

    public static func checkConflicts(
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
        let prevD = DemoBootstrap.formatDate(cal.date(byAdding: .day, value: -1, to: wd) ?? wd)
        let nextD = DemoBootstrap.formatDate(cal.date(byAdding: .day, value: 1, to: wd) ?? wd)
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
        let sun = DemoBootstrap.formatDate(cal.date(byAdding: .day, value: 6, to: parseDate(mon) ?? wd) ?? wd)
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

    public static func holidaysFor(year: Int, country: String = "US") -> [[String: LynValue]] {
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

    // MARK: - Schema & Exact Seed Data

    private static func migrateAndSeed() throws {
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS departments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                code TEXT NOT NULL UNIQUE,
                name TEXT NOT NULL,
                color TEXT NOT NULL DEFAULT '#3b82f6',
                min_daily_staff INTEGER NOT NULL DEFAULT 2,
                weekly_budget REAL NOT NULL DEFAULT 4500.0
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS employees (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                department_id INTEGER NOT NULL,
                name TEXT NOT NULL,
                email TEXT NOT NULL UNIQUE,
                password_hash TEXT NOT NULL,
                role TEXT NOT NULL DEFAULT 'staff',
                title TEXT NOT NULL DEFAULT 'Clinician',
                hourly_rate REAL NOT NULL DEFAULT 28.0,
                max_hours_week INTEGER NOT NULL DEFAULT 40,
                skills TEXT NOT NULL DEFAULT '',
                active INTEGER NOT NULL DEFAULT 1
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS shifts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                employee_id INTEGER NULL,
                department_id INTEGER NOT NULL,
                work_date TEXT NOT NULL,
                start_time TEXT NOT NULL,
                end_time TEXT NOT NULL,
                break_mins INTEGER NOT NULL DEFAULT 30,
                shift_type TEXT NOT NULL DEFAULT 'morning',
                status TEXT NOT NULL DEFAULT 'draft',
                notes TEXT NOT NULL DEFAULT ''
            )
        """)
        try Db.execute("CREATE INDEX IF NOT EXISTS idx_shifts_date_dept ON shifts (work_date, department_id)")
        try Db.execute("CREATE INDEX IF NOT EXISTS idx_shifts_emp_date ON shifts (employee_id, work_date)")
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS swap_requests (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                shift_id INTEGER NOT NULL,
                requester_id INTEGER NOT NULL,
                target_employee_id INTEGER NULL,
                reason TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'pending',
                reviewed_by TEXT NULL,
                created_at INTEGER NOT NULL
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS time_off (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                employee_id INTEGER NOT NULL,
                start_date TEXT NOT NULL,
                end_date TEXT NOT NULL,
                type TEXT NOT NULL DEFAULT 'pto',
                reason TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'pending',
                reviewed_by TEXT NULL,
                created_at INTEGER NOT NULL
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS audit_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                actor_name TEXT NOT NULL,
                action TEXT NOT NULL,
                summary TEXT NOT NULL,
                created_at INTEGER NOT NULL
            )
        """)
        try Queue.ensureTables()

        guard ((try? Db.table("departments").count()) ?? 0) == 0 else { return }

        let now = Int64(Date().timeIntervalSince1970)
        let pwHash = Auth.hash("demo1234")
        let mon = mondayOf()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let monDate = parseDate(mon) ?? Date()
        let day: (Int) -> String = { DemoBootstrap.formatDate(cal.date(byAdding: .day, value: $0, to: monDate) ?? monDate) }

        // 5 Departments
        let deptSeeds: [(String, String, String, Int, Double)] = [
            ("ER", "Emergency Care", "#ef4444", 3, 6200.0),
            ("ICU", "Intensive Care", "#6366f1", 2, 5400.0),
            ("DESK", "Front Desk & Intake", "#0ea5e9", 2, 3200.0),
            ("PHARM", "Pharmacy", "#10b981", 2, 4400.0),
            ("OPS", "Logistics & Dispatch", "#f59e0b", 1, 2800.0)
        ]
        var dId: [String: Int] = [:]
        for dep in deptSeeds {
            dId[dep.0] = try Db.insertGetId("INSERT INTO departments (code, name, color, min_daily_staff, weekly_budget) VALUES (?, ?, ?, ?, ?)", [.string(dep.0), .string(dep.1), .string(dep.2), .int(Int64(dep.3)), .double(dep.4)])
        }

        // 12 Employees
        let empSeeds: [(String, String, String, String, String, Double, Int, String)] = [
            ("Elena Vance", "elena@shiftgrid.io", "ER", "manager", "Operations Manager", 48.0, 40, "ACLS,Triage,Scheduling"),
            ("Marcus Reyes", "marcus@shiftgrid.io", "ER", "lead", "Charge Nurse", 42.0, 40, "ACLS,Trauma,PALS"),
            ("Priya Nair", "priya@shiftgrid.io", "ER", "staff", "ER RN", 36.0, 36, "ACLS,Triage"),
            ("Devon Brooks", "devon@shiftgrid.io", "ER", "staff", "ER Paramedic", 31.0, 40, "BLS,Trauma"),
            ("Hannah Lind", "hannah@shiftgrid.io", "ICU", "lead", "ICU Lead RN", 44.0, 40, "CCRN,Ventilator,ACLS"),
            ("Kenji Sato", "kenji@shiftgrid.io", "ICU", "staff", "Critical Care RN", 39.0, 36, "CCRN,ACLS"),
            ("Sofia Morales", "sofia@shiftgrid.io", "ICU", "staff", "Respiratory Therapist", 35.0, 40, "Ventilator,BLS"),
            ("Liam O’Connor", "liam@shiftgrid.io", "DESK", "staff", "Intake Coordinator", 24.0, 40, "Bilingual,EHR"),
            ("Amara Okafor", "amara@shiftgrid.io", "DESK", "staff", "Patient Access Lead", 27.0, 40, "EHR,Insurance"),
            ("Claire Chen", "claire@shiftgrid.io", "PHARM", "lead", "Clinical Pharmacist", 56.0, 40, "PharmD,Compounding"),
            ("Mateo Silva", "mateo@shiftgrid.io", "PHARM", "staff", "Pharmacy Tech", 26.0, 40, "CPhT,Inventory"),
            ("Noah Keller", "noah@shiftgrid.io", "OPS", "staff", "Supply Dispatcher", 25.0, 40, "ColdChain,Forklift")
        ]
        var eIds: [Int] = []
        for e in empSeeds {
            let id = try Db.insertGetId(
                "INSERT INTO employees (department_id, name, email, password_hash, role, title, hourly_rate, max_hours_week, skills, active) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1)",
                [.int(Int64(dId[e.2] ?? 1)), .string(e.0), .string(e.1), .string(pwHash), .string(e.3), .string(e.4), .double(e.5), .int(Int64(e.6)), .string(e.7)]
            )
            eIds.append(id)
        }
        let (elena, marcus, priya, devon, hannah, kenji, sofia, liam, amara, claire, mateo, noah) = (eIds[0], eIds[1], eIds[2], eIds[3], eIds[4], eIds[5], eIds[6], eIds[7], eIds[8], eIds[9], eIds[10], eIds[11])

        // 46 Shifts (41 assigned + 5 open)
        let shiftsSeed: [(Int?, String, Int, String, String, String, String, String)] = [
            // ER
            (elena, "ER", 0, "07:00", "15:30", "morning", "published", "Ops review"),
            (elena, "ER", 1, "07:00", "15:30", "morning", "published", ""),
            (elena, "ER", 2, "08:00", "16:30", "morning", "published", ""),
            (elena, "ER", 3, "07:00", "15:30", "morning", "draft", ""),
            (marcus, "ER", 0, "07:00", "19:30", "morning", "published", "12h Trauma"),
            (marcus, "ER", 1, "07:00", "19:30", "morning", "published", "12h Trauma"),
            (marcus, "ER", 2, "07:00", "19:30", "morning", "published", ""),
            (marcus, "ER", 4, "07:00", "15:30", "morning", "draft", "Overtime alert"),
            (priya, "ER", 0, "15:00", "23:30", "afternoon", "published", ""),
            (priya, "ER", 1, "15:00", "23:30", "afternoon", "published", ""),
            (priya, "ER", 3, "15:00", "23:30", "afternoon", "published", ""), // index 10
            (priya, "ER", 5, "07:00", "15:30", "morning", "draft", ""),
            (devon, "ER", 0, "23:00", "07:30", "night", "published", "Night ER"),
            (devon, "ER", 2, "23:00", "07:30", "night", "published", "Night ER"),
            (devon, "ER", 4, "23:00", "07:30", "night", "draft", "Night ER"),
            // ICU
            (hannah, "ICU", 0, "07:00", "19:30", "morning", "published", "ICU Lead"),
            (hannah, "ICU", 2, "07:00", "19:30", "morning", "published", ""),
            (hannah, "ICU", 4, "07:00", "19:30", "morning", "draft", ""),
            (kenji, "ICU", 1, "19:00", "07:30", "night", "published", "ICU Night"),
            (kenji, "ICU", 3, "19:00", "07:30", "night", "published", "ICU Night"),
            (kenji, "ICU", 5, "19:00", "07:30", "night", "draft", ""),
            (sofia, "ICU", 0, "08:00", "16:30", "morning", "published", "Vent rounds"),
            (sofia, "ICU", 2, "08:00", "16:30", "morning", "published", ""),
            (sofia, "ICU", 3, "08:00", "16:30", "morning", "draft", ""),
            // DESK
            (liam, "DESK", 0, "07:00", "15:30", "morning", "published", ""),
            (liam, "DESK", 1, "07:00", "15:30", "morning", "published", ""),
            (liam, "DESK", 2, "07:00", "15:30", "morning", "published", ""),
            (amara, "DESK", 1, "13:00", "21:30", "afternoon", "published", ""), // index 27
            (amara, "DESK", 3, "07:00", "15:30", "morning", "draft", ""),
            (amara, "DESK", 4, "07:00", "15:30", "morning", "draft", ""),
            // PHARM
            (claire, "PHARM", 0, "08:00", "16:30", "morning", "published", ""),
            (claire, "PHARM", 1, "08:00", "16:30", "morning", "published", ""),
            (claire, "PHARM", 2, "08:00", "16:30", "morning", "published", ""),
            (claire, "PHARM", 3, "08:00", "16:30", "morning", "draft", ""),
            (mateo, "PHARM", 0, "10:00", "18:30", "afternoon", "published", ""),
            (mateo, "PHARM", 2, "10:00", "18:30", "afternoon", "published", ""),
            (mateo, "PHARM", 4, "10:00", "18:30", "afternoon", "draft", ""),
            // OPS
            (noah, "OPS", 0, "06:00", "14:30", "morning", "published", "Cold-chain delivery"),
            (noah, "OPS", 1, "06:00", "14:30", "morning", "published", ""),
            (noah, "OPS", 3, "06:00", "14:30", "morning", "draft", ""),
            (noah, "OPS", 4, "06:00", "14:30", "morning", "draft", ""),
            // 5 Open shifts
            (nil, "ER", 2, "15:00", "23:30", "afternoon", "open", "Urgent triage coverage"),
            (nil, "ER", 5, "15:00", "23:30", "afternoon", "open", "Weekend ER"),
            (nil, "ICU", 6, "07:00", "19:30", "morning", "open", "Sunday ICU"),
            (nil, "DESK", 5, "08:00", "16:30", "morning", "open", "Saturday intake"),
            (nil, "PHARM", 5, "09:00", "17:30", "morning", "open", "Weekend pharmacy")
        ]
        var sIds: [Int] = []
        for s in shiftsSeed {
            let sid = try Db.insertGetId(
                "INSERT INTO shifts (employee_id, department_id, work_date, start_time, end_time, break_mins, shift_type, status, notes) VALUES (?, ?, ?, ?, ?, 30, ?, ?, ?)",
                [s.0.map { .int(Int64($0)) } ?? .null, .int(Int64(dId[s.1] ?? 1)), .string(day(s.2)), .string(s.3), .string(s.4), .string(s.5), .string(s.6), .string(s.7)]
            )
            sIds.append(sid)
        }

        // 3 Time-Off Requests
        _ = try Db.insertGetId("INSERT INTO time_off (employee_id, start_date, end_date, type, reason, status, reviewed_by, created_at) VALUES (?, ?, ?, 'pto', 'Family wedding out of town', 'approved', 'Elena Vance', ?)", [.int(Int64(liam)), .string(day(4)), .string(day(5)), .int(now - 86400 * 3)])
        _ = try Db.insertGetId("INSERT INTO time_off (employee_id, start_date, end_date, type, reason, status, reviewed_by, created_at) VALUES (?, ?, ?, 'pto', 'Personal weekend travel', 'pending', NULL, ?)", [.int(Int64(sofia)), .string(day(5)), .string(day(6)), .int(now - 7200)])
        _ = try Db.insertGetId("INSERT INTO time_off (employee_id, start_date, end_date, type, reason, status, reviewed_by, created_at) VALUES (?, ?, ?, 'sick', 'Dental surgery follow-up', 'pending', NULL, ?)", [.int(Int64(mateo)), .string(day(8)), .string(day(9)), .int(now - 3600)])

        // 2 Swap Requests
        _ = try Db.insertGetId("INSERT INTO swap_requests (shift_id, requester_id, target_employee_id, reason, status, created_at) VALUES (?, ?, ?, 'Childcare conflict Thursday evening', 'pending', ?)", [.int(Int64(sIds[10])), .int(Int64(priya)), .int(Int64(devon)), .int(now - 5400)])
        _ = try Db.insertGetId("INSERT INTO swap_requests (shift_id, requester_id, target_employee_id, reason, status, created_at) VALUES (?, ?, ?, 'Evening certification class', 'pending', ?)", [.int(Int64(sIds[27])), .int(Int64(amara)), .int(Int64(liam)), .int(now - 1800)])

        // 1 Audit Log
        audit(actor: "Elena Vance", action: "seed", summary: "Initialized ShiftGrid workspace with 5 departments, 12 staff, and weekly schedule.")
    }

    public static func audit(actor: String, action: String, summary: String) {
        let now = Int64(Date().timeIntervalSince1970)
        _ = try? Db.execute("INSERT INTO audit_logs (actor_name, action, summary, created_at) VALUES (?, ?, ?, ?)", [.string(actor), .string(action), .string(summary), .int(now)])
        Live.publish(channel: "audit_logs")
    }

    private static func configureAuthAndLiveAndQueue() {
        Auth.configure(
            table: "employees",
            passwordColumn: "password_hash",
            identifierColumn: "email",
            loginRedirect: "/login",
            userLoader: { idOrEmail in
                (try? Db.query("SELECT * FROM employees WHERE id = ? OR LOWER(email) = LOWER(?) LIMIT 1", [.string(idOrEmail), .string(idOrEmail)]))?.first
            },
            accountsLoader: { limit in
                ((try? Db.query("SELECT * FROM employees ORDER BY id ASC LIMIT ?", [.int(Int64(limit))])) ?? []).map { Auth.stripPassword($0) }
            },
            sessionUserResolver: {
                if Session.get("roster_signed_out")?.boolValue == true { return nil }
                if let uid = Session.get("roster_uid")?.intValue ?? Session.get("lyn_auth_id")?.intValue,
                   let row = (try? Db.query("SELECT * FROM employees WHERE id = ?", [.int(Int64(uid))]))?.first {
                    return Auth.stripPassword(row)
                }
                if let mgr = (try? Db.query("SELECT * FROM employees WHERE role = 'manager' ORDER BY id ASC LIMIT 1"))?.first
                    ?? (try? Db.query("SELECT * FROM employees ORDER BY id ASC LIMIT 1"))?.first {
                    return Auth.stripPassword(mgr)
                }
                return nil
            }
        )
        Auth.defineGate("manage_roster") { user, _ in
            let r = (user["role"]?.stringValue ?? "").lowercased()
            return r == "manager" || r == "lead"
        }
        Auth.defineGate("admin_staff") { user, _ in
            (user["role"]?.stringValue ?? "").lowercased() == "manager"
        }
        for ch in ["shifts", "swap_requests", "time_off", "employees", "departments", "audit_logs", "_lyn_job_progress"] {
            Live.channel(ch) { user, _ in user != nil || Auth.user() != nil }
        }
        Live.channel("job:{id}") { user, _ in user != nil || Auth.user() != nil }

        Queue.register("auto_schedule_week") { payload, job in try runAutoScheduleJob(payload: payload, job: job) }
        Queue.register("export_payroll_csv") { payload, job in try runPayrollExportJob(payload: payload, job: job) }
    }

    // MARK: - Queue Jobs

    private static func runAutoScheduleJob(payload: [String: LynValue], job: JobContext) throws {
        let week = mondayOf(payload["week"]?.stringValue)
        let actor = payload["actor"]?.stringValue ?? "ShiftGrid Worker"
        let days = weekDays(week)
        let endIso = days.last?["date"]?.stringValue ?? week
        job.progress(10, message: "Scanning open shifts for week \(week)...")

        let openShifts = try Db.query("SELECT * FROM shifts WHERE employee_id IS NULL AND work_date >= ? AND work_date <= ? ORDER BY work_date ASC, start_time ASC", [.string(week), .string(endIso)])
        let activeEmps = try Db.query("SELECT * FROM employees WHERE active = 1 ORDER BY id ASC")

        var assigned = 0, unfilled = 0
        var details: [String] = []
        let total = max(1, openShifts.count)
        for (idx, sh) in openShifts.enumerated() {
            guard let sid = sh["id"]?.intValue else { continue }
            let wd = sh["work_date"]?.stringValue ?? week
            let st = sh["start_time"]?.stringValue ?? "07:00"
            let et = sh["end_time"]?.stringValue ?? "15:30"
            let brk = sh["break_mins"]?.intValue ?? 30
            let sDept = sh["department_id"]?.intValue ?? 0
            let sHrs = paidHours(startTime: st, endTime: et, breakMins: brk)

            var bestEmp: [String: LynValue]?
            var bestScore = Double.greatestFiniteMagnitude
            for emp in activeEmps {
                guard let eid = emp["id"]?.intValue else { continue }
                let chk = checkConflicts(employeeId: eid, workDate: wd, startTime: st, endTime: et, breakMins: brk, ignoreShiftId: sid)
                if !chk.hard.isEmpty { continue }
                let curShifts = (try? Db.query("SELECT start_time, end_time, break_mins FROM shifts WHERE employee_id = ? AND work_date >= ? AND work_date <= ?", [.int(Int64(eid)), .string(week), .string(endIso)])) ?? []
                let curH = curShifts.reduce(0.0) { $0 + paidHours(startTime: $1["start_time"]?.stringValue ?? "07:00", endTime: $1["end_time"]?.stringValue ?? "15:30", breakMins: $1["break_mins"]?.intValue ?? 30) }
                let cap = Double(emp["max_hours_week"]?.intValue ?? 40)
                let score = curH + ((emp["department_id"]?.intValue ?? 0) == sDept ? 0.0 : 40.0) + Double(chk.warnings.count) * 25.0 + (curH + sHrs > cap ? 50.0 : 0.0)
                if score < bestScore {
                    bestScore = score
                    bestEmp = emp
                }
            }
            if let emp = bestEmp, let eid = emp["id"]?.intValue {
                let prevNotes = sh["notes"]?.stringValue ?? ""
                let nextNotes = prevNotes.isEmpty ? "[Auto-filled]" : "\(prevNotes) [Auto-filled]"
                try Db.execute("UPDATE shifts SET employee_id = ?, status = 'draft', notes = ? WHERE id = ?", [.int(Int64(eid)), .string(nextNotes), .int(Int64(sid))])
                assigned += 1
                details.append("\(wd) \(st)–\(et) → \(emp["name"]?.stringValue ?? "")")
            } else {
                unfilled += 1
                details.append("\(wd) \(st)–\(et) → Unfilled (no conflict-free candidate)")
            }
            job.progress(min(95, 15 + Int(Double(idx + 1) / Double(total) * 80.0)), message: "Processed shift \(idx + 1)/\(openShifts.count)...")
        }
        let msg = "Auto-filled \(assigned) open shift(s) (\(unfilled) unfilled)."
        audit(actor: actor, action: "auto_schedule", summary: msg)
        Live.publish(channel: "shifts")
        job.progress(100, message: msg, result: .object([
            "week": .string(week), "assigned": .int(Int64(assigned)), "unfilled": .int(Int64(unfilled)),
            "details": .array(details.map { .string($0) })
        ]))
    }

    private static func runPayrollExportJob(payload: [String: LynValue], job: JobContext) throws {
        let week = mondayOf(payload["week"]?.stringValue)
        let actor = payload["actor"]?.stringValue ?? "ShiftGrid Worker"
        let endIso = weekDays(week).last?["date"]?.stringValue ?? week
        job.progress(15, message: "Calculating weekly payroll for \(week)...")

        let depts = try Db.query("SELECT * FROM departments")
        var deptName: [Int: String] = [:]
        for d in depts { if let id = d["id"]?.intValue { deptName[id] = d["code"]?.stringValue ?? "" } }
        let emps = try Db.query("SELECT * FROM employees WHERE active = 1 ORDER BY department_id ASC, name ASC")

        var csv = "Employee,Department,Role,Shifts,Regular Hours,Overtime Hours,Hourly Rate,Regular Pay,Overtime Pay,Total Pay\n"
        var totalCost = 0.0
        var totalOt = 0.0
        let total = max(1, emps.count)
        for (idx, emp) in emps.enumerated() {
            let eid = emp["id"]?.intValue ?? 0
            let shifts = try Db.query("SELECT start_time, end_time, break_mins FROM shifts WHERE employee_id = ? AND work_date >= ? AND work_date <= ?", [.int(Int64(eid)), .string(week), .string(endIso)])
            let hrs = shifts.reduce(0.0) { $0 + paidHours(startTime: $1["start_time"]?.stringValue ?? "07:00", endTime: $1["end_time"]?.stringValue ?? "15:30", breakMins: $1["break_mins"]?.intValue ?? 30) }
            let cap = Double(emp["max_hours_week"]?.intValue ?? 40)
            let rate = emp["hourly_rate"]?.doubleValue ?? 28.0
            let regH = min(hrs, cap)
            let otH = max(0.0, hrs - cap)
            let regPay = DemoBootstrap.round2(regH * rate)
            let otPay = DemoBootstrap.round2(otH * rate * overtimeMultiplier)
            let totPay = DemoBootstrap.round2(regPay + otPay)
            totalCost += totPay; totalOt += otH
            let cols = [
                emp["name"]?.stringValue ?? "", deptName[emp["department_id"]?.intValue ?? 0] ?? "",
                emp["role"]?.stringValue ?? "", String(shifts.count),
                String(format: "%.2f", regH), String(format: "%.2f", otH), String(format: "%.2f", rate),
                String(format: "%.2f", regPay), String(format: "%.2f", otPay), String(format: "%.2f", totPay)
            ].map(DemoBootstrap.csvEscape).joined(separator: ",")
            csv += cols + "\n"
            job.progress(min(90, 20 + Int(Double(idx + 1) / Double(total) * 70.0)), message: "Processed \(emp["name"]?.stringValue ?? "")...")
        }

        let filePath = (state.current.exportDir as NSString).appendingPathComponent("payroll-\(job.id).csv")
        try csv.write(toFile: filePath, atomically: true, encoding: .utf8)
        let msg = "Exported payroll for \(emps.count) employees ($\(DemoBootstrap.formatMoney2(totalCost)))."
        audit(actor: actor, action: "payroll_export", summary: msg)
        job.progress(100, message: msg, result: .object([
            "week": .string(week), "rows": .int(Int64(emps.count)),
            "overtimeHours": .double(DemoBootstrap.round2(totalOt)),
            "totalCost": .double(DemoBootstrap.round2(totalCost)),
            "downloadUrl": .string("/api/payroll/\(job.id)/download")
        ]))
    }

    // MARK: - Domain Data Loaders

    public static func currentPersona() -> [String: LynValue]? { Auth.user() }
    public static func demoAccounts() -> [[String: LynValue]] {
        ((try? Db.query("SELECT * FROM employees WHERE active = 1 ORDER BY id ASC")) ?? []).map { Auth.stripPassword($0) }
    }
    public static func requireManager() throws -> [String: LynValue] {
        guard let u = currentPersona(), Auth.can("manage_roster", user: u) else {
            throw RpcError("Manager or Lead permission required.", status: 403)
        }
        return u
    }
    public static func pendingApprovalsCount() -> Int {
        let s = (try? Db.query("SELECT COUNT(*) AS c FROM swap_requests WHERE status = 'pending'").first?["c"]?.intValue) ?? 0
        let t = (try? Db.query("SELECT COUNT(*) AS c FROM time_off WHERE status = 'pending'").first?["c"]?.intValue) ?? 0
        return s + t
    }

    public static func listWeekRoster(week rawWeek: String = "") -> [String: LynValue] {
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
            let hrs = DemoBootstrap.round2(hoursByEmp[eid] ?? 0)
            let cap = Double(emp["max_hours_week"]?.intValue ?? 40)
            let rate = emp["hourly_rate"]?.doubleValue ?? 28.0
            let ot = DemoBootstrap.round2(max(0, hrs - cap))
            let cost = DemoBootstrap.round2(min(hrs, cap) * rate + ot * rate * overtimeMultiplier)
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
                ("hours", .double(DemoBootstrap.round2(totalHours))),
                ("overtime", .double(DemoBootstrap.round2(totalOvertime))),
                ("cost", .double(DemoBootstrap.round2(totalCost)))
            ])
        ]
    }

    public static func forecastData(week rawWeek: String = "") -> [String: LynValue] {
        let roster = listWeekRoster(week: rawWeek)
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
            "totalBudget": .double(DemoBootstrap.round2(totalBudget)),
            "projectedCost": .double(DemoBootstrap.round2(cost)),
            "budgetPct": .int(Int64(totalBudget > 0 ? Int((cost / totalBudget * 100.0).rounded()) : 0)),
            "overtimeHours": summary["overtime"] ?? .double(0),
            "overtimeEmployees": .int(Int64(otEmps)),
            "openCount": summary["open"] ?? .int(0),
            "draftCount": summary["draft"] ?? .int(0),
            "publishedCount": summary["published"] ?? .int(0),
            "understaffedDays": .int(Int64(understaffed)),
            "daily": .array(cov)
        ]
    }

    public static func listRequests() -> [String: LynValue] {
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
        let meId = currentPersona()?["id"]?.intValue ?? 0
        let today = DemoBootstrap.formatDate(Date())
        let myShifts = (try? Db.query("""
            SELECT s.*, d.code AS dept_code FROM shifts s JOIN departments d ON d.id = s.department_id
            WHERE s.employee_id = ? AND s.work_date >= ? ORDER BY s.work_date ASC, s.start_time ASC LIMIT 20
        """, [.int(Int64(meId)), .string(today)])) ?? []
        return [
            "swaps": .array(swaps.map { .object($0) }),
            "timeOff": .array(ptos.map { .object($0) }),
            "myShifts": .array(myShifts.map { .object($0) }),
            "employees": .array(demoAccounts().map { .object($0) }),
            "pendingCount": .int(Int64(pendingApprovalsCount()))
        ]
    }

    public static func listStaffDirectory() -> [String: LynValue] {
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
            let eid = emp["id"]?.intValue ?? 0
            let dep = deptById[emp["department_id"]?.intValue ?? 0]
            let hrs = DemoBootstrap.round2(hrsMap[eid] ?? 0)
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
            "weekLabel": .string(weekRangeLabel(mon)),
            "departments": .array(depts.map { .object($0) }),
            "employees": .array(enriched)
        ]
    }

    public static func myRecentJobs(limit: Int = 8) -> [LynValue] {
        guard let u = currentPersona() else { return [] }
        let rows = (try? Db.query("SELECT * FROM _lyn_job_progress ORDER BY updated_at DESC LIMIT ?", [.int(Int64(limit * 4))])) ?? []
        var out: [LynValue] = []
        for r in rows {
            let jid = r["job_id"]?.coercedString ?? ""
            if Queue.isOwner(jobId: jid, user: u) || (r["owner"]?.stringValue ?? "").isEmpty {
                var m = r
                if let resStr = r["result"]?.stringValue, let parsed = try? LynValue.parseJSON(resStr) { m["result"] = parsed }
                out.append(.object(m))
                if out.count >= limit { break }
            }
        }
        return out
    }

    public static func ownsJob(_ jobId: Int) -> Bool {
        guard let u = currentPersona() else { return false }
        if Queue.isOwner(jobId: String(jobId), user: u) { return true }
        if let row = (try? Db.query("SELECT owner FROM _lyn_job_progress WHERE job_id = ?", [.int(Int64(jobId))]))?.first {
            let owner = row["owner"]?.stringValue ?? ""
            return owner.isEmpty || owner == u["id"]?.coercedString
        }
        return false
    }

    public static func getAnalytics(week rawWeek: String = "") -> [String: LynValue] {
        let roster = listWeekRoster(week: rawWeek)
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
                ("cost", .double(DemoBootstrap.round2(cost))), ("hours", .double(DemoBootstrap.round2(hrs))),
                ("overtime", .double(DemoBootstrap.round2(ot))), ("staffCount", .int(Int64(dEmps.count))),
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
                ("time", .string(DemoBootstrap.formatShortDateTime(a["created_at"]?.int64Value ?? 0)))
            ])
        }
        return [
            "week": roster["week"] ?? .string(""), "prevWeek": roster["prevWeek"] ?? .string(""),
            "nextWeek": roster["nextWeek"] ?? .string(""), "weekLabel": roster["weekLabel"] ?? .string(""),
            "summary": roster["summary"] ?? .object([:]), "departments": .array(deptRows),
            "overtimeList": .array(otList), "audit": .array(auditList), "jobs": .array(myRecentJobs(limit: 8))
        ]
    }

    // MARK: - Register All 28 RPCs

    private static func registerRpcs() {
        ServerRegistry.register("current_persona", sourceFile: "ui/actions/roster_actions.lyns") { _ in currentPersona().map { .object($0) } ?? .null }
        ServerRegistry.register("demo_accounts", sourceFile: "ui/actions/roster_actions.lyns") { _ in .array(demoAccounts().map { .object($0) }) }
        ServerRegistry.register("pending_approvals_count", sourceFile: "ui/actions/roster_actions.lyns") { _ in .int(Int64(pendingApprovalsCount())) }
        ServerRegistry.register("switch_persona", params: [RpcParamSpec("employeeId", type: .int)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let eid = args.first?.intValue ?? 1
            guard let row = try Db.query("SELECT * FROM employees WHERE id = ?", [.int(Int64(eid))]).first else { throw RpcError("Employee not found", status: 404) }
            Session.forget(Auth.sessionUserKey); Session.forget(Auth.impersonateKey)
            Session.put("roster_uid", .int(Int64(eid))); Session.put("lyn_auth_id", .int(Int64(eid))); Session.put("roster_signed_out", .bool(false))
            return .object(Auth.stripPassword(row))
        }
        ServerRegistry.register("sign_in_employee", params: [RpcParamSpec("email", type: .string), RpcParamSpec("password", type: .string)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let email = (args.first?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
            let pw = args.count > 1 ? (args[1].stringValue ?? "") : ""
            _ = try validate(["email": .string(email), "password": .string(pw)], ["email": "required|email", "password": "required|min:4"])
            guard let row = try Db.query("SELECT * FROM employees WHERE LOWER(email) = LOWER(?)", [.string(email)]).first,
                  Auth.verify(pw, against: row["password_hash"]?.stringValue ?? ""),
                  let eid = row["id"]?.intValue else { throw RpcError("Invalid credentials.", status: 401) }
            Session.forget(Auth.sessionUserKey); Session.forget(Auth.impersonateKey)
            Session.put("roster_uid", .int(Int64(eid))); Session.put("lyn_auth_id", .int(Int64(eid))); Session.put("roster_signed_out", .bool(false))
            return .object(Auth.stripPassword(row))
        }
        ServerRegistry.register("sign_out_employee", sourceFile: "ui/actions/roster_actions.lyns") { _ in
            Session.forget(Auth.sessionUserKey); Session.forget(Auth.impersonateKey)
            Session.forget("roster_uid"); Session.forget("lyn_auth_id"); Session.put("roster_signed_out", .bool(true))
            return .bool(true)
        }
        ServerRegistry.register("list_week_roster", params: [RpcParamSpec("week", type: .string, optional: true, defaultValue: .string(""))], sourceFile: "ui/actions/roster_actions.lyns") { args in
            .object(listWeekRoster(week: args.first?.stringValue ?? ""))
        }
        ServerRegistry.register("preview_shift_conflicts", params: [
            RpcParamSpec("employeeId", type: .int), RpcParamSpec("workDate", type: .string),
            RpcParamSpec("startTime", type: .string), RpcParamSpec("endTime", type: .string),
            RpcParamSpec("breakMins", type: .int, optional: true, defaultValue: .int(30)),
            RpcParamSpec("ignoreShiftId", type: .int, optional: true, defaultValue: .int(0))
        ], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let chk = checkConflicts(employeeId: args[0].intValue ?? 0, workDate: args[1].stringValue ?? "", startTime: args[2].stringValue ?? "07:00", endTime: args[3].stringValue ?? "15:30", breakMins: args.count > 4 ? (args[4].intValue ?? 30) : 30, ignoreShiftId: args.count > 5 ? (args[5].intValue ?? 0) : 0)
            return .object(["hard": .array(chk.hard.map { .string($0) }), "warnings": .array(chk.warnings.map { .string($0) }), "hours": .double(chk.hours)])
        }
        ServerRegistry.register("save_shift", params: [
            RpcParamSpec("id", type: .int), RpcParamSpec("employeeId", type: .int), RpcParamSpec("departmentId", type: .int),
            RpcParamSpec("workDate", type: .string), RpcParamSpec("startTime", type: .string), RpcParamSpec("endTime", type: .string),
            RpcParamSpec("breakMins", type: .int), RpcParamSpec("shiftType", type: .string), RpcParamSpec("status", type: .string), RpcParamSpec("notes", type: .string)
        ], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let mgr = try requireManager()
            let id = args[0].intValue ?? 0
            let eid = args[1].intValue ?? 0
            let did = args[2].intValue ?? 1
            let wd = args[3].stringValue ?? ""
            let st = args[4].stringValue ?? "07:00"
            let et = args[5].stringValue ?? "15:30"
            let brk = max(0, min(180, args[6].intValue ?? 30))
            let type = args[7].stringValue ?? "morning"
            var status = args[8].stringValue ?? "draft"
            let notes = args[9].stringValue ?? ""
            let chk = checkConflicts(employeeId: eid, workDate: wd, startTime: st, endTime: et, breakMins: brk, ignoreShiftId: id)
            if !chk.hard.isEmpty { throw RpcError(chk.hard.joined(separator: " "), status: 422) }
            if eid <= 0 { status = "open" } else if status == "open" { status = "draft" }
            var savedId = id
            try Db.transaction(immediate: true) {
                if id > 0 {
                    try Db.execute("UPDATE shifts SET employee_id=?, department_id=?, work_date=?, start_time=?, end_time=?, break_mins=?, shift_type=?, status=?, notes=? WHERE id=?", [eid > 0 ? .int(Int64(eid)) : .null, .int(Int64(did)), .string(wd), .string(st), .string(et), .int(Int64(brk)), .string(type), .string(status), .string(notes), .int(Int64(id))])
                } else {
                    savedId = try Db.insertGetId("INSERT INTO shifts (employee_id, department_id, work_date, start_time, end_time, break_mins, shift_type, status, notes) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", [eid > 0 ? .int(Int64(eid)) : .null, .int(Int64(did)), .string(wd), .string(st), .string(et), .int(Int64(brk)), .string(type), .string(status), .string(notes)])
                }
            }
            audit(actor: mgr["name"]?.stringValue ?? "Manager", action: id > 0 ? "updated_shift" : "created_shift", summary: "\(id > 0 ? "Updated" : "Created") \(wd) \(st)–\(et) (\(status))")
            Live.publish(channel: "shifts")
            return .object(["id": .int(Int64(savedId)), "warnings": .array(chk.warnings.map { .string($0) })])
        }
        ServerRegistry.register("delete_shift", params: [RpcParamSpec("id", type: .int)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let mgr = try requireManager()
            let id = args.first?.intValue ?? 0
            try Db.transaction(immediate: true) {
                try Db.execute("DELETE FROM swap_requests WHERE shift_id = ?", [.int(Int64(id))])
                try Db.execute("DELETE FROM shifts WHERE id = ?", [.int(Int64(id))])
            }
            audit(actor: mgr["name"]?.stringValue ?? "Manager", action: "deleted_shift", summary: "Deleted shift #\(id)")
            Live.publish(channel: "shifts")
            return .bool(true)
        }
        ServerRegistry.register("claim_open_shift", params: [RpcParamSpec("shiftId", type: .int)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            guard let me = currentPersona(), let meId = me["id"]?.intValue else { throw RpcError("Please sign in.", status: 401) }
            let sid = args.first?.intValue ?? 0
            guard let sh = try Db.query("SELECT * FROM shifts WHERE id = ? AND employee_id IS NULL", [.int(Int64(sid))]).first else {
                throw RpcError("Open shift is no longer available.", status: 404)
            }
            let chk = checkConflicts(employeeId: meId, workDate: sh["work_date"]?.stringValue ?? "", startTime: sh["start_time"]?.stringValue ?? "07:00", endTime: sh["end_time"]?.stringValue ?? "15:30", breakMins: sh["break_mins"]?.intValue ?? 30, ignoreShiftId: sid)
            if !chk.hard.isEmpty { throw RpcError(chk.hard.joined(separator: " "), status: 422) }
            let prevNotes = sh["notes"]?.stringValue ?? ""
            let meName = me["name"]?.stringValue ?? "Staff"
            let nextNotes = prevNotes.isEmpty ? "[Claimed by \(meName)]" : "\(prevNotes) [Claimed by \(meName)]"
            try Db.execute("UPDATE shifts SET employee_id = ?, status = 'published', notes = ? WHERE id = ?", [.int(Int64(meId)), .string(nextNotes), .int(Int64(sid))])
            audit(actor: meName, action: "claimed_shift", summary: "Claimed open shift on \(sh["work_date"]?.stringValue ?? "") \(sh["start_time"]?.stringValue ?? "")–\(sh["end_time"]?.stringValue ?? "")")
            Live.publish(channel: "shifts")
            return .object(["claimed": .bool(true), "warnings": .array(chk.warnings.map { .string($0) })])
        }
        ServerRegistry.register("publish_week", params: [RpcParamSpec("week", type: .string)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let mgr = try requireManager()
            let mon = mondayOf(args.first?.stringValue)
            let endIso = weekDays(mon).last?["date"]?.stringValue ?? mon
            let updated = try Db.execute("UPDATE shifts SET status = 'published' WHERE employee_id IS NOT NULL AND status = 'draft' AND work_date >= ? AND work_date <= ?", [.string(mon), .string(endIso)])
            audit(actor: mgr["name"]?.stringValue ?? "Manager", action: "publish_week", summary: "Published \(updated) draft shift(s) for week of \(mon)")
            Live.publish(channel: "shifts")
            return .int(Int64(updated))
        }
        ServerRegistry.register("copy_previous_week", params: [RpcParamSpec("targetWeek", type: .string)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let mgr = try requireManager()
            let targetMon = mondayOf(args.first?.stringValue)
            let prevMon = shiftWeek(targetMon, deltaWeeks: -1)
            let prevEnd = weekDays(prevMon).last?["date"]?.stringValue ?? prevMon
            let prevShifts = try Db.query("SELECT * FROM shifts WHERE work_date >= ? AND work_date <= ?", [.string(prevMon), .string(prevEnd)])
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
            var copied = 0, skipped = 0
            try Db.transaction(immediate: true) {
                for sh in prevShifts {
                    guard let wd = parseDate(sh["work_date"]?.stringValue ?? ""),
                          let nextD = cal.date(byAdding: .day, value: 7, to: wd) else { continue }
                    let newDate = DemoBootstrap.formatDate(nextD)
                    let eid = sh["employee_id"]?.intValue ?? 0
                    let st = sh["start_time"]?.stringValue ?? "07:00"
                    let et = sh["end_time"]?.stringValue ?? "15:30"
                    let brk = sh["break_mins"]?.intValue ?? 30
                    if eid > 0 {
                        let chk = checkConflicts(employeeId: eid, workDate: newDate, startTime: st, endTime: et, breakMins: brk)
                        if !chk.hard.isEmpty { skipped += 1; continue }
                    }
                    let nextStatus = eid > 0 ? "draft" : "open"
                    _ = try Db.insertGetId("INSERT INTO shifts (employee_id, department_id, work_date, start_time, end_time, break_mins, shift_type, status, notes) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", [eid > 0 ? .int(Int64(eid)) : .null, sh["department_id"] ?? .int(1), .string(newDate), .string(st), .string(et), .int(Int64(brk)), sh["shift_type"] ?? .string("morning"), .string(nextStatus), sh["notes"] ?? .string("")])
                    copied += 1
                }
            }
            audit(actor: mgr["name"]?.stringValue ?? "Manager", action: "copy_week", summary: "Copied \(copied) shift(s) from \(prevMon) to \(targetMon) (\(skipped) skipped)")
            Live.publish(channel: "shifts")
            return .object(["copied": .int(Int64(copied)), "skipped": .int(Int64(skipped))])
        }
        ServerRegistry.register("list_requests", sourceFile: "ui/actions/roster_actions.lyns") { _ in .object(listRequests()) }
        ServerRegistry.register("create_swap_request", params: [RpcParamSpec("shiftId", type: .int), RpcParamSpec("targetEmployeeId", type: .int), RpcParamSpec("reason", type: .string)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            guard let me = currentPersona(), let meId = me["id"]?.intValue else { throw RpcError("Sign in required", status: 401) }
            let sid = args[0].intValue ?? 0
            let tid = args[1].intValue ?? 0
            let reason = (args[2].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try validate(["reason": .string(reason)], ["reason": "required|min:3|max:240"])
            let id = try Db.insertGetId("INSERT INTO swap_requests (shift_id, requester_id, target_employee_id, reason, status, created_at) VALUES (?, ?, ?, ?, 'pending', ?)", [.int(Int64(sid)), .int(Int64(meId)), tid > 0 ? .int(Int64(tid)) : .null, .string(reason), .int(Int64(Date().timeIntervalSince1970))])
            audit(actor: me["name"]?.stringValue ?? "Staff", action: "swap_request", summary: "Submitted swap request for shift #\(sid)")
            Live.publish(channel: "swap_requests")
            return .int(Int64(id))
        }
        ServerRegistry.register("create_time_off", params: [RpcParamSpec("startDate", type: .string), RpcParamSpec("endDate", type: .string), RpcParamSpec("type", type: .string), RpcParamSpec("reason", type: .string)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            guard let me = currentPersona(), let meId = me["id"]?.intValue else { throw RpcError("Sign in required", status: 401) }
            let sd = args[0].stringValue ?? ""; let ed = args[1].stringValue ?? ""; let ty = args[2].stringValue ?? "pto"; let reason = (args[3].stringValue ?? "").trimmingCharacters(in: .whitespaces)
            _ = try validate(["type": .string(ty), "reason": .string(reason)], ["type": "in:pto,sick,unpaid", "reason": "required|min:3|max:240"])
            guard !sd.isEmpty, ed >= sd else { throw RpcError("End date must be on or after start date.", status: 422) }
            let id = try Db.insertGetId("INSERT INTO time_off (employee_id, start_date, end_date, type, reason, status, created_at) VALUES (?, ?, ?, ?, ?, 'pending', ?)", [.int(Int64(meId)), .string(sd), .string(ed), .string(ty), .string(reason), .int(Int64(Date().timeIntervalSince1970))])
            audit(actor: me["name"]?.stringValue ?? "Staff", action: "time_off_request", summary: "Requested \(ty.uppercased()) \(sd)–\(ed)")
            Live.publish(channel: "time_off")
            return .int(Int64(id))
        }
        ServerRegistry.register("review_swap", params: [RpcParamSpec("id", type: .int), RpcParamSpec("decision", type: .string)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let mgr = try requireManager()
            let id = args[0].intValue ?? 0
            let dec = (args[1].stringValue ?? "").lowercased()
            guard dec == "approved" || dec == "rejected" else { throw RpcError("Invalid decision", status: 422) }
            guard let sr = try Db.query("SELECT * FROM swap_requests WHERE id = ?", [.int(Int64(id))]).first else { throw RpcError("Swap request not found", status: 404) }
            let sid = sr["shift_id"]?.intValue ?? 0
            let targetId = sr["target_employee_id"]?.intValue ?? 0
            if dec == "approved" && targetId > 0, let sh = try Db.query("SELECT * FROM shifts WHERE id = ?", [.int(Int64(sid))]).first {
                let chk = checkConflicts(employeeId: targetId, workDate: sh["work_date"]?.stringValue ?? "", startTime: sh["start_time"]?.stringValue ?? "07:00", endTime: sh["end_time"]?.stringValue ?? "15:30", breakMins: sh["break_mins"]?.intValue ?? 30, ignoreShiftId: sid)
                if !chk.hard.isEmpty { throw RpcError("Target conflict: \(chk.hard.joined(separator: " "))", status: 422) }
            }
            try Db.transaction(immediate: true) {
                try Db.execute("UPDATE swap_requests SET status = ?, reviewed_by = ? WHERE id = ?", [.string(dec), mgr["name"] ?? .string("Manager"), .int(Int64(id))])
                if dec == "approved" {
                    let nextStatus = targetId > 0 ? "published" : "open"
                    try Db.execute("UPDATE shifts SET employee_id = ?, status = ?, notes = notes || ' [Swapped]' WHERE id = ?", [targetId > 0 ? .int(Int64(targetId)) : .null, .string(nextStatus), .int(Int64(sid))])
                }
            }
            audit(actor: mgr["name"]?.stringValue ?? "Manager", action: "review_swap", summary: "\(dec.capitalized) swap request #\(id)")
            Live.publish(channel: "swap_requests"); Live.publish(channel: "shifts")
            return .bool(true)
        }
        ServerRegistry.register("review_time_off", params: [RpcParamSpec("id", type: .int), RpcParamSpec("decision", type: .string)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let mgr = try requireManager()
            let id = args[0].intValue ?? 0
            let dec = (args[1].stringValue ?? "").lowercased()
            guard dec == "approved" || dec == "rejected" else { throw RpcError("Invalid decision", status: 422) }
            try Db.execute("UPDATE time_off SET status = ?, reviewed_by = ? WHERE id = ?", [.string(dec), mgr["name"] ?? .string("Manager"), .int(Int64(id))])
            audit(actor: mgr["name"]?.stringValue ?? "Manager", action: "review_time_off", summary: "\(dec.capitalized) time-off request #\(id)")
            Live.publish(channel: "time_off")
            return .bool(true)
        }
        ServerRegistry.register("list_staff_directory", sourceFile: "ui/actions/roster_actions.lyns") { _ in .object(listStaffDirectory()) }
        ServerRegistry.register("save_employee", params: [
            RpcParamSpec("id", type: .int), RpcParamSpec("name", type: .string), RpcParamSpec("email", type: .string),
            RpcParamSpec("departmentId", type: .int), RpcParamSpec("role", type: .string), RpcParamSpec("title", type: .string),
            RpcParamSpec("hourlyRate", type: .double), RpcParamSpec("maxHoursWeek", type: .int), RpcParamSpec("skills", type: .string)
        ], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let mgr = try requireManager()
            let id = args[0].intValue ?? 0
            let name = (args[1].stringValue ?? "").trimmingCharacters(in: .whitespaces)
            let email = (args[2].stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let did = args[3].intValue ?? 1
            let role = (args[4].stringValue ?? "staff").lowercased()
            let title = (args[5].stringValue ?? "").trimmingCharacters(in: .whitespaces)
            let rate = max(10.0, args[6].doubleValue ?? 28.0)
            let maxH = max(8, min(72, args[7].intValue ?? 40))
            let skills = args[8].stringValue ?? ""
            _ = try validate(["name": .string(name), "email": .string(email), "role": .string(role)], ["name": "required|min:2", "email": "required|email", "role": "in:manager,lead,staff"])
            let savedId: Int
            if id > 0 {
                try Db.execute("UPDATE employees SET name=?, email=?, department_id=?, role=?, title=?, hourly_rate=?, max_hours_week=?, skills=? WHERE id=?", [.string(name), .string(email), .int(Int64(did)), .string(role), .string(title), .double(rate), .int(Int64(maxH)), .string(skills), .int(Int64(id))])
                savedId = id
            } else {
                if !(try Db.query("SELECT id FROM employees WHERE LOWER(email) = ?", [.string(email)])).isEmpty { throw RpcError("Email already registered.", status: 422) }
                savedId = try Db.insertGetId("INSERT INTO employees (department_id, name, email, password_hash, role, title, hourly_rate, max_hours_week, skills, active) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1)", [.int(Int64(did)), .string(name), .string(email), .string(Auth.hash("demo1234")), .string(role), .string(title), .double(rate), .int(Int64(maxH)), .string(skills)])
            }
            audit(actor: mgr["name"]?.stringValue ?? "Manager", action: id > 0 ? "updated_employee" : "created_employee", summary: "\(id > 0 ? "Updated" : "Added") staff member \(name)")
            Live.publish(channel: "employees")
            return .int(Int64(savedId))
        }
        ServerRegistry.register("toggle_employee_active", params: [RpcParamSpec("id", type: .int)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let mgr = try requireManager()
            let id = args.first?.intValue ?? 0
            guard let emp = try Db.query("SELECT name, active FROM employees WHERE id = ?", [.int(Int64(id))]).first else { throw RpcError("Employee not found", status: 404) }
            let next = (emp["active"]?.intValue ?? 1) == 0 ? 1 : 0
            try Db.execute("UPDATE employees SET active = ? WHERE id = ?", [.int(Int64(next)), .int(Int64(id))])
            audit(actor: mgr["name"]?.stringValue ?? "Manager", action: "toggle_employee", summary: "\(next == 1 ? "Reactivated" : "Deactivated") \(emp["name"]?.stringValue ?? "")")
            Live.publish(channel: "employees")
            return .bool(next == 1)
        }
        ServerRegistry.register("get_analytics", params: [RpcParamSpec("week", type: .string, optional: true, defaultValue: .string(""))], sourceFile: "ui/actions/roster_actions.lyns") { args in
            .object(getAnalytics(week: args.first?.stringValue ?? ""))
        }
        ServerRegistry.register("dispatch_auto_schedule", params: [RpcParamSpec("week", type: .string)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let mgr = try requireManager()
            let w = mondayOf(args.first?.stringValue)
            let jid = try Queue.dispatch("auto_schedule_week", payload: ["week": .string(w), "actor": mgr["name"] ?? .string("Manager")], queue: "default", owner: mgr["id"]?.coercedString)
            return .object(["jobId": .int(jid), "week": .string(w)])
        }
        ServerRegistry.register("dispatch_payroll_export", params: [RpcParamSpec("week", type: .string)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let mgr = try requireManager()
            let w = mondayOf(args.first?.stringValue)
            let jid = try Queue.dispatch("export_payroll_csv", payload: ["week": .string(w), "actor": mgr["name"] ?? .string("Manager")], queue: "default", owner: mgr["id"]?.coercedString)
            return .object(["jobId": .int(jid), "week": .string(w)])
        }
        ServerRegistry.register("process_queued_jobs", params: [RpcParamSpec("max", type: .int, optional: true, defaultValue: .int(5))], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let ran = (try? Queue.work(queue: "default", maxJobs: max(1, min(20, args.first?.intValue ?? 5)))) ?? 0
            return .object(["processed": .int(Int64(ran)), "recent": .array(myRecentJobs(limit: 8))])
        }
        ServerRegistry.register("job_progress", params: [RpcParamSpec("jobId", type: .int)], sourceFile: "ui/actions/roster_actions.lyns") { args in
            let jid = Int64(args.first?.intValue ?? 0)
            var snap = Queue.jobProgress(jid) ?? ["job_id": .int(jid), "status": .string("queued"), "progress": .int(0), "message": .string("Waiting for worker...")]
            if let rs = snap["result"]?.stringValue, let parsed = try? LynValue.parseJSON(rs) { snap["result"] = parsed }
            return .object(snap)
        }
    }

    // MARK: - Register 4 REST Endpoints & Admin Overview

    private static func registerEndpointsAndAdmin(routes: RouteTable) {
        Admin.reset()
        Admin.group("Roster Overview", icon: "dashboard", order: 1, description: "ShiftGrid health, weekly budget forecast, and holiday calendars.")

        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/health", name: "health", sourceFile: "ui/api/endpoints.lyns") { _, _ in
            Response.json([
                "ok": .bool(true), "app": .string("ShiftGrid"),
                "employees": .int(Int64((try? Db.table("employees").count()) ?? 0)),
                "shifts": .int(Int64((try? Db.table("shifts").count()) ?? 0))
            ])
        })
        Admin.registerEndpoint(id: "endpoint:GET:/api/health", method: "GET", path: "/api/health", fn: "health", spec: AdminSpec(group: "Roster Overview", type: .stats, title: "ShiftGrid Health", order: 1), source: "ui/api/endpoints.lyns", isPublic: true)

        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/holidays", name: "holidays", sourceFile: "ui/api/endpoints.lyns") { _, args in
            let year = DemoBootstrap.asInt(args["year"])
            let country = args["country"]?.stringValue ?? "US"
            return Response.json(.array(holidaysFor(year: year, country: country).map { .object($0) }))
        })
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/roster/forecast", name: "roster_forecast", sourceFile: "ui/api/endpoints.lyns") { _, args in
            Response.json(forecastData(week: args["week"]?.stringValue ?? ""))
        })
        Admin.registerEndpoint(id: "endpoint:GET:/api/roster/forecast", method: "GET", path: "/api/roster/forecast", fn: "roster_forecast", spec: AdminSpec(group: "Roster Overview", type: .stats, title: "Weekly Budget Forecast", order: 2), source: "ui/api/endpoints.lyns", isPublic: true)

        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/payroll/{jobId}/download", name: "download_payroll", params: [RpcParamSpec("jobId", type: .int)], sourceFile: "ui/api/endpoints.lyns") { _, args in
            let jid = DemoBootstrap.asInt(args["jobId"])
            let file = (state.current.exportDir as NSString).appendingPathComponent("payroll-\(jid).csv")
            guard ownsJob(jid), let data = FileManager.default.contents(atPath: file) else {
                return Response.text("Payroll export not found", status: 404)
            }
            return Response(status: 200, headers: [
                ("Content-Type", "text/csv; charset=utf-8"),
                ("Content-Disposition", "attachment; filename=\"shiftgrid-payroll-\(jid).csv\""),
                ("Cache-Control", "no-store")
            ], body: data)
        })
    }
}
