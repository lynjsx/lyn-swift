# Blind security review — lyn-swift v0.3.0 (2026-12-20)

Fifth blind black-box review in the series (one agent, HTTP-only, no source/binary access).
Four demo apps built as **production** binaries (`lyns build` → `dist/app`) and run with
`LYN_ENV=production`, a distinct 48-char `APP_KEY` each, `LYN_TRUSTED_PROXIES=127.0.0.1`,
and a strong non-demo `FIRST_PASSWORD` (production seeding requires it, and login refuses a
password equal to the public demo password). Ports: coop 8801, kanban 8802, roster 8803, site 8804.
My local checkout was behind (v0.1.0); reviewed v0.3.0 unpacked in scratch.

## Verdict: framework baseline holds — 0 framework findings

As with the C / Rust / Elixir / Dart reviews, the **framework** security baseline held end to end.
Everything the agent found is **demo-app logic / authorization**, verified by me in source and (for the
top items) re-verified live.

**Correctly defended (framework + demos):**
- CSRF: foreign `Origin` refused, `X-Lyn-Rpc: 1` required, `application/json`-only — defeats form CSRF.
- Sessions: id rotates on login, sign-out invalidates server-side, cookies `HttpOnly; Secure; SameSite=Lax`.
- All governance/money **write** paths in coop/kanban/roster are role-gated (`staffMember()`, `director()`,
  `Roster.requireManager()`, `Board.requireLead()`), including self-privilege-escalation (`employeesSaveRoles`)
  and self-approval of one's own loan.
- coop savings/store validation (negative/overdraft/IDOR/price/stock) thorough; deposit-to-others and
  negative amounts blocked. roster payroll CSV gated + per-user scoped. kanban escapes stored input (no XSS).
  site blocks traversal, escapes reflected path, exposes no dev surface. Anonymous callers blocked on all RPCs.
- **This port correctly gates the two Highs that recurred elsewhere:** the passwordless `switchDemo` returns
  403 in production, the demo password returns 401, and kanban/roster guest auto-elevation is gated behind
  `Env.isProduction()`. Verified live.

## Findings (all demo-app; verified in source + live where noted)

### F-1 (High, coop) — a member can clear their own loan debt for free via "cash" repayment
`loansRepay(loanId, method)` with `method == "cash"` marks the installment paid, reduces
`remainingBalance`, credits treasury `cashOnHand`, and grants +15 reward points — but moves **no money
from the borrower** (the "savings" path debits `regularSavings`; the "cash" path debits nothing). The guard
is `loan.memberId == me.id || me.isStaff`, so the borrower can self-post cash repayments and zero their loan
for free. "Cash" repayment models staff confirming physical cash received, so it should be **staff-only**.
Agent repro: carla LN-2026-0001 20,705.81 → 15,529.36 in one call. Verified in source (`loans.lyns:34`).

### F-2 (High, coop) — self-deposit mints balance with no funding source
`savingsDeposit(targetMemberId, accountType, amount, note)`: `me = targetMemberId == self ? activeMember() : staffMember()`.
Depositing to **self** needs no staff role; it credits the account and `treasury.cashOnHand += sum` with no
funding source. Share capital is loan collateral and regular savings is store-spendable, so it is real value.
Verified live: carla self-deposited ₱100,000 to `share_capital` (32,000 → 132,000). Deposit-to-others and
negative amounts correctly refused (403 / 422). (`savings.lyns:27`). Recurring demo money-model flaw; higher
impact here than in other ports because of the collateral/spendable angle. Fix: posting a deposit should be a
teller (staff) action; members get balance-checked withdraw/transfer only.

### F-3 (High, coop) — authenticated-but-not-role-checked reads leak governance / PII / treasury
`loadApprovals`, `loadBoard`, `loadPettyCash` only call `activeMember()` (authenticated) — no role check —
while their write counterparts require `staffMember()` / `director()`. So the lowest-privilege member reads:
- `loadApprovals`: pending applicants' PII + the loan-approval pipeline + vouchers.
- `loadBoard`: resolutions & board votes, director names, and **treasury `cashOnHand`**.
- `loadPettyCash`: petty-cash fund + all vouchers.
Verified live: carla got board resolutions/votes and the petty-cash fund+vouchers; **anonymous is correctly
401**. (`governance.lyns:7,86,129`).
**Correction to the agent:** `loadEmployees` (`administration.lyns:8`) does gate salary
(`salary: me.isStaff ? m.monthlySalary : nil`), so salaries are **not** leaked to a plain member there — only
the member roster (names/codes/roles/director flags) and a 25-row audit log are. Lower impact than the other three.
Fix: gate these loaders to the same roles as their writes.

### F-4 (Medium, roster) — any staff reads every employee's hourly rate
`list_staff_directory` and `get_analytics` are `@Auth` only. `Roster.listStaffDirectory()` returns the full
`employees` rows via `SELECT *` + `Auth.stripPassword` (only the password hash is stripped), so `hourly_rate`
is exposed to any authenticated staff member (e.g. priya), along with labor-cost analytics. Write paths
(`save_employee`, `toggle_employee_active`) require `Roster.requireManager()`. (`roster_actions.lyns:198,242`,
`roster.swift:466`). Fix: project away `hourly_rate` for non-managers, or gate these reads to managers/leads.

### F-5 (Low/nit, kanban) — member can dispatch export jobs and run the queue
`dispatch_project_export` and `process_kanban_jobs` are `@Auth` only, while the sibling
`trigger_scheduled_tasks` requires `Board.requireLead()`. Impact is low: `job_progress` enforces `owns_job`
(per-user scoped), export downloads are auth-gated + per-user scoped, and cross-project read is by design;
a bogus `projectId` just yields an empty job owned by the caller. (`kanban_actions.lyns:247,253`). Minor
consistency nit.

## State left behind
Throwaway scratch SQLite instances (reseeded on restart). Residual mutations from verification: carla's
share capital (+100k) and loan balance/points, a kanban comment + export jobs, priya's claimed shift.
Servers stopped; agent report with full curls at `/Volumes/1tb_External/lyn-scratch/blind-swift/agent/report.md`.

## Pattern across the series
Framework solid in all five ports (c, rust, elixir, dart, swift). The recurring **demo-app** gap is the coop
money model (self-deposit mint; here also free cash loan-repay) plus read-authz that lags behind write-authz.
swift notably fixed the passwordless-switch / demo-password / guest-auto-admin Highs that dart & elixir shipped.
These are framework-independent app bugs, so they do **not** imply framework analogues in other ports (unlike
the feedback1 white-box findings, which do).

## Remediation (PR security-fixes-blind-review, 2026-12-20)
All fixes are demo-app only; no framework code changed. `swift test` → 115/115 pass (CoopAppTests +
RosterAppTests exercise the exact behaviours below).

- **F-1 (cash loan-repay)** `loansRepay` now refuses `method == "cash"` for non-staff (403), after the
  existing ownership 404 — so `loansRepay(othersLoan,"cash")` by a member still 404s (test stays green).
  The savings path stays self-service. `loans.lyns` page hides the "Pay (Cash)" button from non-staff.
- **F-2 (self-deposit mint)** `savingsDeposit` is now `staffMember()`-only (a teller posts for any member,
  crediting `targetMemberId`); a plain member self-deposit → 403. `savings.lyns` hides the Deposit tab from
  members and defaults them to Withdraw.
- **F-3 (read-authz lag)** Kept the shipped design — a member may open the management pages **read-only**
  (CoopAppTests asserts `/approvals` "read-only mode" and `/employees` with salary withheld) — and fixed the
  **leak by redaction, not by locking members out**: `loadApprovals`/`loadBoard`/`loadPettyCash` return
  empty/zeroed data to non-staff (no other members' PII, loans, vouchers, board votes, treasury cash, or
  petty-cash balance), mirroring how `loadEmployees` already withholds salary. `loadEmployees` also withholds
  the audit trail from non-staff (roster of names/codes stays visible, as before). An earlier draft that gated
  the loaders to staff + redirected the pages was reverted because it removed an intended, test-covered feature.
- **F-4 (hourly rate / labor cost)** `get_analytics` now requires `Roster.requireManager()`; `/analytics`
  redirects non-managers and its nav link is hidden from them. `listStaffDirectory` zeroes `hourly_rate` for
  non-managers (kept non-optional for Codable) and `staff.lyns` hides the Rate stat unless `isManager`.
- **F-5 (kanban job dispatch)** Accepted as designed, not changed: the export CSV contains only task data every
  signed-in member already sees on the shared board (projects are not member-scoped in this demo), jobs are
  per-user owned (`owns_job`), and gating `process_kanban_jobs` to Lead would break a member's own
  export→process→download flow. Documented as a deliberate demo convenience.
