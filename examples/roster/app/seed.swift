import Foundation
import LynSwift

/// The workspace a new database starts with: departments, staff, this week's shifts, requests.
func seedIfEmpty() throws {
    guard try Db.table("departments").count() == 0 else { return }
    let now = unixTime()
    let pwHash = try Auth.hash(firstPassword())
    let mon = Roster.mondayOf()
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    let monDate = Roster.parseDate(mon) ?? Date()
    let day: (Int) -> String = { formatDate(cal.date(byAdding: .day, value: $0, to: monDate) ?? monDate) }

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
    Roster.audit(actor: "Elena Vance", action: "seed", summary: "Initialized ShiftGrid workspace with 5 departments, 12 staff, and weekly schedule.")
}
