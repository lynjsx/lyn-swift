# Project Structure and lyn.json

Every Lyn port (PHP, Go, Python, Ruby, and the rest) uses the same project layout and the same `lyn.json`
keys, so a Lyn app looks the same whatever language runs it. This page is the same in every port; only the
code-entry file and the namespace syntax change. In Lyn Swift the code entry is `app/bootstrap.swift`, and a
source folder's name for its module (`App`) isn't used: an app is one Swift module.

## The layout

`lyns new my-app` creates:

```text
my-app/
├── lyn.json              the project's settings (below)
├── .env                  APP_ENV, APP_KEY (random), APP_NAME, DB settings; never committed
├── .gitignore            .env, the cache, dist, database/*.sqlite
├── ui/
│   ├── pages/            pages: ui/pages/index.lyns is /, ui/pages/layout.lyns wraps them
│   └── components/       components the pages use
├── public/               static files (images, CSS, favicon), served as they are
├── database/
│   ├── app.sqlite        the default SQLite database (created on first use, gitignored)
│   └── migrations/       migrations, run in file-name order
├── app/                  server code in Swift, with the bootstrap file: app/bootstrap.swift
└── tests/                optional
```

The app has no `Package.swift`: `lyns` makes one in the cache folder and builds with that. To use the framework in a package of your own,
see [Getting Started](getting-started.md).

Other folders under `ui/` are yours: `ui/api/` for JSON endpoints, `ui/billing/` for a team's feature. Every
`.lyns` or `.lswift` file under a source folder belongs to the project, and so does every `.swift` file there and in `app/`.

## File extensions

A source file ends in `.lyns` or in `.lswift`: `Card.lyns` and `Card.lswift` are the same kind of file. Use the one you
like, or both in one project; components, pages, layouts and hot reloading work across them. To switch, rename the
files: nothing in them changes, and addresses stay the same (`ui/pages/about.lswift` is still `/about`).

`"extension"` in lyn.json says which one the generators write (`lyns make`, `lyns make:crud`, `lyns ui:add`, Studio's
UI kit). `lyns new my-app --ext=lswift` starts an app with it. A component can't be in two files, so having both
`Card.lyns` and `Card.lswift` declare `Card` is an error that names both files; the generators replace or refuse the
file that is there, whichever extension it has.

Every Lyn port has two extensions: its own `.lyn…` one, and `l` with the language's (`.lpy`, `.lrs`, `.lgo`).

## lyn.json

```json
{
  "name": "My App",
  "sources": { "ui": "App" },
  "pages": "ui/pages",
  "components": "ui/components",
  "extension": "lyns",
  "public": "public",
  "cache": ".lyn-cache",
  "navigation": "spa",
  "bootstrap": "app/bootstrap.swift",
  "database": "database/app.sqlite",
  "migrations": "database/migrations",
  "port": 8080
}
```

Every key may be left out; the default is used then. `lyns new` writes them all so they are easy to find and
change. Paths are relative to the folder lyn.json is in (absolute paths work too).

A key with a wrong value is named once on the command line (or in the app's log) and its default is used:
the other keys still count. `lyns check`, `lyns build` and `lyns cache` fail until it is right. Only a wrong `sources` or
`bootstrap`, or a file that isn't JSON, stops the app: without its bootstrap it would run without its sign-in and access rules. Keys Lyn
doesn't know are ignored; one that looks like a misspelled `bootstrap` is named, and ignored too.

| Key | Meaning | Default |
| --- | --- | --- |
| `name` | The app's name: the Admin Console's title (`<name> Admin`) | none (`Lyn Admin`) |
| `sources` | The source folders. The name each one maps to isn't used in Swift, so a list (`["ui"]`) is as good | `{"ui": "App"}` |
| `pages` | The pages folder; `false` for none (`@Route` endpoints still work) | `pages` in the first source folder |
| `components` | The components folder: where `lyns ui:add`, Studio's UI kit and the generators put components | `components` in the first source folder |
| `extension` | What the generators' files end in: `lyns` or `lswift`. Both are always read | `lyns` |
| `public` | Static files, served as they are (never dotfiles) | `public` |
| `cache` | Generated code, builds and Studio's lists. A folder of its own: `lyns clear` removes it, unless it holds files of the app | `.lyn-cache` |
| `navigation` | `"spa"`: links load the next page in the background and keep shared layouts alive; `"mpa"`: every link loads a whole page | `"spa"` |
| `bootstrap` | A Swift file with `func bootstrap(_ app: LynApp) throws`, which runs before the first request and before a job | none |
| `database` | The default SQLite database: used when the bootstrap connects no database. Opened on the first query | `database/app.sqlite` |
| `migrations` | The migrations folder: `lyns migrate`, `lyns make:migration`, Studio's Migrations tab | `database/migrations` |
| `port` | The port `lyns serve` and a built app listen on unless `--port` is given | `8080` |

`"ssr"` is accepted as another name for `"mpa"`. `DB_DSN` in `.env` can name another SQLite file, such as one outside of the app's
folder; `database` is the fallback.

## Folder names and case

The standard folders are lowercase: `ui/pages`, `ui/components`. A port may keep another case only where its
language has a hard rule that requires it.

**Lyn Swift has no such rule.** A page's file has the name of its URL (`ui/pages/about.lyns` is `/about`), and the component in it any
name with a capital. A component's file has the component's name: `ui/components/Card.lyns`. The app is one module, so folders make no
namespace, and two components can't share a name.

`lyns make:model Post` writes `app/models/Post.swift`.

## Compatibility

Projects made before this layout keep working unchanged:

- `ui/Pages` and `ui/Components` are still found when `pages` and `components` aren't set, and print one line naming the new folder.
- With another source folder than `ui`, pages in `ui/pages`, the default before, are still found, with one line too.
- Every key Lyn read before (`sources`, `cache`, `pages`, `public`, `navigation`, `bootstrap`) means what it meant.
- Other ports read their old keys and folders too (for example COBOL's `src/`, Lua's `sourceDir`, Java's and
  OCaml's `title`, `data/`, `storage/`) and print one line naming the new key or folder.

`lyns new` only writes the standard layout.

## What `lyns new` writes

Every preset (`--minimal`, `--api`, `--saas`, and the default) writes the same base: `lyn.json` with every key
above, `.env` with a random `APP_KEY`, `.gitignore`, `app/bootstrap.swift`, `public/app.css`, `ui/pages/`, `ui/components/`,
`database/migrations/` (empty folders get a `.gitkeep`). The presets differ in what is in them:

| Preset | ui/pages | ui/components | Other |
| --- | --- | --- | --- |
| default | layout, index, about, not_found, register, login, dashboard | Counter | users migration |
| `--saas` | the same, and projects, settings | Counter | users and projects migrations |
| `--minimal` | layout, index, about, not_found | Counter | no migration (`database` still works) |
| `--api` | (empty) | (empty) | `ui/api/` endpoints, items migration |

The app's name comes from its folder: `lyns new my-shop` names it "My Shop" in `lyn.json` and `.env`. It is the title of a page without a `Page.title`.

`lyns new` writes into a new folder, or one without files (`.git` alone is fine). `.env` can be read by you only.

Whoever signs up gets the role `member`. Every page and function behind the sign-in asks for it itself, and `/projects` shows and changes only the projects of who is signed in.

## Upgrading an existing project

Nothing has to change. To use the standard layout:

1. Rename `ui/Pages` to `ui/pages` and `ui/Components` to `ui/components`, if yours have capitals. On a case-insensitive disk (macOS),
   rename in two steps with git: `git mv ui/Pages ui/pages-tmp && git mv ui/pages-tmp ui/pages`.
2. Add the keys you want: `name`, `components`, `database`, `migrations`, `port`.
3. `"navigation": "ssr"` may become `"mpa"`; both work.

These commands and pages changed with the layout:

- `lyns make:model Post` writes to `app/models/`, and no longer to `app/Models/`.
- `lyns make:crud`, `lyns make:migration`, `lyns migrate` and Studio use the folders and the database of `lyn.json`. A page of the
  generator uses the table that is there, `person` too, instead of making up `people`.
- The Admin Console is named `<name> Admin`, unless `title:` says otherwise.
- A key that Lyn doesn't know in `lyn.json` is ignored. It was an error before.

These rules became stricter. An app that relied on the old ones has to change something:

- A program made by `lyns build` runs in [production mode](building-and-deploying.md#production-mode) when neither `LYN_ENV` nor `APP_ENV` is set, there and in `.env`. It ran in development mode. To let it test itself: `LYN_ENV=test RUN_TESTS=1 ./dist/app`.
- `lyns` and built apps refuse an option or a command that they don't have. They ignored a misspelled option, and a built app served.
- `lyns new` wants a folder without files. `lyns` does nothing in a folder that has no `lyn.json` and no `ui/`, there or above.
- `lyns make:crud User` makes a page for admins: see [A page over a table](ui-components.md#a-page-over-a-table). A page that is there stays as it is: one made before lets in whoever is signed in.
- `--fields` refuses a type that it doesn't know. It took any word as a text.
- The names of new migrations have the time in UTC. They had that of the computer's place.
- `requireLogin: false` in production needs a `guard` or an `ability`. With only `LYN_ADMIN_PASSWORD_HASH` or `authenticate`, the console
  now answers everyone with 403. Remove `requireLogin: false` to have people sign in.
- The console asks who it is once there is the table `users`, also while developing. `requireLogin: false` opens it for you
  without that, at this computer only.
- Studio, the console without a sign-in, its quick sign-in and hot reloading answer only a browser at this computer, at a name that is
  this computer's. A request that names an address or a proxy in any header is somebody else's.
- A role that doesn't exist can't be given to a group or a user any more: `Permissions.createUserGroup` and the others throw.
- `Response.redirect` goes to addresses of your own site only. For another one's, `https://…` too, add `external: true`:
  `Response.redirect(start.url, external: true)`. Without it the answer is a 500, and the log says why.
- `Page.redirect` refuses an address that begins with a space.
- An address given with `.header("Bcc", …)` gets the mail, and isn't written into it for everyone to see. `To`, `Cc` and the others given that way go to their fields too.
- The validation rules `unique` and `exists` are an error when the table can't be read. `unique` said "free" then. `email`, `integer`, `uuid`, `slug`, `alpha` and `alpha_num` no longer
  take a value with a line break at its end.
- `@RateLimit` counts the addresses of one IPv6 network (/64) together. With `by: "email"`, the limit of an endpoint counts by the `email` in its JSON or form too, not only by one in the URL.
- When a middleware refuses a function that a handler calls, the message of the caller's error is the `error` of the middleware's JSON. It was the JSON as text.
- `${NAME}` in `.env` is what the program was started with, or else the file's `NAME`, wherever it stands. The file's came first, and only from a line above.
- A `.env` that is there but can't be read, or that has a quote without an end, stops the app with a message that names the line. It ran without those settings before, so without production mode too.
  A line that isn't UTF-8 is read as Latin-1.
- Two files for one place are an error that names both: two pages or endpoints at one address, two layouts or two 404 pages in one folder. One of them won before, and nothing said which.
- [Errors](security.md#development-tools) in development show their details only to a browser at this computer, and without passwords. Anybody else, also through a tunnel, reads what visitors read in production.
- A request whose body ends before its `Content-Length` is answered with 400, and your code doesn't see it. A chunked body is decoded; it was passed on as it came. A body without a length is empty.
- A line break or another control character in a header's value is left out, and an address in `Location` is written with `%…` for everything outside ASCII.
- While the table `users` can't be read, the console answers 403, and its API 503. It opened without asking for whoever developed at that computer.
- [Transactions](database.md#transactions) are tried again when SQLite says that the database is busy or locked. The word "locked" in any other error was enough before. After SQLite has ended a transaction by itself (a full disk), the
  statements that follow in it are errors; they were written one by one. So is a script with a `COMMIT` of its own inside `Db.transaction`.
- In a task's time, an empty part or step (`1,,2`, `*/`) can't be read: such a task never runs, and the log says so.
- A sign-in with OAuth is refused with 502 when the provider's profile has no id. All such people had the same one, an empty text.
- In the browser, a component can't make a `<script>` or a `<base>`, and an address in `data` is checked as the one in `src` is.
- With an empty `LYN_ENV`, `APP_ENV` says whether this is production. An empty one meant that it isn't.
- An app whose `LYN_ENV` or `APP_ENV` is a name that Lyn doesn't know, such as `staging` or a misspelled `prodution`, runs in [production mode](building-and-deploying.md#production-mode), and says so
  when it starts: errors without details, no Studio, secrets of at least 32 bytes. Such a name meant development before. Where you develop, write `development`, `dev`, `local`, `test` or `testing`.
- A job whose payload can't be read doesn't run, and ends in the failed jobs with its text. It ran with an empty payload before.
- While its database doesn't answer, `queue:work` tries again for 30 seconds before it ends. It ended at once before.
- A CRUD page that an earlier version made from a table with `role`, `is_admin` or `permissions` lets whoever may use the page change them, and one with `salt` or `otp` shows it. Pages made now leave them out, and nothing changes a page that
  is there: make it again with `lyns make:crud User --force`, or take those columns out of its rules, its query and its form.
- A CRUD page answered with an error 500 when a row had a whole number beyond 9007199254740991. Pages made now send such numbers as text, take ids as text, and say when a row wasn't deleted or the table didn't take a new one.
- A visitor's session begins when something is kept in it: `Session.put`, `flash`, `csrfToken()`, `id()` or signing in. Every request without a cookie wrote one into the database before, those of programs and health checks too.
  So a page for a visitor without a session has no `<meta name="csrf-token">`. A form of your own that needs the token calls `Session.csrfToken()`.
- `<meta name="lyn-permissions">` is only in pages whose browser code calls `isAllowed`.
- `insert` and `insertGetId` return 0 when the table took no row (`INSERT OR IGNORE`, a trigger that leaves it out). They returned the id of the row added last.
- `Live.useRedis` publishes and reads with scripts. A Redis user whose rights are limited (ACL) needs `+eval`.

What else is new:

- A page without `Page.title` has the app's name as its title. It was the component's.
- While developing, the [admin console](admin.md) is there without `--admin`. In production it still takes the option or the bootstrap file.
- An app that was moved or copied with its `.lyn-cache` is compiled again by itself.
- A `<textarea value={text}>` in markup that the browser renders again (behind a condition, in a row of a list) was empty as soon as the page had loaded. It keeps its text now, also what a visitor typed
  before the page's script ran, and the first line break of a value.
- What a visitor typed or chose in an `<input>` (also a checkbox or a radio button) before the page's script ran, or what the browser filled in after a reload, stays in such markup too, when the server wrote the
  field for the value that the state has. The state doesn't know it until an event reports it: the first handler that runs gets it from `e.target`, and markup that is rendered again before then shows the state. A
  `<select>` shows the state from the start.
- An app with a task whose time can't be read starts, and says in its log that the task never runs. It didn't start before; `try Schedule.check()` at the end of the bootstrap brings that back.
  `.cron("…")` doesn't throw any more, and needs no `try`.
- [Live events](live.md#where-events-are) are numbered from the clock's milliseconds up. They began at 1 in each process of an app without a database, and in a Redis without its data: pages that were open showed no change
  until the numbers had passed those they had seen. A page also hears of a change that came while its first value was being read.
- Studio's tab [Activity](studio.md#activity) shows sent mail and scheduled tasks. For that, the last 50 mails and each task's last run are kept for a day in `.lyn-cache/studio` while developing, and nothing in production
  ([what is kept](studio.md#what-is-kept-for-these-pages)).
- **Update for this one**, whatever else you use. In Swift, a sign with a combining mark behind it is one character that isn't the sign, so text of a visitor could get past a check: a quote with U+0301 behind it wasn't
  escaped in markup and could end an attribute, `//` with U+FE0F passed as an address of your own site in a redirect, `javascript:` with U+FF9E as a safe link, and `../` with U+0301 as a name in a
  storage folder. Every code point is looked at now, also in CSV files, styles and mail. In a `style` value, a `;` after two backslashes can't begin another declaration any more.
- The app's database file may be replaced while the app runs: the next statement opens the new one. To put a backup back, remove the file with its `-wal` and `-shm`, then move the backup to its place: a file that is copied there slowly may be opened half written.
- One [island's](components.md#static-and-interactive) error in the browser leaves the others on the page alone, and a row that moves in a list keeps the focus and the selection of its field.
- The next run of a task is right at midnight and when the clocks change.
- An error names the file and the line of the statement in your `.lyns` file, also within a component and after markup of several lines.
- The message of a migration that fails begins with its file's name. One whose file can't be read isn't rolled back; it counted as undone.
- A `.lyns` file may end in `.lswift`: see [File extensions](#file-extensions).

These public names are gone or have another shape. An app that uses one of them doesn't compile until it is changed:

| Before | Now |
| --- | --- |
| `Request.isProxied` | `request.clientIp()` is the address of whoever asks |
| `ProfiledRequest`, `ProfiledQuery`, `Profiler`'s `all()`, `record(…)`, `redactPayload(…)`, `redactSqlBindings(…)` | Gone: what the profiler keeps is for Studio's own page. [`ErrorLog.use`](auth-and-middleware.md#logging-errors) gets each error |
| `AdminPanel.handle(_:rawPeerIp:)` | `handle(_:)`: the address is the request's own |
| `AdminPanelConfig.requireLogin` is a `Bool` | A `Bool?`: `nil` asks for a sign-in once there is the table `users` |
| `ComponentRegistry.collectRenderedAssets()` gives three values | Four: `hasSource` too |
| `Permissions.deleteCustomPermission(_:)`, `deleteRole(id:)`, `deleteUserGroup(id:)` | The first one throws too, and all say whether there was one |
| `PermissionObjectRecord.sources` is `[String]` | `[PermissionSource]` |
| `try` before `.cron("…")` | Isn't needed: the compiler warns |
