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
`.lyns` file under a source folder belongs to the project, and so does every `.swift` file there and in `app/`.

## lyn.json

```json
{
  "name": "My App",
  "sources": { "ui": "App" },
  "pages": "ui/pages",
  "components": "ui/components",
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
| `public` | Static files, served as they are (never dotfiles) | `public` |
| `cache` | Generated code, builds and Studio's lists. A folder of its own: `lyns clear` removes it | `.lyn-cache` |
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
| default, `--saas` | layout, index, about | Counter | users migration |
| `--minimal` | layout, index, about | Counter | no migration (`database` still works) |
| `--api` | (empty) | (empty) | `ui/api/` endpoints, items migration |

The app's name comes from its folder: `lyns new my-shop` names it "My Shop" in `lyn.json` and `.env`.

`lyns new` writes into a new or empty folder, or one that has other files, such as `.git` and a README, which stay as they are. If one of
its own files is there, nothing is changed.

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
- With an empty `LYN_ENV`, `APP_ENV` says whether this is production. An empty one meant that it isn't.
- `Live.useRedis` publishes and reads with scripts. A Redis user whose rights are limited (ACL) needs `+eval`.

What else is new:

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
- `Request.isProxied` is gone. For the address of whoever asks, use `request.clientIp()`.
