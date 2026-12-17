import LynSwift

// What the pages read. The browser gets the fields that its code uses, by name.

struct User: Codable { let id: Int; let name: String; let email: String; let role: String; let title: String; let avatar_color: String }
struct Project: Codable { let id: Int; let code: String; let name: String; let color: String; let open_count: Int }
struct Column: Codable { let id: Int; let name: String; let color: String; let wip_limit: Int; let is_done: Bool; let prev_col_id: Int; let next_col_id: Int }
struct Sprint: Codable { let id: Int; let name: String; let status: String }

struct TaskCard: Codable {
    let id: Int; let column_id: Int; let sprint_id: Int?; let assignee_id: Int?
    let code: String; let title: String; let priority: String; let type: String; let story_points: Int
    let due_date: String?; let is_overdue: Bool; let labels: [String]; let labels_csv: String
    let assignee_name: String; let assignee_initials: String; let assignee_color: String
    let check_total: Int; let check_done: Int; let comments_count: Int; let attachments_count: Int
}

struct BoardData: Codable {
    let project: Project; let columns: [Column]; let sprints: [Sprint]; let activeSprintId: Int
    let tasks: [TaskCard]; let users: [User]
}

struct MovedTask: Codable { let wipExceeded: Bool; let wipLimit: Int; let columnCount: Int; let columnName: String }
struct CreatedTask: Codable { let id: Int; let code: String }
struct ChecklistItem: Codable { let text: String; let done: Bool }
struct Comment: Codable { let id: Int; let author: String; let body: String; let at: String }
struct Attachment: Codable { let id: Int; let file_name: String; let size_kb: Int; let download_url: String }

struct TaskDetail: Codable {
    let id: Int; let code: String; let title: String; let description: String; let column_id: Int; let sprint_id: Int?
    let priority: String; let type: String; let story_points: Int; let assignee_id: Int?; let due_date: String?; let labels: String
    let checklist: [ChecklistItem]; let comments: [Comment]; let attachments: [Attachment]
}

struct SprintTask: Codable { let id: Int; let code: String; let title: String; let priority: String; let story_points: Int; let assignee_name: String; let is_done: Bool }
struct SprintPlan: Codable {
    let id: Int; let name: String; let goal: String; let status: String; let start_date: String; let end_date: String
    let total_pts: Int; let done_pts: Int; let pct: Int; let tasks: [SprintTask]
}
struct SprintsData: Codable { let project: Project; let projects: [Project]; let sprints: [SprintPlan]; let backlog: [SprintTask]; let activeSprintId: Int }
struct SprintChange: Codable { let status: String; let rolledOver: Int }

struct Member: Codable {
    let id: Int; let name: String; let title: String; let avatar_color: String; let capacity_pts: Int
    let open_tasks: Int; let open_pts: Int; let done_pts: Int; let urgent: Int; let bugs: Int; let utilization_pct: Int; let status: String
}
struct TeamData: Codable { let members: [Member]; let unassignedCount: Int; let unassignedPts: Int; let sentDigestsCount: Int; let lastDigest: String }

struct Activity: Codable { let id: Int; let actor: String; let summary: String; let at: String }
struct CronTask: Codable { let name: String; let expression: String; let description: String; let nextRun: String }
struct JobResult: Codable { let summary: String?; let downloadUrl: String? }
struct JobState: Codable { let job_id: Int; let status: String; let progress: Int; let message: String?; let error: String?; let result: JobResult? }
struct InsightsData: Codable {
    let project: Project; let projects: [Project]; let totalTasks: Int; let priorities: [String: Int]
    let activities: [Activity]; let recentJobs: [JobState]; let scheduledTasks: [CronTask]
}

struct StartedJob: Codable { let jobId: Int }
struct SentDigest: Codable { let jobId: Int; let to: String }
