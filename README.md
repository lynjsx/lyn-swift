# Lyn Swift (`.lyns`)

Write a web app in Swift: pages, the parts that react in the browser, and server functions, together in `.lyns` files. The server runs your Swift and sends finished HTML. Event handlers, and what depends on state,
are translated to JavaScript, and a handler that calls a server function makes the HTTP request for you. `lyns build` makes one program of it all.

**[Lyn Swift on lynjsx.com](https://lynjsx.com/swift)** · [Guides](https://lynjsx.com/swift/docs) · [Live demos](https://lynjsx.com/swift/demo)

Lyn Swift runs on macOS 14 or newer and on Linux (tested on Ubuntu 24.04). It needs Swift 6 or newer, and has no package dependencies. On Linux it uses the system's OpenSSL 3 and SQLite:
see [Getting Started](docs/getting-started.md#linux). Node.js isn't needed, except for its own tests.

**Version 0.7.0 is a preview.** Read [Limits](docs/limits.md) and [Security](docs/security.md#check-these-first) before you put an app online.

Lyn Swift belongs to the [LynJSX](https://lynjsx.com) family, with the same ideas for other languages.

## An example

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    try Schema.create("notes", ifNotExists: true) { t in
        t.id()
        t.string("body", length: 140)
    }
    Live.channel("notes") { _, _ in true }
}
```

```swift
// ui/pages/index.lyns
struct Note: Codable {
    let id: Int
    let body: String
}

func listNotes() throws -> [Note] {
    try db("notes").orderBy("id", "DESC").limit(50).get().map { try LynJson.decode(.object($0)) }
}

func addNote(_ body: String) throws {
    try db("notes").insert(validate(["body": .string(body)], ["body": "required|min:2|max:140"]))
}

func Index() throws -> LynNode {
    var notes: [Note] = live(try listNotes())
    var draft = state("")
    var message = state("")
    Page.title("Notes (\(notes.count))")

    var hint = "Nothing yet"
    if notes.count > 0 { hint = "The newest is on top" }

    return (
        <main>
            <h1>Notes</h1>
            <form onSubmit={(e) => {
                e.preventDefault()
                do { try addNote(draft); notes = try listNotes(); draft = ""; message = "" }
                catch { message = error.localizedDescription }
            }}>
                <input value={draft} onInput={(e) => draft = e.target.value} />
                <button disabled={draft.isEmpty}>Add</button>
            </form>
            <p class="error">{message}</p>
            <p>{hint}</p>
            <ul>{notes.map { n in <li key={n.id}>{n.body}</li> }}</ul>
        </main>
    )
}
```

With `{ "bootstrap": "app/bootstrap.swift" }` in `lyn.json` this is a whole app: the list is in the first HTML, a note is checked on the server and stored in SQLite, and every open window shows it.

- A function that starts with a capital and returns `LynNode` is a **component**. A file in `ui/pages` is a page.
- `state()` lives in the browser. `live()` follows the database. What depends on them is computed again when they change, `if` in the component's body included.
- `addNote` and `listNotes` run on the server. The handler waits for them without an `await`.
- What the browser can't run is a compile error, with file and line. So is a guard that would never run.

## Quickstart

You need Swift 6 or newer. On a Mac: `xcode-select --install`. On Ubuntu, [Swift's own installer](https://www.swift.org/install/linux/) (it isn't in the system's packages) and these:

```bash
sudo apt install binutils git gnupg2 libc6-dev libcurl4-openssl-dev libedit2 libgcc-13-dev libncurses-dev libpython3-dev \
  libsqlite3-0 libstdc++-13-dev libxml2-dev libz3-dev pkg-config tzdata zip unzip zlib1g-dev libssl-dev libsqlite3-dev
```

```bash
git clone https://github.com/lynjsx/lyn-swift
cd lyn-swift && swift build -c release
export PATH="$PWD/bin:$PATH"

cd .. && lyns new hello && cd hello
lyns migrate          # the table of the accounts
lyns serve            # http://127.0.0.1:8080, built again when you save a file. Sign up at /register
```

And later:

```bash
lyns make:crud Tea --fields=name:string,price:float   # a page over a table, and its migration
lyns check            # mistakes in markup and browser code
lyns build            # one program: dist/app
LYN_ENV=production ./dist/app --port 8080
```

The first build takes some seconds, later ones one to three. Go on with [Getting Started](docs/getting-started.md).

## Example apps

Four example apps show it at work. They are apps like yours, compiled when you serve them (the first start takes a minute or two):

| App | Command | Highlights |
| --- | --- | --- |
| **Tea shop** (`examples/site`) | `lyns serve examples/site` | Pages with typed parameters, a cart in shared `context()`, an About page with no JavaScript |
| **SprintFlow** (`examples/kanban`) | `lyns serve examples/kanban` | Drag-and-drop board, uploads with progress, jobs, schedules, mail, roles, 13 admin panels |
| **ShiftGrid** (`examples/roster`) | `lyns serve examples/roster` | A shift roster with its rules, open shifts, swaps and time off, payroll export |
| **BayaniCoop** (`examples/coop`) | `lyns serve examples/coop` | A savings and loans cooperative: accounts, approvals by role, store, raffles, REST and CSV |

## What is in it

| Part | |
| --- | --- |
| Pages | Finished HTML, URLs from files or `@Route`, nested layouts, navigation in place, 404 page. No component code on static pages |
| In the browser | State, shared context, live data, requests with status and upload progress, drag and drop, typed Swift that gives Swift's answers |
| What a visitor isn't shown | Data of branches that the server rules out, and fields that no code reads, aren't in the page |
| Endpoints | JSON, forms, files, typed parameters, validation, CORS |
| Data | SQLite with a query builder, SQL migrations and models; a cache; files on disk or S3 |
| Users | Sign-in, OAuth with PKCE, sessions, signed tokens, roles and permissions, rate limits, middleware |
| Background | Jobs with progress and retries, cron schedules, mail |
| Tools | [Lyn Studio](docs/studio.md) at `/_lyn/studio` while developing, the [admin console](docs/admin.md) at `/_lyn/admin`, `AppTester` for tests |
| Several servers | Signed calls between services |

## Guides

| | |
| --- | --- |
| Start | [Getting Started](docs/getting-started.md) · [Project Structure](docs/project-structure.md) · [Snippets](docs/snippets.md) · [Command Line](docs/cli.md) |
| Pages and components | [Components](docs/components.md) · [Pages, Layouts and Navigation](docs/pages.md) · [Shared Context](docs/context.md) · [Swift in the Browser](docs/browser-stdlib.md) · [UI Components](docs/ui-components.md) |
| Server | [JSON Endpoints and Validation](docs/endpoints.md) · [Database](docs/database.md) · [Cache](docs/cache.md) · [Uploads and Storage](docs/uploads-and-storage.md) · [Mail](docs/mail.md) |
| Users | [Auth, Permissions and Middleware](docs/auth-and-middleware.md) · [Admin Console](docs/admin.md) · [Security](docs/security.md) |
| Live and background | [Live Updates](docs/live.md) · [Jobs and Schedules](docs/queue-and-schedule.md) · [Microservices](docs/microservices.md) |
| Working with it | [Hot Reloading](docs/hot-reloading.md) · [Lyn Studio](docs/studio.md) · [Editors](docs/editors.md) · [Testing](docs/testing.md) · [Building and Deploying](docs/building-and-deploying.md) · [Limits](docs/limits.md) |

For AI assistants there is [llms.txt](llms.txt).

## Working on Lyn Swift

```bash
swift build
swift test            # needs Node.js: it runs the pages' JavaScript, and compiles the code of these guides
npm install && npm run build      # after a change in runtime/
```

Report security problems as [SECURITY.md](SECURITY.md) says. Lyn Swift has the MIT license.
