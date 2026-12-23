# ShiftGrid: a hospital's shift roster

A full app in Swift: `.lyns` pages and functions, ordinary Swift files, CSS, SQLite. No JavaScript of its own.

```bash
./bin/lyns serve examples/roster --port 8082   # the first start compiles the app and Lyn-Swift
```

- `/`: the week, per employee and day. Click a cell to schedule: the rules (overlaps, days off, 10 hours of rest, overtime) answer while you edit.
  Copy the previous week, publish drafts, claim open shifts, or let a background job fill them.
- `/requests`: swaps and time off, asked for by staff and decided by managers.
- `/staff`: people, departments, rates, skills and hours.
- `/analytics`: labor cost against the budget, overtime, a payroll CSV made by a job, the audit trail. For managers and leads: other
  staff see nobody's pay, nor what a week costs.
- `/_lyn/studio` and `/_lyn/admin`: Lyn Studio, and the admin console with the app's health and its budget forecast.

You start signed in as the operations manager. "Switch Role" shows what leads and staff see; everybody's password is `demo1234`.

With `LYN_ENV=production` it is no demo: nobody is signed in at first, "Switch Role" is gone and `demo1234` opens nothing. Set `APP_KEY` (it signs links to files) and
`FIRST_PASSWORD`, the password of the staff that a new database starts with and of those you add. `ADMIN_PASSWORD` opens the admin console.
`DEMO_LOGIN=on` lets visitors use the demo's accounts all the same: for a public demo with nothing real in it.

## Where things are

| | |
| --- | --- |
| `ui/pages`, `ui/components` | The pages, their layout, the job's progress bar |
| `ui/actions/roster_actions.lyns` | The functions that the pages call |
| `ui/api` | REST (health, holidays, forecast, the payroll file) and the admin console's panels (`@Admin`) |
| `app/bootstrap.swift` | What runs before the first request: migrations, accounts, gates, jobs, schedules |
| `app/roster.swift` | The calendar, the rules for a shift, the week's changes and what the pages read |
| `app/jobs.swift`, `seed.swift` | Auto-fill and the payroll export; the data a new database starts with |
| `app/models.swift` | What the pages read: structs, whose fields the browser gets by name |
| `database/migrations` | The tables. The database is `database/app.sqlite`, or what `DB_DSN` in `.env` says |

The pages run the jobs themselves, so the demo is one program. A worker does the same: `./bin/lyns queue:work examples/roster`.
