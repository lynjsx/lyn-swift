# Testing

`lyns check` finds mistakes in markup and in code for the browser, and the build finds the rest. Run both in CI: see [Command Line](cli.md#checking-in-ci).

To test what the app does, test the app itself. `AppTester` sends requests to it without a network, and the place where a finished app is at hand is the bootstrap
file. So let the app test itself when a variable says so:

```swift
// app/bootstrap.swift
import Foundation
import LynSwift

func bootstrap(_ app: LynApp) throws {
    if env("RUN_TESTS") == "1" { exit(runTests(app)) }
    try Migrator.migrate(directory: "database/migrations")
}
```

```swift
// app/Tests.swift
import LynSwift

/// Each test has an empty database. Returns the program's exit code.
func runTests(_ app: LynApp) -> Int32 {
    let tests: [(name: String, run: (AppTester) throws -> Void)] = [
        ("the list shows what was added", { t in
            try t.actingAs(["id": 1, "name": "Ann"]).rpc("addNote", args: ["Buy tea"]).assertRpcOk()
            try t.get("/").assertOk().assertSee("Buy tea").assertDontSee("passwordHash")
        }),
        ("an empty note is refused", { t in
            try t.actingAs(["id": 1]).rpc("addNote", args: [""]).assertStatus(422).assertRpcError("required")
        }),
        ("guests can't add", { t in
            try t.guest().rpc("addNote", args: ["Hi"]).assertUnauthorized()
        }),
        ("the API lists notes as JSON", { t in
            try db("notes").insert(["title": "Milk"])
            try t.get("/api/notes").assertOk().assertJsonPath("0.title", "Milk")
        }),
    ]
    var failed = 0
    for test in tests {
        do {
            try Db.connect("sqlite::memory:")
            try Migrator.migrate(directory: "database/migrations")
            try test.run(AppTester(app))
            print("ok    \(test.name)")
        } catch {
            failed += 1
            print("FAIL  \(test.name)\n      \(error.localizedDescription)")
        }
    }
    return failed == 0 ? 0 : 1
}
```

```swift
// ui/pages/index.lyns
struct Note: Codable {
    let id: Int
    let title: String
}

func notes() throws -> [Note] { try db("notes").get().map { try LynJson.decode(.object($0)) } }

@Auth
func addNote(_ title: String) throws {
    try db("notes").insert(validate(["title": .string(title)], ["title": "required"]))
}

@Route("GET", "/api/notes")
func notesJson() throws -> [Note] { try notes() }

func Index() throws -> LynNode {
    var rows: [Note] = state(try notes())
    return (
        <main>
            <ul>{rows.map { n in <li>{n.title}</li> }}</ul>
            <button onClick={() => { try addNote("Tea"); rows = try notes() }}>Add tea</button>
        </main>
    )
}
```

```bash
lyns build && LYN_ENV=test RUN_TESTS=1 ./dist/app
# ok    the list shows what was added
# ok    an empty note is refused
# ok    guests can't add
# ok    the API lists notes as JSON
```

While you work, the program of `lyns serve` is quicker: `RUN_TESTS=1 .lyn-cache/app/.build/debug/App`. The exit code is 1 when a test failed.

`AppTester(origin: "http://127.0.0.1:8080")` asks an app that runs instead, over HTTP, with the same calls. `actingAs` and `fromIp` don't work there: sign in as a visitor does.

## Requests

| Call | |
| --- | --- |
| `get(url)`, `delete(url)`, `post(url, body:)` | |
| `postJson(url, value)`, `putJson(…)`, `patchJson(…)` | With a `LynValue` |
| `upload(url, files: [UploadedFile(fieldName: "file", originalName: "a.png", data: data)], fields:)` | A form with files |
| `rpc("addNote", args: ["Buy tea"])` | Calls a function as a handler does. It must be one that a handler calls |
| `live(channels: ["notes"], since: 0)` | Asks for [live](live.md) events |
| `actingAs(user)`, `guest()` | Who sends the requests after it |
| `fromIp("10.0.0.7")`, `withHeader(name, value)` | For the requests after it |

A tester keeps the cookies it gets, so a sign-in lasts for its next requests.

## Assertions

Each throws when it doesn't hold, and gives the response back, so they can be chained.

| | |
| --- | --- |
| `assertOk()`, `assertStatus(418)`, `assertCreated()`, `assertNoContent()`, `assertUnauthorized()`, `assertForbidden()`, `assertNotFound()` | The status |
| `assertRedirect("/login")` | |
| `assertSee(text)`, `assertDontSee(text)` | In the body as it is sent: in HTML, `&` is `&amp;` |
| `assertJsonPath("data.0.name", "Tea")` | |
| `assertHeader(name, value)` | |
| `assertRpcOk()`, `assertRpcError("required")` | What a called function answered |
| `.status`, `.body`, `.header(name)`, `try .json()`, `try .rpcResult()` | To look yourself |

`Outbound.mock { method, url, headers, body in Outbound.HTTPResult(status: 200, body: Data("{}".utf8)) }` answers the app's own requests to other servers until
`Outbound.mock(nil)`, `Mailer.fake()` catches [mail](mail.md#in-tests), `Permissions.grant(["reports.view"])` gives permissions to everyone until `Permissions.grant(nil)`, and
`Queue.work()` does the waiting jobs.

## Clicking through a page

`browser(url)` runs a page's JavaScript in Node.js, in a small imitation of a browser. It needs Node.js and the Lyn Swift checkout, where that imitation is. As one more test for the list above:

```swift
let clicking: @Sendable (AppTester) throws -> Void = { t in
    let page = try t.browser("/")
        .mockRpc("addNote", result: .null)
        .mockRpc("notes", result: [["id": 1, "title": "Tea"]])
        .clickText("Add tea")
        .assertSee("Tea")
        .run(repoRoot: "/Users/ann/lyn-swift")
    print(page.title, page.errors)
}
```

Here server functions aren't called: say with `mockRpc` what they answer. Without that the answer is `null`. With `AppTester(origin:)` the app that runs answers them:

```swift
try AppTester(origin: "http://127.0.0.1:8080").browser("/").clickText("Add tea").assertSee("Tea").run(repoRoot: "/Users/ann/lyn-swift")
```

| Step | |
| --- | --- |
| `click("#save")`, `clickText("Save")` | `clickText("About", tag: "a")` for something else than a button |
| `type("#name", "Ann")` | Sets an input's text |
| `submit("form")` | Sends a form, as Enter does |
| `dragAndDrop("#card", "#done")` | |
| `wait(300)` | Milliseconds, for a timer |
| `assertSee(text)`, `assertNoErrors()` | |

Selectors are a tag, `.class`, `#id`, `[name]` or `[name="value"]`, alone or put together, and nothing with a space. It knows no layout and no live events. For more, use a real browser, for example with
Playwright.

## Without a build

`AppTester(LynApp(project: LynProject(rootDir: ".")))` in a program of your own doesn't run your app: the code isn't compiled there. It can show simple markup, and
calls of your functions answer 501, `addNote() is Swift that has to be compiled: run the app with 'lyns serve' or 'lyns build'`.
