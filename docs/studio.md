# Lyn Studio

Studio is a page about your app, for you while you build it. `lyns serve` puts it at `/_lyn/studio`. It is the same page in every Lyn port.

| Tab | Shows |
| --- | --- |
| Overview | How many components, pages, endpoints and functions there are and recent errors; the values from `.env` with the middle of secrets hidden; what is in the [cache](cache.md), to forget one entry or all |
| Routes & RPC | Pages, endpoints and server functions with their parameters, guards and callers, and [remote services](microservices.md). Try a function under RPC Playground |
| Components | The [component graph](#the-component-graph): props, what renders what, layouts, and who reads or writes each context |
| Auth & Middleware | Sign in as another user, every route with its guards, and the middleware |
| Database | The tables and their rows, a box for SQL, the migrations, and the jobs: what waits, how far each is, and what failed |
| UI & Generator | The [UI components](ui-components.md), the [Online Explorer](#the-online-explorer), the generator for a page over a table, and bundles to export and install |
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

**Try SQL.** The box runs one statement that only reads (`SELECT`, `WITH`, `VALUES`, `EXPLAIN`, some `PRAGMA`s) and shows up to 200 rows, on a connection that refuses to write meanwhile. Statements that write need the
box "Allow write queries". When Studio isn't sure that a statement only reads, it says why and doesn't run it.

**Copy a secret.** Under Overview, Environment (.env), a secret shows with its middle hidden (`sk_l••••••••3f9a`; values under
8 characters are hidden whole). **Unmask** shows the full value and **Copy** copies it. Both fetch it then from
`POST /_lyn/studio/api/env/reveal`, which only Studio's own page can call (the `X-Lyn-Studio: 1` header, same origin) and
which only gives values loaded from `.env` files, not the process environment.

## The Online Explorer

UI & Generator, Online Explorer lists the components of a GitHub repository, [lynjsx/swift-components](https://github.com/lynjsx/swift-components) unless you name another. It shows a component's code and guides, and
installs it into your `components` folder. `lyn-ui.lock.json` then says which commit the file came from and its checksum: commit it with your project.

**A demo is somebody else's program, run on your computer.** Studio asks before it runs one of a repository that isn't the default. The demo is compiled in a folder of its own and gets nothing of your project: no `.env`, no
keys. macOS's sandbox, or Landlock and seccomp on Linux, keeps it from the network, from your files and from starting programs, and it ends after 10 seconds or with 512 MB of memory. That is a layer, not a container:
read code that you don't trust before you run it. On a Linux without Landlock (before 5.13), a demo isn't run at all.

## The data behind it

The same as JSON, for scripts of your own: `/_lyn/studio/api/…`. Every Lyn port has the same calls and answers.

| | |
| --- | --- |
| `GET overview`, `routes`, `middlewares`, `services`, `diagnostics`, `cache`, `ui/catalog`, `impersonation` | About the app |
| `GET graph` | The component graph |
| `GET db/tables`, `db/rows?table=notes&page=1&perPage=25`, `migrations`, `queue` | About the database |
| `GET profiler` | The requests, the newest first |
| `POST …` | What the buttons do, such as `db/query`, `migrations/run` and `queue/retry`: with the header `X-Lyn-Studio: 1` and a JSON object |

```bash
curl -s 'http://127.0.0.1:8080/_lyn/studio/api/db/rows?table=users'
```

Whole numbers past 2^53 are text in the answers, since JavaScript would round them.

`graph` answers `{components: [{id, name, file, line, kind, route, layouts, props: [{name, type, required, default}], renders: [{component,
tag, props, line}], contexts: [{id, key, kind, access, variable}]}], contexts: [{id, key, kind, default, readers, writers}], problems: [{file,
line, message}]}`. `kind` is `page`, `layout` or `component`; a context's `kind` is `client` for `context()` and `server` for `Context`.
Every Lyn port answers it in this shape and draws it with the same view.

## Who can open it

Studio can read your database and act as any user, so it is strict:

- It isn't there in production: `App.enableStudio() cannot be enabled in production (H-01)`.
- Only a browser at this computer is answered (`Lyn Studio only accepts loopback connections`). A request that names another address, or a proxy, in any header came from elsewhere.
- The address has to be `localhost`, a name ending in `.localhost`, or an IP address. A name such as `myapp.test` is refused, since any website could point its name at your machine. Allow yours with
  `LYN_STUDIO_HOSTS=myapp.test`.
- Requests from pages of other sites are refused.

The [admin console](admin.md) without a sign-in, its quick sign-in, and [hot reloading](hot-reloading.md) have the same rule.

**What passes on no address opens Studio to everyone it lets in**, because nothing tells its visitors from you. Never put these in front of a development server that others can reach:

- a raw TCP forward: `ssh -R`, `ngrok tcp`, or a port forwarded in a router
- a proxy that isn't set to pass the address on, such as nginx with only `proxy_pass`

A proxy on your own machine has to send the name you browse to and the visitor's address. In nginx:

```nginx
proxy_set_header Host $host;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
```

Apache passes the address on by itself; add `ProxyPreserveHost On`.

To use Studio on another machine, bring its port to yours with `ssh -L 8080:127.0.0.1:8080 user@machine` and open `http://localhost:8080/_lyn/studio`.

The middle of a value in `.env` is hidden when their name contains `SECRET`, `KEY`, `PASSWORD`, `PASS`, `TOKEN`, `AUTH`, `PRIVATE`, `CREDENTIAL`, `DSN` or `WEBHOOK`.

The Profiler keeps its list in `.lyn-cache/studio-profiler.json`, readable by you only. What is under a name such as `password`, `token` or `apiKey` is taken out, wherever the request has it: the body, the URL, a function's
arguments, a column in the SQL. So are the cookie and authorization headers and password hashes. A secret under another name stays: don't share the file.
