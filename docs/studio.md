# Lyn Studio

Studio is a page about your app, for you while you build it. `lyns serve` puts it at `/_lyn/studio`.

| Tab | Shows |
| --- | --- |
| Overview | How many components, pages, endpoints and functions there are, recent errors, and the values from `.env` with the middle of secrets hidden |
| Routes & RPC | Pages, endpoints and server functions with their parameters and guards. Try a function under RPC Playground |
| Components | The [component graph](#the-component-graph): props, what renders what, layouts, and who reads or writes each context |
| Auth & Middleware | Every route with its guards. Sign in as another user |
| Database | The tables and their rows, a box for SQL, the migrations, and the jobs: what waits, how far each is, and what failed |
| UI & Generator | The [UI components](ui-components.md), and the generator for a page over a table |
| Profiler | The last 80 requests: time, status, SQL, what was sent, and errors |
| Diagnostics | What `lyns check` finds |

For your app's own administration, which works in production too, see the [admin console](admin.md).

## The component graph

The Components tab draws every component of the project as a box: pages (with their route), layouts and components, in columns from
the pages to what they render.

- **Renders**: an arrow from a component to each component it uses, labelled with the props it passes (`title, count, children`). Tags
  inside `{...}` count too, such as `{rows.map { r in <Row row={r} /> }}`. A layout's dashed arrow points to the pages it wraps.
- **Contexts**: shared browser state (`var cart: [String] = context("cart", [])`) and request values on the server
  (`try Context.get("me")`) as round boxes. An orange arrow goes from each component that writes a context (a handler or other code
  changes the variable: `cart.append(sku)`, `open = true`; or `Context.set`/`define`/`forget`, in the bootstrap file too), a dotted one to
  each component that only reads it.
- Click a box for its details: the props with their types and defaults, what it renders and with which props, who renders it (and a
  required prop they leave out), the layouts around it, and its contexts. Clicking a context lists who writes and who reads it.
- The list on the left filters by name, route or file; scroll to zoom and drag to move. Components that nothing renders, and what
  `lyns check` finds wrong in the files, are listed when nothing is selected. A file that can't be read is left out; one that doesn't
  compile is still drawn, with its routes and its contexts as written.

The graph is what the compiler reads: the functions with a capital first letter, their parameters as written (a prop is required unless
it has a default or an optional type), the pages and layouts the app's routes have, and the `context()` declarations the compiler found.
A component's id is its name, since the project's files share their names.

## Things to do with it

**Find a slow page.** Open the page, then the Profiler, and press Inspect. It lists the request's SQL with the time of each query. Many that look alike mean that a list runs one for each row: load
[relations](database.md#models) together.

**See the app as someone else.** In Auth & Middleware, pick an account from your `users` table. You are signed in as that user until you stop.

**Check the guards.** The same tab lists every page, every endpoint and every function that a browser can call, with their guards. Those without one are open to everyone, and that includes functions you only wrote for one
button. The functions of the admin console are in the list too, but answer only there.

**Try SQL.** The box runs one `SELECT` and shows up to 200 rows as a table, one column per field (`NULL` marked, JSON values
shown inline); **JSON** shows the raw response. Statements that write need the box "Allow write queries".

**Copy a secret.** Under Overview, Environment (.env), a secret shows with its middle hidden (`sk_l••••••••3f9a`; values under
8 characters are hidden whole). **Unmask** shows the full value and **Copy** copies it. Both fetch it then from
`POST /_lyn/studio/api/env/reveal`, which only Studio's own page can call (the `X-Lyn-Studio: 1` header, same origin) and
which only gives values loaded from `.env` files, not the process environment.

## The data behind it

The same as JSON, for scripts of your own. Each is a `GET` of `/_lyn/studio/api/…`:

| | |
| --- | --- |
| `overview`, `routes`, `middlewares`, `services`, `diagnostics` | About the app |
| `graph` | The component graph |
| `db/tables`, `db/rows?table=notes&page=1`, `migrations`, `queue` | About the database |
| `profiler` | The requests, the newest first |

```bash
curl -s 'http://127.0.0.1:8080/_lyn/studio/api/db/rows?table=users'
```

`graph` answers `{components: [{id, name, file, line, kind, route, layouts, props: [{name, type, required, default}], renders: [{component,
tag, props, line}], contexts: [{id, key, kind, access, variable}]}], contexts: [{id, key, kind, default, readers, writers}], problems: [{file,
line, message}]}`. `kind` is `page`, `layout` or `component`; a context's `kind` is `client` for `context()` and `server` for `Context`.
Every Lyn port answers it in this shape and draws it with the same view.

## Who can open it

Studio can read your database and act as any user, so it is strict:

- It isn't there in production: `App.enableStudio() cannot be enabled in production (H-01)`.
- Only requests from this machine are answered (`Lyn Studio only accepts loopback connections`), and not those that a proxy passes on.
- The address has to be `localhost`, a name ending in `.localhost`, or an IP address. A name such as `myapp.test` is refused, since any website could point its name at your machine. Allow yours with
  `LYN_STUDIO_HOSTS=myapp.test`.
- Requests from pages of other sites are refused.

The middle of a value in `.env` is hidden when their name contains `SECRET`, `KEY`, `PASSWORD`, `PASS`, `TOKEN`, `AUTH`, `PRIVATE`, `CREDENTIAL`, `DSN` or `WEBHOOK`. The Profiler keeps its list in
`.lyn-cache/studio-profiler.json`, readable by you only. Passwords and the cookie and authorization headers are taken out.
