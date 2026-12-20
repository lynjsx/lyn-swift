# Components

A component is a top-level function in a `.lyns` file whose name starts with a capital and which returns `LynNode`. It returns markup in
parentheses:

```swift
// ui/components/counter.lyns
func Counter(start: Int, label: String = "Count") -> LynNode {
    var count = state(start)
    let doubled = count * 2

    return (
        <section class="counter">
            <p>{label}: <b>{count}</b>, doubled: <b>{doubled}</b></p>
            <button onClick={() => count += 1}>Add one</button>
        </section>
    )
}
```

```swift
// ui/pages/index.lyns
func Index() -> LynNode {
    return (
        <main>
            <Counter start={5} />
            <Counter start={10} label="Other" />
        </main>
    )
}
```

The server runs a component once, as Swift, and sends finished HTML. When state changes, the browser computes again what depends on it:
text, attributes, markup, and the page's title. The compiler writes that code from your Swift. What it can't translate is a compile error
with file and line, not a page that goes stale.

Functions that start with a small letter are [server functions](#server-functions) and helpers. Ready-made components are in
[UI Components](ui-components.md).

## Markup

| Write | For |
| --- | --- |
| `<p>{name}</p>` | A value, escaped: String, Int, Double, Bool, `LynValue`, markup, arrays and Optionals of these. `nil` shows nothing |
| `<img src={url} alt="Photo" />` | Attributes: a Swift expression in braces, or text in quotes. Quoted text doesn't interpolate: write `title={"Hi \(name)"}` |
| `<>…</>` | Several elements without one around them |
| `<input disabled />` | An attribute that is `true`. One that is `false` or `nil` is left out |
| `class={["tab", open ? "on" : ""]}` | Several classes |
| `style={["color": red ? "red" : "inherit"]}` | Inline styles, from a `[String: String]` |
| `{open ? <p>Open</p> : nil}` | Markup by condition. `open && <p>…</p>` doesn't work: `&&` gives a Bool |
| `{rows.map { r in <li key={r.id}>{r.name}</li> }}` | A list. `key` lets the browser move a row instead of writing it again |
| `<textarea value={text}></textarea>`, `<select value={chosen}>` | Work like `<input value={…}>` |
| `<!-- note -->`, `{/* note */}` | Comments, left out of the page |
| `className`, `htmlFor` | Accepted as `class` and `for` |

Tags must be closed. Mistakes are reported with their place:

```text
/app/ui/pages/index.lyns:9:15: Mismatched closing tag </div> for <p>
/app/ui/pages/index.lyns:12:5: There is no component <Cuonter> in the project
/app/ui/pages/index.lyns:12:5: <Counter> needs 'start'
```

A URL attribute (`href`, `src`, `action`, ...) with a scheme like `javascript:` is written as `about:blank`.

A function with a small first letter may return markup too (`func row(_ t: String) -> LynNode`), as a helper for the server. Event handlers
can't be in it, and markup that state changes can't call it. Use a component for those.

### Trusted HTML

`html={…}` puts HTML in an element as it is. Use it only for HTML that you made or sanitized yourself. The element can't have children as
well (`Element <div html={...}> cannot also have children`).

```swift
// ui/components/article.lyns
func ArticleBody(rendered: String) -> LynNode {
    return (<div class="article" html={rendered} />)
}
```

## Props

The function's parameters are the component's attributes, by name and with their Swift types: `start={5}` for an `Int`, not `start="5"`. A
parameter with a default, or an Optional, may be left out. `<Toggle on />` passes `true`.

`children` is what stands between the tags:

```swift
// ui/components/card.lyns
func Card(title: String, children: LynNode) -> LynNode {
    return (
        <section class="card">
            <h2>{title}</h2>
            {children}
        </section>
    )
}
```

```swift
// ui/pages/about.lyns
func About() -> LynNode {
    return (<Card title="About us"><p>We sell tea.</p></Card>)
}
```

A prop that reads state follows it: `<Badge text={"\(count)"} />` shows the new count. See
[Components in markup that state changes](#components-in-markup-that-state-changes).

Components take values, not event handlers. `<Card onClick={…}>` is an error:
`<Card> can't take an event handler (onClick): components get values`. Put the handler on an element, or share state with
[`context()`](context.md).

## Static and interactive

A component without state in its markup and without event handlers is **static**: the server renders it, and the browser gets no code for
it. Any other component is an **island**: the page carries its state, the values its code reads, and the JavaScript of its handlers. What
exactly is sent is in [What the page still gets](#what-the-page-still-gets).

## State

`state(first)` is the value of a variable at the top of the component:

```swift
// ui/pages/todo.lyns
struct Todo: Codable {
    let id: Int
    let title: String
    var done: Bool
}

func newTodo(_ title: String, id: Int) -> Todo { Todo(id: id, title: title, done: false) }

func TodoList() -> LynNode {
    var draft = state("")
    var items: [Todo] = state([newTodo("Buy tea", id: 1)])
    let open = items.filter { !$0.done }.count

    return (
        <main>
            <form onSubmit={(e) => {
                e.preventDefault()
                guard !draft.isEmpty else { return }
                items.append(newTodo(draft, id: items.count + 1))
                draft = ""
            }}>
                <input value={draft} onInput={(e) => draft = e.target.value} />
                <button>Add</button>
            </form>
            <p>Open: <b>{open}</b></p>
            <ul>
                {items.enumerated().map { i, t in
                    <li key={t.id}>
                        <label><input type="checkbox" checked={t.done} onChange={() => items[i].done = !t.done} /> {t.title}</label>
                        <button onClick={() => items.remove(at: i)}>Delete</button>
                    </li>
                }}
            </ul>
        </main>
    )
}
```

- State holds what is `Codable`: strings, numbers, booleans, arrays, dictionaries with String keys, Optionals, and your own structs.
- Give a variable a type when its first value doesn't show it: `var chosen: Int? = state(nil)`, `var items: [Todo] = state([])`.
- **Derived values**: a `let` computed from state (`open` above) is computed again in the browser when the state changes. See
  [Swift in the Browser](browser-stdlib.md) for what it can use.
- Arrays, dictionaries and fields can be changed in place (`items.append(x)`, `cart["tea"] = 2`, `items[i].done = true`).
- A struct can't be created in a handler (`Todo(id: 1, …)` is server code). Let a server function return it, like `newTodo` above.
- Handlers change state. A `state()` variable that the body of the component changes is a derived value too, and handlers can't change it: see
  [Conditions](#conditions-if).

## Conditions: `if`

An `if` that reads state works the way it reads. Values assigned in its branches update in the browser, and so does the markup the
component returns from them:

```swift
// ui/pages/inbox.lyns
struct Message: Codable {
    let subject: String
    let body: String
}

func loadMessages() -> [Message] { [Message(subject: "Welcome", body: "Good to have you here.")] }

func Inbox() -> LynNode {
    var messages: [Message] = state(loadMessages())
    var open: Int? = state(nil)

    var label = "No messages"
    if messages.count > 9 {
        label = "Lots of messages"
    } else if !messages.isEmpty {
        label = "\(messages.count) messages"
    }

    if let i = open {
        return (<article><button onClick={() => open = nil}>Back</button><p>{messages[i].body}</p></article>)
    }
    return (
        <section>
            <h2>{label}</h2>
            <ul>{messages.enumerated().map { i, m in <li onClick={() => open = i}>{m.subject}</li> }}</ul>
            <button onClick={() => messages = []}>Empty</button>
        </section>
    )
}
```

`else if`, nested `if`s, `guard`, `if let`, `if` as a value, `?:`, `+=`, `append`, and markup in a local
(`var panel: LynNode = <p>...</p>`) work. `Page.title()`, `Page.head()` and `Page.redirect()` follow the same paths.

A value that the body chooses may be declared with `state()`, to show who reads the code that it changes on the page:

```swift
// ui/pages/level.lyns
func Level() -> LynNode {
    var count = state(0)
    var level = state("low")
    if count > 2 { level = "high" } else { level = "low" }
    return (<button onClick={() => count += 1}>{count}: {level}</button>)
}
```

`level` follows `count`. It works like `var level = "low"`: if nothing it reads is state, the server computes it once. Change a variable in
one place, in the body or in handlers: the body would overwrite what a handler gave it, so both together are an error. Let handlers change
one variable, and compute a second one from it. Variables of `context()`, `live()` and `call()` change in handlers only.

### Branches for some visitors only

The server decides a condition that reads no state. The browser gets the answer, and the page has nothing that only the other branch reads:

```swift
// ui/components/salaries.lyns
struct Salary: Codable {
    let name: String
    let amount: Int
}

func salaries() -> [Salary] { [Salary(name: "Ann", amount: 5200)] }

func Salaries(isAdmin: Bool) -> LynNode {
    var open = state(false)
    if !isAdmin {
        return (<p onClick={() => open.toggle()}>{open ? "Ask your manager for access." : "Not for you"}</p>)
    }
    let rows = salaries()
    if open { return (<ul>{rows.map { r in <li>{r.name}: {r.amount}</li> }}</ul>) }
    return (<button onClick={() => open = true}>Show salaries</button>)
}
```

A visitor who isn't an admin gets no `rows`. The same goes for `{isAdmin && open ? secret : "no"}` in markup, for values assigned in
branches, for conditions held in a local in one step or several, for attributes, titles and event handlers, and for state that only the
other branch reads.

Put the decision in a `let` when it can fail or calls a function of yours: `let admin = try isAdmin(user)`. The compiler asks for that where
it matters. And don't take the decision from a parameter of a page: those come from the URL
([Pages](pages.md#parameters)).

A condition on state that is written twice counts as one: after `if open && !isAdmin { return ... }`, what `if open` guards isn't in the page
of a visitor who isn't an admin. Conditions that only mean the same (`n > 0` and `n != 0`) don't.

### What the page still gets

- **The code of every branch and every event handler, with the text written in it.** Data belongs in values, not in literals.
- Of a value with fields (a struct, a dictionary, a `LynValue`), **the fields that browser code reads**, by name: where `user.name` is read,
  every row's `name` is sent, and never its `passwordHash`. All of it is sent when the code uses it as a whole: passes it to a server
  function, compares it, reads a key that isn't written out (`row[key]`), or puts it in a `context()`. In a list, every row is sent, also
  those a `filter` on state leaves out.
- The props of a component that the browser renders: the fields its code reads, whatever it decides itself.
- The value of a `context()` that a component on the page uses.
- What a function answers the browser (an event handler's call, a `live()` that asks again) is all of what it returns.

### What can't be followed

Each of these is an error at its line, when the browser needs the value:

| Code | Error |
| --- | --- |
| `for x in xs { label += x }` where the loop reads state (also in a `switch` or `do`, or by a method that changes it) | ``'label' is changed inside `for` here…``. Give it its value with `=`, `map` or `reduce` |
| `n = 1` in the body, and `n += 1` in a handler | `state variable 'n' is computed in the component body and also changed in an event handler. Change it in one place: …` |
| `theme = "dark"` in the body, where `theme` is `context()`, `live()` or `call()` | `'theme' is state: change it in an event handler, not while the component renders` |
| `if open { x = load() }` | ``load() runs on the server, and this is computed again in the browser when state changes. Call it in a `let` that reads no state, above what depends on state, or in an event handler`` |
| `let x = load()` after a `return` that depends on state | The same. Move it above that `if` |
| A `return` inside a loop or a `switch`, in a component with state | ``This component has state, and a `return` inside `switch` can't be followed in the browser. Choose what to return with if/else or `?:` `` |
| `state()`, `context()`, `live()` or `call()` after a `return` that depends on state | ``state() comes after a return that depends on state, so the server may never come to it: move it above that `if` `` |

A function written inside the component runs in the browser, if it only uses what the browser has. It can call those above it.

## Components in markup that state changes

```swift
// ui/pages/panels.lyns
func Panel(text: String) -> LynNode {
    var big = state(false)
    return (<p class={big ? "big" : ""} onClick={() => big.toggle()}>{text}</p>)
}

func Panels() -> LynNode {
    var open = state(false)
    var name = state("tea")
    return (
        <main>
            <button onClick={() => open.toggle()}>{open ? "Close" : "Open"}</button>
            <input value={name} onInput={(e) => name = e.target.value} />
            {open ? <Panel text={"About \(name)"} /> : nil}
        </main>
    )
}
```

The browser renders `Panel` here, with state of its own, and its code comes along. So while it renders it can't call server functions, use
`live()` or `call()`, or set the page's head: pass it values. Its handlers can call server functions.

`children` can't be rendered again in the browser either. To open and close something around them, keep them in the page and hide them:

```swift
// ui/components/fold.lyns
func Fold(title: String, children: LynNode) -> LynNode {
    var open = state(false)
    return (
        <section>
            <button onClick={() => open.toggle()}>{title}</button>
            <div hidden={!open}>{children}</div>
        </section>
    )
}
```

What stands between the tags of such a component may not follow state or have handlers itself. Make it a component:
`<Fold title="Cart"><CartButton /></Fold>`.

## Events

An attribute `on` + a capital, such as `onClick`, `onInput`, `onSubmit`, `onKeyDown` or `onDrop`, takes a handler:

```swift
// ui/pages/events.lyns
func Events() -> LynNode {
    var text = state("")
    var log = state("")

    func clear() {
        text = ""
        log = "cleared"
    }

    return (
        <main>
            <input value={text}
                   onInput={(e) => text = e.target.value}
                   onKeyDown={(e) => { if e.key == "Escape" { clear() } }} />
            <button onClick={() => text = "x"}>One expression</button>
            <button onClick={() => { text = text.uppercased(); log = "done" }}>Several statements</button>
            <button onClick={clear}>A function of the component</button>
            <p>{log}</p>
        </main>
    )
}
```

A handler is written `() => …` or `(e) => …`, with one expression or a block in braces. Inside is Swift:
`let`/`var`, `if`, `guard`, `for … in`, `do`/`catch`, assignments and calls. [Swift in the Browser](browser-stdlib.md) has the whole list.
`e` is the browser's event: `e.target.value`, `e.target.checked`, `e.key`, `e.preventDefault()`.

`onclick={…}` in small letters is an error: `Lowercase event attribute 'onclick={...}' is forbidden; use 'onClick={...}'`.

`onMount` runs once, with the element, when the component is ready in the page:

```swift
// ui/components/focused.lyns
func FocusedInput() -> LynNode {
    return (<input onMount={(el) => el.focus()} />)
}
```

## Server functions

A handler that calls a top-level function calls it on the server:

```swift
// ui/pages/subscribe.lyns
func subscribe(email: String) throws -> String {
    let clean = try validate(["email": .string(email)], ["email": "required|email"])
    if email == "taken@example.com" { throw RpcError("Already subscribed", status: 409) }
    return "Subscribed \(clean["email"]?.stringValue ?? "")"
}

func Subscribe() -> LynNode {
    var email = state("")
    var message = state("")
    var busy = state(false)

    return (
        <form onSubmit={(e) => {
            e.preventDefault()
            busy = true
            do { message = try subscribe(email: email) } catch { message = error.localizedDescription }
            busy = false
        }}>
            <input value={email} onInput={(e) => email = e.target.value} />
            <button disabled={busy}>Subscribe</button>
            <p>{message}</p>
        </form>
    )
}
```

- The call waits for the answer, and the next line runs after it. There is no `await`, and the function can't be `async`.
- It may live in any file of the app. Arguments may be given by name or by position; names may be left out (`subscribe(email)`).
- Arguments and results travel as JSON: use `Codable` types. They are checked: a String sent for an `Int` is refused with 400
  (`Argument 'id' must be an integer`).
- `throw` for what can go wrong. An index out of range or a `nil` unwrapped with `!` [stops the whole app](limits.md#swift).
- Only functions that a handler, `live()` or `call()` uses can be called over the network. Others answer as a name that doesn't exist does.

**Every function that a handler calls can be called by anyone** who can reach the app, with any arguments. Check the user and the input in
the function: see [Auth and Middleware](auth-and-middleware.md#guards).

### Errors of a server function

In `catch`, `error.localizedDescription` is:

| The function threw | Message |
| --- | --- |
| `RpcError("Already subscribed", status: 409)` | `Already subscribed` |
| `ValidationError`, from `validate` | `The email must be a valid email address.`, and `(and 2 more errors)` if there are more |
| Any other error | `Server function subscribe() failed`. In development also what it was |
| (The server couldn't be reached) | `Could not reach the server to call subscribe()` |

An error that isn't caught goes to the browser's console.

`error.status` is the status, and `error.data` a `LynValue` with the `data` of an `RpcError`. After a failed `validate` it has the messages by field:

```swift
// ui/pages/seats.lyns
func book(seat: String) throws {
    _ = try validate(["seat": .string(seat)], ["seat": "required|max:3"])
    throw RpcError("This seat is taken", status: 409, data: ["free": ["4A", "9F"]])
}

func Seats() -> LynNode {
    var seat = state("")
    var problem = state("")
    return (
        <form onSubmit={(e) => {
            e.preventDefault()
            do { try book(seat: seat) } catch {
                if error.status == 409 { problem = "Taken. Free: \(error.data["free"]?[0]?.stringValue ?? "none")" }
                else { problem = error.data["errors"]?["seat"]?[0]?.stringValue ?? error.localizedDescription }
            }
        }}>
            <input value={seat} onInput={(e) => seat = e.target.value} />
            <p>{problem}</p>
        </form>
    )
}
```

Unexpected errors are in the terminal or the log of the app: see [Logging errors](auth-and-middleware.md#logging-errors).

## Requests with call()

`call()` runs a request and keeps its result, status and progress in state:

```swift
// ui/pages/search.lyns
struct Hit: Codable {
    let id: Int
    let name: String
}

func teas(q: String) -> [Hit] {
    [Hit(id: 1, name: "Green tea"), Hit(id: 2, name: "Black tea"), Hit(id: 3, name: "Mint")]
        .filter { $0.name.lowercased().contains(q.lowercased()) }
}

func Search() -> LynNode {
    var q = state("")
    let (found, status, error, loading, run) = call(teas(q: q), lazy: true)

    return (
        <main>
            <input value={q} onInput={(e) => { q = e.target.value; run() }} />
            <p>{loading ? "Searching" : status}</p>
            <p class="error">{error}</p>
            <ul>{(found.arrayValue ?? []).map { t in <li key={t["id"]}>{t["name"]}</li> }}</ul>
        </main>
    )
}
```

The first argument is a call of a server function, as above, or a URL: `call("/api/teas?q=\(encodeURIComponent(q))")`. It is computed again for
each request. A new request cancels the one before it, so only the newest answer counts.

The values, in order. Use `_` for one you don't need, and leave out those at the end:

| Value | Type | Meaning |
| --- | --- | --- |
| data | `LynValue` | The answer, `.null` before the first one |
| status | `String` | `idle`, `loading`, `success` or `error` |
| error | `String?` | The message |
| loading | `Bool` | `true` while a request is out |
| run | function | Starts a request: `run()`, or for a URL `run(body)` |
| progress | `Int` | 0 to 100 for an upload |

`LynValue` is JSON whose shape Swift doesn't know: read it with `["name"]`, `.arrayValue`, `.stringValue`, `.intValue`, `.doubleValue` and
`.boolValue`, or show it as it is.

| Option | Meaning |
| --- | --- |
| `lazy: true` | Wait for `run()`. Without it a `GET` starts when the page loads. Other methods always wait, unless you say `lazy: false` |
| `method: "POST"` | Default `GET`. A literal |
| `body: ["q": q]` | Sent as JSON. A file is sent as a form with the field `file` |
| `headers: ["Accept": "text/csv"]` | Request headers |
| `credentials: "include"` | As for `fetch` |
| `initial: ["a"]` | `data` before the first answer |

They are for URLs: `call(teas(q: q), method: "POST")` is an error. An upload with progress is in
[Uploads and Storage](uploads-and-storage.md#progress).

## Drag and drop

The browser's drag events work as they are:

```swift
// ui/pages/sort.lyns
func Sort() -> LynNode {
    var items = state(["One", "Two", "Three"])
    var dragged = state("")

    return (
        <ul>
            {items.map { item in
                <li key={item} draggable="true"
                    onDragStart={() => dragged = item}
                    onDragOver={(e) => e.preventDefault()}
                    onDrop={(e) => {
                        e.preventDefault()
                        guard let to = items.firstIndex(of: item) else { return }
                        items.removeAll { $0 == dragged }
                        items.insert(dragged, at: min(to, items.count))
                    }}>
                    {item}
                </li>
            }}
        </ul>
    )
}
```

## Permissions in markup

`permission="…"` on an element or a component leaves it out for users without that permission:

```swift
// ui/components/toolbar.lyns
func Toolbar() -> LynNode {
    return (
        <nav>
            <a href="/tasks">Tasks</a>
            <a href="/tasks/trash" permission="tasks.delete">Trash</a>
            {isAllowed("reports.view") ? <a href="/reports">Reports</a> : nil}
        </nav>
    )
}
```

This hides; it doesn't protect. The function behind the button must check too. See
[Auth and Middleware](auth-and-middleware.md#permissions).

## Common mistakes

| Error | Cause |
| --- | --- |
| ``The type of `rows` isn't known here. Give it one, so the browser computes the same`` | Browser code needs to know whether something is an Int or a Double, or which fields it has. Annotate it: `let rows: [Row] = …` |
| ``In a string this would show as "Optional(...)": unwrap it with `??` `` | `"\(name)"` with an Optional |
| ``A condition is a Bool, and this is an Int`` | `n ? "a" : "b"`. Write `n > 0` |
| ``The browser can't run this Swift: `while n < 3 { … }`. Put it in a function of its own, which runs on the server`` | Code in a handler that has no translation. See [Swift in the Browser](browser-stdlib.md) |
| `There is no function nope() in the project's .lyns files, so a handler can't call it on the server` | Misspelled, or a function of the component that stands further down: move it up |
| `money() is in a .swift file, so only the server has it` | Handlers call functions of `.lyns` files only, so that no other function can be called from outside |
| `'async' functions are not supported in .lyns components/handlers; server RPCs auto-await` | See [Limits](limits.md#swift) |
