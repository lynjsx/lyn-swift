# Lyn Studio

Studio is a page about your app, for you while you build it. `lyns serve` puts it at `/_lyn/studio`.

| Tab | Shows |
| --- | --- |
| Overview | How many components, pages, endpoints and functions there are, recent errors, and the values from `.env` with secrets hidden |
| Routes & RPC | Pages, endpoints and server functions with their parameters and guards. Try a function under RPC Playground |
| Auth & Middleware | Every route with its guards. Sign in as another user |
| Database | The tables, and a box for SQL |
| UI & Generator | The [UI components](ui-components.md), and the generator for a page over a table |
| Profiler | The last 80 requests: time, status, SQL, what was sent, and errors |
| Diagnostics | What `lyns check` finds |

For your app's own administration, which works in production too, see the [admin console](admin.md).

## Things to do with it

**Find a slow page.** Open the page, then the Profiler, and press Inspect. It lists the request's SQL with the time of each query. Many that look alike mean that a list runs one for each row: load
[relations](database.md#models) together.

**See the app as someone else.** In Auth & Middleware, pick an account from your `users` table. You are signed in as that user until you stop.

**Check the guards.** The same tab lists every page, every endpoint and every function that a browser can call, with their guards. Those without one are open to everyone, and that includes functions you only wrote for one
button. The functions of the admin console are in the list too, but answer only there.

**Try SQL.** The box runs one `SELECT` and shows up to 200 rows. Statements that write need the box "Allow write queries".

## What doesn't work in 0.1.0

- **Database**: Browse says "Empty table" for every table, and Migrations shows no names. Use `SELECT * FROM notes` in the box for SQL, and [`lyns migrate:status`](database.md#migrations).
- **Jobs** aren't shown. Use [`queue:status`](queue-and-schedule.md#when-a-job-fails).
- Some values are missing or read `undefined`, such as the time of the last compile, and the path and the SQL time in the Profiler's list.
- "Share Online" and the previews of shared components aren't there.

## The data behind it

The same as JSON, for scripts of your own. Each is a `GET` of `/_lyn/studio/api/…`:

| | |
| --- | --- |
| `overview`, `routes`, `middlewares`, `services`, `diagnostics` | About the app |
| `db/tables`, `db/rows?table=notes&page=1`, `migrations`, `queue` | About the database |
| `profiler` | The requests, the newest first |

```bash
curl -s 'http://127.0.0.1:8080/_lyn/studio/api/db/rows?table=users'
```

## Who can open it

Studio can read your database and act as any user, so it is strict:

- It isn't there in production: `App.enableStudio() cannot be enabled in production (H-01)`.
- Only requests from this machine are answered (`Lyn Studio only accepts loopback connections`), and not those that a proxy passes on.
- The address has to be `localhost`, a name ending in `.localhost`, or an IP address. A name such as `myapp.test` is refused, since any website could point its name at your machine. Allow yours with
  `LYN_STUDIO_HOSTS=myapp.test`.
- Requests from pages of other sites are refused.

Values in `.env` are hidden when their name contains `SECRET`, `KEY`, `PASSWORD`, `PASS`, `TOKEN`, `AUTH`, `PRIVATE`, `CREDENTIAL`, `DSN` or `WEBHOOK`. The Profiler keeps its list in
`.lyn-cache/studio-profiler.json`, readable by you only. Passwords and the cookie and authorization headers are taken out.
