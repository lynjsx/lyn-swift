# Live Updates

`live()` is state that follows the server: when something changes there, every page that shows it is brought up to date.

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    try Schema.create("messages", ifNotExists: true) { t in
        t.id()
        t.string("body")
    }
    Live.channel("messages") { _, _ in true }
    Live.channel("chat") { _, _ in true }
}
```

```swift
// ui/pages/index.lyns
struct Message: Codable {
    let id: Int
    let body: String
}

func listMessages() throws -> [Message] {
    try db("messages").orderBy("id", "DESC").limit(50).get().map { try LynJson.decode(.object($0)) }
}

func post(_ body: String) throws {
    try db("messages").insert(validate(["body": .string(body)], ["body": "required|max:200"]))
}

func Index() throws -> LynNode {
    var messages: [Message] = live(try listMessages())
    var draft = state("")
    return (
        <main>
            <input value={draft} onInput={(e) => draft = e.target.value} />
            <button onClick={() => { try post(draft); messages = try listMessages(); draft = "" }}>Send</button>
            <ul>{messages.map { m in <li key={m.id}>{m.body}</li> }}</ul>
        </main>
    )
}
```

Open the page in two windows: a message sent in one appears in the other after a moment. The sender's own page doesn't wait for that, as the handler
fetches the list itself.

How it works: while `listMessages()` runs for the first render, Lyn notes which tables it reads, here `messages`. The page asks the server now
and then for events on the channel `messages`. `insert`, `update` and `delete` of the query builder and of models make such an event, and the page then calls
`listMessages()` again.

**Without `Live.channel` nothing happens.** Channels are closed until a rule opens them. The browser gets 403 (`Forbidden channel 'messages'`) and keeps what the
first render had.

## Two forms

| Form | Listens to |
| --- | --- |
| `live(try listMessages())` | The tables that the function reads with the query builder, with a model, or with SQL given to `Db.query` or `Db.select` (those after `FROM` and `JOIN`). For `where("id", 5)`, the channel of that row: `messages:5` |
| `live("chat", …)` | The channel you name |

When the last argument is a call of a function of yours, the page calls that function again after an event, with the same arguments. Its
[guards](auth-and-middleware.md#guards) hold for that, and for the first render too. With any other value, the payload of the event becomes the new value:

```swift
// ui/pages/chat.lyns
func say(_ text: String) { Live.publish(channel: "chat", payload: .string(text)) }

func Chat() -> LynNode {
    var last = live("chat", "Nothing yet")
    return (
        <main>
            <button onClick={() => say("Hello")}>Say hello</button>
            <p>{last}</p>
        </main>
    )
}
```

The arguments can't read state: `live() can't read state: the server loads it once, and the browser asks again with the same arguments`. To show what depends on
state, let a handler fetch it.

## Sending events

| | |
| --- | --- |
| `Live.publish(channel: "chat", payload: …)` | From anywhere, with a `LynValue` |
| Automatically | Writes with the query builder or a model, to `messages` and, for one row, `messages:5`, when a rule for that table exists or after `Live.watch("messages")` |

Writes with `Db.execute` send nothing: publish yourself. In a transaction the event waits for the commit.

Anyone who may listen to the channel gets the payload, so send ids rather than private rows.

## Who may listen

Rules go in the bootstrap file. Each is asked again on every request for events. It gets the user, or `nil`, and the parts of the name:

```swift
Live.channel("news") { _, _ in true }                                      // everyone
Live.channel("orders") { user, _ in user != nil }                          // signed-in users
Live.channel("project:{id}") { user, p in
    Auth.can("project.view", args: [.string(p["id"] ?? "")], user: user)
}
Live.channel("inbox:{user}") { user, p in user?["id"]?.coercedString == p["user"] }
```

`{id}` matches one part without `:` or `/`. One rule that says yes is enough. A page may listen to 32 channels. It asks for all of them at once, so one that is
refused stops the others too.

## How fast

The browser asks every 1.5 seconds while events arrive. When nothing happens it slows down, to 10 seconds at most, and tabs in the background don't ask at all. So
a change may take up to 10 seconds to show. For a page where that is too slow, set a fixed time:

```swift
// ui/components/fast.lyns
func FastLive() -> LynNode {
    return (<span hidden onMount={() => window.__lyn.live.setIntervalMs(1000)}></span>)
}
```

Use it on a page that has a `live()` value.

## At once

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    Live.channel("messages") { user, _ in user != nil }
    Live.push()
}
```

With `Live.push()` each page keeps a connection open, and an event is there when it happens: at once from the same process, after half a second at most from another one. Pages over `maxConnections` (500) ask as before.

The server asks the rules again before each event, and every minute for a new connection; signing out ends it. Put a web server with HTTP/2 in front: over HTTP/1.1 a browser opens only 6 connections to a site, for all its tabs together. That web server must pass
answers on as they come (nginx does, as Lyn sends `X-Accel-Buffering: no`).

## Where events are

In the table `_lyn_live_events` of the default database, so every process that uses that file sees them, also a [worker](queue-and-schedule.md). They stay there:
remove old ones now and then.

```swift
Schedule.call("prune live events") { Live.prune(olderThanSeconds: 3600) }.hourly()
```

`Live.useRedis(url: "rediss://:password@redis.example.com:6379")` keeps them in Redis instead, for servers without a common database: the last 500 of each channel, for an hour. It uses scripts, so a Redis user whose rights are limited (ACL) needs `+eval`. `Live.useMercure(hubUrl:, publisherKey:, subscriberKey:)` sends them to a [Mercure](https://mercure.rocks) hub, which pushes them to the pages at once.

An app without a database keeps the last 2,000 in its memory, and each process has its own. A page that missed some, because the app was started again or its tab slept for long, is told once that its channels changed, with the payload `null`.

Events are numbered from the clock's milliseconds up, wherever they are kept. So pages that are open go on when the app is started again, and when its database or Redis begins empty.

While developing, [Lyn Studio](studio.md#activity) shows the channels and the last events under Activity, Live Hub, and can send one.

Other programs can ask too: `GET /_lyn/live?channels=news&since=0` answers

```json
{"cursor":1781712345678,"events":[{"id":1781712345678,"channel":"news","event":"change","payload":{"id":3},"createdAt":1781712345}]}
```

and with `since=1781712345678` only what came after it. With `&stream=1` the answer has the form of server-sent events, for an `EventSource`. It stays open with `Live.push()`, and ends at once without.
