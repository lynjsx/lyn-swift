# SprintFlow: projects, sprints and a drag-and-drop board

A full app in Swift: `.lyns` pages and functions, ordinary Swift files, CSS, SQLite. No JavaScript of its own.

```bash
./bin/lyns serve examples/kanban --port 8081   # the first start compiles the app and Lyn-Swift
```

- `/`: the board. Drag cards, filter (the URL follows), edit a task with its checklist, comments and files.
- `/sprints`: plan sprints by dragging; a background job balances who does what.
- `/team`: each person's load, and a digest by mail (in development, to `storage/mail.log`).
- `/insights`: a CSV export made by a job, scheduled tasks, the activity stream.
- `/_lyn/studio` and `/_lyn/admin`: Lyn Studio, and the admin console with 13 panels, CSV imports, roles and groups.

You start signed in as the workspace's admin. "Switch Role" shows what leads and members see; everybody's password is `demo1234`.

With `LYN_ENV=production` it is no demo: nobody is signed in at first, "Switch Role" is gone and `demo1234` opens nothing. Set `APP_KEY` (it signs links to files) and
`FIRST_PASSWORD`, the password of the six people that a new database starts with and of those you add. `ADMIN_PASSWORD` opens the admin console.
`DEMO_LOGIN=on` lets visitors use the demo's accounts all the same: for a public demo with nothing real in it.

## Where things are

| | |
| --- | --- |
| `ui/pages`, `ui/components` | The pages, their layout, the job's progress bar |
| `ui/actions/kanban_actions.lyns` | The functions that the pages call |
| `ui/api/endpoints.lyns` | REST: health, metrics, uploads and downloads |
| `app/bootstrap.swift` | What runs before the first request: migrations, accounts, gates, roles, jobs, schedules |
| `app/board.swift`, `jobs.swift`, `admin.swift` | The board's queries and changes, the background jobs, the admin panels |
| `app/models.swift` | What the pages read: structs, whose fields the browser gets by name |
| `database/migrations` | The tables. The database is `database/app.sqlite`, or what `DB_DSN` in `.env` says |

The pages run the jobs themselves, so the demo is one program. A worker does the same: `./bin/lyns queue:work examples/kanban`, and
`./bin/lyns schedule:work examples/kanban` for the scheduled tasks.
