import Foundation
import LynSwift

/// Background jobs: bootstrap.swift registers them, `lyns queue:work` (or `dist/app queue:work`) runs them.
enum Jobs {
    static func runAutoScheduleJob(payload: [String: LynValue], job: JobContext) throws {
        let week = Roster.mondayOf(payload["week"]?.stringValue)
        let actor = payload["actor"]?.stringValue ?? "ShiftGrid Worker"
        let days = Roster.weekDays(week)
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
            let sHrs = Roster.paidHours(startTime: st, endTime: et, breakMins: brk)

            var bestEmp: [String: LynValue]?
            var bestScore = Double.greatestFiniteMagnitude
            for emp in activeEmps {
                guard let eid = emp["id"]?.intValue else { continue }
                let chk = Roster.checkConflicts(employeeId: eid, workDate: wd, startTime: st, endTime: et, breakMins: brk, ignoreShiftId: sid)
                if !chk.hard.isEmpty { continue }
                let curShifts = (try? Db.query("SELECT start_time, end_time, break_mins FROM shifts WHERE employee_id = ? AND work_date >= ? AND work_date <= ?", [.int(Int64(eid)), .string(week), .string(endIso)])) ?? []
                let curH = curShifts.reduce(0.0) { $0 + Roster.paidHours(startTime: $1["start_time"]?.stringValue ?? "07:00", endTime: $1["end_time"]?.stringValue ?? "15:30", breakMins: $1["break_mins"]?.intValue ?? 30) }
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
        Roster.audit(actor: actor, action: "auto_schedule", summary: msg)
        Live.publish(channel: "shifts")
        job.progress(100, message: msg, result: .object([
            "summary": .string(msg),
            "week": .string(week), "assigned": .int(Int64(assigned)), "unfilled": .int(Int64(unfilled)),
            "details": .array(details.map { .string($0) })
        ]))
    }

    static func runPayrollExportJob(payload: [String: LynValue], job: JobContext) throws {
        let week = Roster.mondayOf(payload["week"]?.stringValue)
        let actor = payload["actor"]?.stringValue ?? "ShiftGrid Worker"
        let endIso = Roster.weekDays(week).last?["date"]?.stringValue ?? week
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
            let hrs = shifts.reduce(0.0) { $0 + Roster.paidHours(startTime: $1["start_time"]?.stringValue ?? "07:00", endTime: $1["end_time"]?.stringValue ?? "15:30", breakMins: $1["break_mins"]?.intValue ?? 30) }
            let cap = Double(emp["max_hours_week"]?.intValue ?? 40)
            let rate = emp["hourly_rate"]?.doubleValue ?? 28.0
            let regH = min(hrs, cap)
            let otH = max(0.0, hrs - cap)
            let regPay = round2(regH * rate)
            let otPay = round2(otH * rate * Roster.overtimeMultiplier)
            let totPay = round2(regPay + otPay)
            totalCost += totPay; totalOt += otH
            csv += Csv.line([
                emp["name"]?.stringValue ?? "", deptName[emp["department_id"]?.intValue ?? 0] ?? "",
                emp["role"]?.stringValue ?? "", String(shifts.count),
                String(format: "%.2f", regH), String(format: "%.2f", otH), String(format: "%.2f", rate),
                String(format: "%.2f", regPay), String(format: "%.2f", otPay), String(format: "%.2f", totPay)
            ])
            job.progress(min(90, 20 + Int(Double(idx + 1) / Double(total) * 70.0)), message: "Processed \(emp["name"]?.stringValue ?? "")...")
        }

        try Storage.disk("local").put("payroll/\(job.id).csv", data: Data(csv.utf8))
        let msg = "Exported payroll for \(emps.count) employees ($\(formatMoney2(totalCost)))."
        Roster.audit(actor: actor, action: "payroll_export", summary: msg)
        job.progress(100, message: msg, result: .object([
            "summary": .string(msg),
            "week": .string(week), "rows": .int(Int64(emps.count)),
            "overtimeHours": .double(round2(totalOt)),
            "totalCost": .double(round2(totalCost)),
            "downloadUrl": .string("/api/payroll/\(job.id)/download")
        ]))
    }
}
