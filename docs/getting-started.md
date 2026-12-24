# Getting Started

Lyn Swift lets you write pages, browser interactions and server functions in one `.lyns` file. A component is a Swift function that
returns markup. The server renders it to HTML. The parts that react to state are compiled to a small piece of JavaScript.

## Requirements

- **macOS 14 or newer, or Linux.** Lyn Swift is tested on Ubuntu 24.04, with x86-64 and ARM processors.
- **Swift 6.0 or newer.** `lyns` compiles your app with it. On a Mac that is Xcode 16 or its command line tools: `xcode-select --install`. On Ubuntu it is in none of the system's packages: see [Linux](#linux).
- **Node.js** only for [browser tests](testing.md#clicking-through-a-page) and to work on Lyn Swift itself. Apps don't need it.

Lyn Swift has no package dependencies. SQLite and the cryptography come with macOS.

### Linux

There they are the system's SQLite and OpenSSL 3. On Ubuntu 24.04 this installs what Swift needs, and the header files of those two:

```bash
sudo apt install binutils git gnupg2 libc6-dev libcurl4-openssl-dev libedit2 libgcc-13-dev libncurses-dev libpython3-dev \
  libsqlite3-0 libstdc++-13-dev libxml2-dev libz3-dev pkg-config tzdata zip unzip zlib1g-dev libssl-dev libsqlite3-dev
```

Then Swift itself, with [its own installer](https://www.swift.org/install/linux/), which asks before it changes anything:

```bash
curl -O https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz
tar zxf swiftly-$(uname -m).tar.gz && ./swiftly init
. ~/.local/share/swiftly/env.sh        # or open a new terminal
```

The `swift:6.4-noble` container has all but `libssl-dev` and `libsqlite3-dev`.
A server that only runs a built app needs less: see [Building and Deploying](building-and-deploying.md#on-linux).

## Install

Clone the repository, build the command line tool, and put its `bin` folder on your `PATH`:

```bash
git clone https://github.com/lynjsx/lyn-swift
cd lyn-swift && swift build -c release
export PATH="$PWD/bin:$PATH"
lyns version
# lyn-swift 0.6.0 (.lyns)
```

The `export` counts for this terminal: put the line, with the whole path, into `~/.zshrc` or `~/.bashrc` to keep it, or link the command into a folder that is on your `PATH`:
`ln -s "$PWD/bin/lyns" /usr/local/bin/lyns`. Without either, `lyns new` prints the whole path in what to do next.

Keep the folder: `lyns` compiles your app together with the framework's sources in it. If you copy the `lyns` program somewhere else, set
`LYN_SWIFT_ROOT` to the folder.

## Make an app

Go out of the framework's folder first (`cd ..`), so that the app isn't in its repository.

```bash
lyns new hello
# Created Hello (default) in hello
# Next: …
cd hello
lyns migrate
# Ran 1 migration(s): 2026_01_01_000001_create_users_table.sql
lyns serve
# [lyns] building (the first build compiles Lyn-Swift too)
# [lyns] built in 10.8 s
# Lyn-Swift serving /Users/ann/hello at http://127.0.0.1:8080
#   Studio: http://127.0.0.1:8080/_lyn/studio
#   Admin:  http://127.0.0.1:8080/_lyn/admin
```

Open `http://127.0.0.1:8080/`. People sign up at `/register` and in at `/login`, and `/dashboard` is for those who did. There is no account in advance. `--saas` adds projects and settings,
`--minimal` leaves the accounts out, and `--api` makes endpoints without pages.

`lyns serve` compiles the app and runs it, and does both again when you save a file. A change takes a few
seconds. Stop it with Ctrl+C.

## The first page

`ui/pages/index.lyns` is the page `/`. Replace it with this one:

```swift
// ui/pages/index.lyns
import LynSwift

func greet(_ name: String) -> String {
    let clean = name.trimmingCharacters(in: .whitespaces)
    return clean.isEmpty ? "Hello from the server" : "Hello, \(clean)"
}

func Index() -> LynNode {
    Page.title("Hello")
    var name = state("")
    var reply = state("")
    var count = state(0)

    return (
        <main>
            <h1>Hello</h1>
            <p>Clicked {count} times</p>
            <button onClick={() => count += 1}>Add one</button>

            <input value={name} placeholder="Your name" onInput={(e) => name = e.target.value} />
            <button onClick={() => reply = greet(name)}>Greet</button>
            <p>{reply}</p>
        </main>
    )
}
```

Save it, and the open page updates. What happens here:

- `Index` starts with a capital and returns `LynNode`, so it is a **component**. A file in `ui/pages` makes a page of it.
- `state(0)` makes a value that lives in the browser. Assigning to it in an event handler updates the markup that uses it.
- `greet` starts with a small letter: a plain Swift function, which stays on the server. A handler that calls it makes an HTTP request
  (`POST /_lyn/rpc`) and waits for the answer. There is no `await` to write.
- `Add one` makes no request at all.

`import LynSwift` is optional in `.lyns` files: the compiler adds it, and Foundation.

## Project layout

```text
hello/
  lyn.json              configuration
  .env                  secrets and settings of this machine (don't commit it)
  app/                  optional: plain Swift files, such as bootstrap.swift
  database/migrations/  SQL files for `lyns migrate`: the table `users`
  public/               files served as they are: /app.css is public/app.css
  ui/
    api/                JSON endpoints (any folder name will do)
    components/         components
    pages/              one file per page
```

Every `.lyns` file under `ui/` belongs to the app, whatever its folder. So does every `.swift` file in `ui/` and `app/`. They are one Swift
module: they use each other's types and functions without an import, and two of them can't have the same name:

```text
/Users/ann/hello/ui/b.lyns:2:1: Card is declared in ui/a.lyns:1 too: the project's files share their names, so give one of them another
```

## Configuration: lyn.json

`lyns new` writes every setting with its default: the app's name, the folders for pages, components, static files and migrations, the
database, the port. All are optional, and so is the file. [Project Structure](project-structure.md) has the table, and what changed for
apps made before it.

A setting with a wrong value is named with its line, and its default is used:

```text
/Users/ann/hello/lyn.json:12:3: "port" must be a number from 1 to 65535. Its default is used
```

## The bootstrap file

Channels, jobs, middleware and mail are set up in one function, which runs before the first request:

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    try Schema.create("notes", ifNotExists: true) { t in
        t.id()
        t.string("body")
    }
    Live.channel("notes") { user, _ in user != nil }
    app.use(try Cors(allowedOrigins: ["https://example.com"]))
}
```

Name the file in `lyn.json`: `{ "bootstrap": "app/bootstrap.swift" }`. The function must be called `bootstrap` and take the app.

The default database is open by then. It is `DB_DSN`, or the file that `lyn.json` names, `database/app.sqlite`: see [Database](database.md#connecting). The app's folder is
the working directory, so relative paths start there.

## Environment variables

`.env` in the app's folder is read first:

```text
APP_ENV=development
APP_KEY=6f1c…64 hex characters…
DB_DSN=sqlite:database/app.sqlite
```

```swift
let key = Env.get("APP_KEY")                // nil when it isn't set
let port = Env.int("PORT", default: 8080)
let verbose = Env.bool("VERBOSE")           // 1, true, yes, on
let mode = env("APP_ENV", "development")    // a String, with a default
print(key ?? "none", port, verbose, mode, Env.isProduction())
```

Values may be quoted, and lines may start with `export`. `${OTHER}` in a value is what the program was started with, or else the file's own `OTHER`, also when it stands
further down; `${OTHER:-fallback}` is for when that is empty. In single quotes it is text.

A `.env` that can't be read, or in which a quote has no end, stops the app with a message, and until then counts as production. A line that isn't UTF-8 is read as Latin-1.

What the program is started with wins over the file: `APP_ENV=production ./dist/app` runs in production, whatever `.env` says.

| Variable | Used for |
| --- | --- |
| `LYN_ENV`, or `APP_ENV` when that is empty | `production`, `prod` and names that Lyn doesn't know turn on [production mode](building-and-deploying.md#production-mode). `development`, `dev`, `local`, `test` and `testing` don't |
| `APP_KEY` | Signs tokens, OAuth state and storage links. `lyns new` makes one. At least 32 bytes in production |
| `DB_DSN` | The default database |
| `SESSION_SECURE_COOKIE` | `true` or `false` overrides when the session cookie is `Secure` |
| `LYN_TRUSTED_PROXIES` | Proxies whose `X-Forwarded-For` is believed: see [Security](security.md#behind-a-proxy) |
| `LYN_STUDIO_HOSTS` | More host names [Studio](studio.md) answers to |
| `LYN_ADMIN_USER`, `LYN_ADMIN_PASSWORD`, `LYN_ADMIN_PASSWORD_HASH`, `LYN_ADMIN_HOSTS` | [Admin console](admin.md#signing-in) |
| `LYN_SERVICE`, `LYN_SPLIT_SERVICES`, `INTERNAL_SERVICE_KEY`, `LYN_SERVICE_SIGNING_KEY`, `LYN_SERVICE_PUBLIC_KEYS` | [Microservices](microservices.md) |
| `LYN_SWIFT_ROOT` | The framework's folder, if `lyns` can't find it |

## Plain Swift files

Code without markup can live in `.swift` files in `app/`. Nothing has to be imported to use it:

```swift
// app/Prices.swift
import Foundation

struct Tea: Codable {
    let name: String
    let cents: Int
}

func money(_ cents: Int) -> String { String(format: "$%.2f", Double(cents) / 100) }
```

```swift
// ui/pages/shop.lyns
func Shop() -> LynNode {
    let teas = [Tea(name: "Sencha", cents: 450), Tea(name: "Assam", cents: 390)]
    return (<ul>{teas.map { t in <li>{t.name}: {money(t.cents)}</li> }}</ul>)
}
```

Requests run side by side, so a global `var` is an error (`var 'hits' is not concurrency-safe because it is nonisolated global shared mutable state`). Keep
what they share in a `Locked`:

```swift
// app/Hits.swift
import LynSwift

let hits = Locked(0)

func countHit() -> Int {
    hits.withLock { n in
        n += 1
        return n
    }
}
```

Other Swift packages can't be added: the app is compiled with the Swift standard library, Foundation and the system's frameworks, and
Lyn. A server function can't be `async` either. See [Limits](limits.md#swift).

## Checking the code

```bash
lyns check
# OK: 8 source file(s) checked with 0 errors. (Mistakes that only the Swift compiler sees show in lyns serve and lyns build.)
```

`lyns check` finds mistakes in markup and in code for the browser, in under a second. Mistakes that only the Swift compiler sees, such as a
wrong type on the server, show up in `lyns serve` and `lyns build`, with the `.lyns` file and line:

```text
/Users/ann/hello/ui/pages/index.lyns:5:1: cannot convert value of type 'String' to specified type 'Int'
```

## A page over a table

```bash
lyns make:crud Tea --fields=name:string,price:float
lyns migrate
```

This writes the page `/teas` and the migration of its table, and prints who may open the page: here whoever is signed in. See [UI Components](ui-components.md#a-page-over-a-table).

## Next

- [Components](components.md): state, handlers, server functions, conditions
- [Pages](pages.md): URLs, layouts, navigation
- [Snippets](snippets.md): short recipes to copy
- [Building and Deploying](building-and-deploying.md)
- The [example apps](../README.md#example-apps): `lyns serve examples/kanban` in the Lyn Swift folder
- [Limits](limits.md): what this version doesn't do
