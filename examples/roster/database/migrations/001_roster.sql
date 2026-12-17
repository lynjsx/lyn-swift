CREATE TABLE departments (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    code TEXT NOT NULL UNIQUE,
    name TEXT NOT NULL,
    color TEXT NOT NULL DEFAULT '#3b82f6',
    min_daily_staff INTEGER NOT NULL DEFAULT 2,
    weekly_budget REAL NOT NULL DEFAULT 4500.0
);
CREATE TABLE employees (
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
);
CREATE TABLE shifts (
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
);
CREATE INDEX idx_shifts_date_dept ON shifts (work_date, department_id);
CREATE INDEX idx_shifts_emp_date ON shifts (employee_id, work_date);
CREATE TABLE swap_requests (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    shift_id INTEGER NOT NULL,
    requester_id INTEGER NOT NULL,
    target_employee_id INTEGER NULL,
    reason TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending',
    reviewed_by TEXT NULL,
    created_at INTEGER NOT NULL
);
CREATE TABLE time_off (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    employee_id INTEGER NOT NULL,
    start_date TEXT NOT NULL,
    end_date TEXT NOT NULL,
    type TEXT NOT NULL DEFAULT 'pto',
    reason TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending',
    reviewed_by TEXT NULL,
    created_at INTEGER NOT NULL
);
CREATE TABLE audit_logs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    actor_name TEXT NOT NULL,
    action TEXT NOT NULL,
    summary TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
-- down
DROP TABLE audit_logs;
DROP TABLE time_off;
DROP TABLE swap_requests;
DROP TABLE shifts;
DROP TABLE employees;
DROP TABLE departments;
