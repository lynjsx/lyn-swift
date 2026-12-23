import LynSwift

// What the pages read. The browser gets the fields that its code uses, by name.
// `isManager` says whether it is for a manager or a lead. It comes with the data, so an open page follows a change of role.

struct Persona: Codable { let id: Int; let name: String; let role: String; let title: String }
struct Department: Codable { let id: Int; let code: String; let name: String; let color: String; let min_daily_staff: Int; let weekly_budget: Double }

struct Day: Codable { let date: String; let dow: String; let label: String; let isToday: Bool; let isWeekend: Bool }
struct Shift: Codable {
    let id: Int; let employee_id: Int?; let department_id: Int; let work_date: String; let start_time: String; let end_time: String
    let break_mins: Int; let shift_type: String; let status: String; let notes: String
    let dept_code: String; let dept_color: String; let hours: Double
}
/// A row of the roster: shifts and days off by date.
struct RosterRow: Codable {
    let id: Int; let department_id: Int; let name: String; let title: String; let skills: String
    let dept_code: String; let dept_color: String; let max_hours_week: Int
    let week_hours: Double; let overtime_hours: Double; let util_pct: Int
    let shifts: [String: [Shift]]; let off: [String: String]
}
struct Coverage: Codable { let date: String; let dow: String; let label: String; let assigned: Int; let open: Int; let target: Int; let shortfall: Int }
struct WeekSummary: Codable { let assigned: Int; let open: Int; let draft: Int; let published: Int; let hours: Double; let overtime: Double; let cost: Double? }
struct RosterWeek: Codable {
    let isManager: Bool; let week: String; let year: Int; let prevWeek: String; let nextWeek: String; let weekLabel: String
    let days: [Day]; let departments: [Department]; let employees: [RosterRow]; let openShifts: [String: [Shift]]
    let coverage: [Coverage]; let summary: WeekSummary
}

struct Conflicts: Codable { let hard: [String]; let warnings: [String]; let hours: Double }
struct SavedShift: Codable { let id: Int; let warnings: [String] }
struct CopiedWeek: Codable { let copied: Int; let skipped: Int }

struct Swap: Codable {
    let id: Int; let work_date: String; let start_time: String; let end_time: String; let dept_code: String; let dept_color: String
    let requester_name: String; let target_name: String; let reason: String; let status: String; let reviewed_by: String?
}
struct TimeOff: Codable {
    let id: Int; let employee_name: String; let dept_code: String; let start_date: String; let end_date: String
    let type: String; let reason: String; let status: String; let reviewed_by: String?
}
struct MyShift: Codable { let id: Int; let work_date: String; let start_time: String; let end_time: String; let dept_code: String }
struct RequestsData: Codable { let isManager: Bool; let swaps: [Swap]; let timeOff: [TimeOff]; let myShifts: [MyShift]; let employees: [Persona]; let pendingCount: Int }

struct StaffMember: Codable {
    let id: Int; let department_id: Int; let name: String; let email: String; let role: String; let title: String
    let hourly_rate: Double; let max_hours_week: Int; let skills: String; let skill_list: [String]; let active: Bool
    let dept_code: String; let dept_color: String; let week_hours: Double; let util_pct: Int
}
struct StaffData: Codable { let isManager: Bool; let weekLabel: String; let departments: [Department]; let employees: [StaffMember] }

struct DepartmentCost: Codable { let id: Int; let name: String; let color: String; let budget: Double; let cost: Double; let hours: Double; let pct: Int }
struct Overtime: Codable { let name: String; let dept_code: String; let hours: Double; let cap: Int; let overtime: Double; let cost: Double }
struct AuditLine: Codable { let id: Int; let actor: String; let summary: String; let time: String }
struct JobResult: Codable { let summary: String?; let downloadUrl: String?; let details: [String]? }
struct JobState: Codable { let job_id: Int; let status: String; let progress: Int; let message: String?; let error: String?; let result: JobResult? }
struct AnalyticsData: Codable {
    let week: String; let prevWeek: String; let nextWeek: String; let weekLabel: String; let summary: WeekSummary
    let departments: [DepartmentCost]; let overtimeList: [Overtime]; let audit: [AuditLine]; let jobs: [JobState]
}

struct StartedJob: Codable { let jobId: Int; let week: String }
