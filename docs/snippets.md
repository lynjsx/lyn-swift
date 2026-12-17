# Snippets

Short recipes to copy. Each is a page you can put in `ui/pages/` and open.

## Counter

```swift
// ui/pages/counter.lyns
func Counter() -> LynNode {
    var count = state(0)
    return (
        <main>
            <button onClick={() => count -= 1}>−</button>
            <b>{count}</b>
            <button onClick={() => count += 1}>+</button>
        </main>
    )
}
```

## Form with errors per field

A handler only sees the message of an error. To show one at each field, let the function return them:

```swift
// ui/pages/contact.lyns
struct SendResult: Codable {
    var sent: Bool = false
    var errors: [String: String] = [:]
}

func sendMessage(email: String, text: String) -> SendResult {
    do {
        _ = try validate(["email": .string(email), "text": .string(text)], ["email": "required|email", "text": "required|min:10|max:2000"])
        print("Message from \(email)")
        return SendResult(sent: true)
    } catch let e as ValidationError {
        return SendResult(errors: e.errors.compactMapValues(\.first))
    } catch {
        return SendResult(errors: ["text": "That didn't work. Try again later."])
    }
}

func Contact() -> LynNode {
    var email = state("")
    var text = state("")
    var result: SendResult = state(SendResult())

    return (
        <form onSubmit={(e) => { e.preventDefault(); result = sendMessage(email: email, text: text) }}>
            <input value={email} onInput={(e) => email = e.target.value} placeholder="Email" />
            <small class="error">{result.errors["email"]}</small>
            <textarea value={text} onInput={(e) => text = e.target.value}></textarea>
            <small class="error">{result.errors["text"]}</small>
            <button>Send</button>
            {result.sent ? <p>Thank you</p> : nil}
        </form>
    )
}
```

## Filter a list while typing

```swift
// ui/pages/teas.lyns
func Teas() -> LynNode {
    var query = state("")
    let teas = ["Assam", "Darjeeling", "Earl Grey", "Sencha"]
    let shown = teas.filter { query.isEmpty || $0.lowercased().contains(query.lowercased()) }

    return (
        <main>
            <input type="search" value={query} onInput={(e) => query = e.target.value} placeholder="Filter" />
            <ul>{shown.map { t in <li key={t}>{t}</li> }}</ul>
            {shown.isEmpty ? <p>No such tea</p> : nil}
        </main>
    )
}
```

## Search after a pause

Handlers have no timers, so a small script tells when the visitor stops typing. It sends an event `pause`, which `onPause` hears:

```js
// public/pause.js
document.addEventListener('input', (e) => {
  clearTimeout(e.target.pauseTimer);
  e.target.pauseTimer = setTimeout(() => e.target.dispatchEvent(new Event('pause', { bubbles: true })), 300);
});
```

```swift
// ui/pages/find.lyns
func findCities(q: String) -> [String] {
    let cities = ["Berlin", "Bern", "Lima", "Lisbon", "London"]
    return q.isEmpty ? [] : cities.filter { $0.lowercased().hasPrefix(q.lowercased()) }
}

func Find() -> LynNode {
    Page.head("<script src=\"/pause.js\"></script>")
    var q = state("")
    let (cities, _, _, loading, search) = call(findCities(q: q), lazy: true)

    return (
        <main>
            <input value={q} onInput={(e) => q = e.target.value} onPause={() => search()} />
            <p>{loading ? "Searching" : ""}</p>
            <ul>{(cities.arrayValue ?? []).map { c in <li key={c}>{c}</li> }}</ul>
        </main>
    )
}
```

`call()` keeps the answer to the last search only, even if an older one arrives later.

## Dialog

```swift
// ui/pages/remove.lyns
func Remove() -> LynNode {
    var open = state(false)
    var removed = state(false)
    let layer = zIndex("modal")

    return (
        <main>
            <button onClick={() => open = true}>Delete account</button>
            {open ? <div class="overlay" style={["z-index": "\(layer)"]} onClick={() => open = false}>
                <div role="dialog" aria-modal="true" onClick={(e) => e.stopPropagation()}>
                    <p>Are you sure?</p>
                    <button onClick={() => { removed = true; open = false }}>Delete</button>
                    <button onClick={() => open = false}>Cancel</button>
                </div>
            </div> : nil}
            <p>{removed ? "Deleted" : ""}</p>
        </main>
    )
}
```

For a plain question, `let sure = Bool(window.confirm("Are you sure?"))` in a handler is enough.

## Tabs that stay in the URL

```swift
// ui/pages/info.lyns
func Info(tab: String = "about") -> LynNode {
    var current = state(tab)
    let tabs = ["about", "price", "reviews"]

    return (
        <main>
            <nav>
                {tabs.map { t in
                    <button key={t} class={t == current ? "on" : ""} onClick={() => {
                        current = t
                        window.__lyn.navigate("?tab=" + t, ["shallow": true, "replace": true])
                    }}>{t}</button>
                }}
            </nav>
            <section hidden={current != "about"}>About us</section>
            <section hidden={current != "price"}>Prices</section>
            <section hidden={current != "reviews"}>Reviews</section>
        </main>
    )
}
```

With `shallow` the URL changes and the page stays. With `replace` the back button doesn't go through the tabs.

## More rows on demand

```swift
// ui/pages/log.lyns
struct Entry: Codable {
    let id: Int
    let text: String
}

func entries(after: Int) -> [Entry] {
    let all = (1...50).map { Entry(id: $0, text: "Entry \($0)") }
    return Array(all.filter { $0.id > after }.prefix(20))
}

func Log() -> LynNode {
    var rows: [Entry] = state(entries(after: 0))
    var more = state(true)

    return (
        <main>
            <ul>{rows.map { r in <li key={r.id}>{r.text}</li> }}</ul>
            <button hidden={!more} onClick={() => {
                let next = entries(after: rows.last?.id ?? 0)
                rows.append(contentsOf: next)
                more = next.count == 20
            }}>More</button>
        </main>
    )
}
```

## Edit in place

```swift
// ui/pages/names.lyns
func rename(_ old: String, to name: String) throws -> String {
    guard !name.isEmpty else { throw RpcError("A name can't be empty", status: 422) }
    return name.capitalized
}

func NameRow(name: String) -> LynNode {
    var shown = state(name)
    var draft = state(name)
    var editing = state(false)
    var message = state("")

    if !editing { return (<p>{shown} <button onClick={() => editing = true}>Edit</button></p>) }
    return (
        <form onSubmit={(e) => {
            e.preventDefault()
            do { shown = try rename(shown, to: draft); editing = false; message = "" } catch { message = error.localizedDescription }
        }}>
            <input value={draft} onInput={(e) => draft = e.target.value} />
            <button>Save</button> {message}
        </form>
    )
}

func Names() -> LynNode {
    return (<main>{["Ann", "Bo"].map { n in <NameRow name={n} /> }}</main>)
}
```

## A function for some users only

```swift
// ui/pages/articles.lyns
@Permission("articles.publish")
@RateLimit(max: 20, decaySeconds: 60)
func publishArticle(id: Int) throws -> String {
    print("Published \(id)")
    return "Published"
}

func Articles() -> LynNode {
    var message = state("")
    return (
        <main>
            <button permission="articles.publish" onClick={() => {
                do { message = try publishArticle(id: 1) } catch { message = error.localizedDescription }
            }}>Publish</button>
            <p>{message}</p>
        </main>
    )
}
```

## JSON endpoint and CSV download

```swift
// ui/api/sales.lyns
struct Sale: Codable {
    let month: String
    let total: Int
}

func sales() -> [Sale] { [Sale(month: "May", total: 120), Sale(month: "June", total: 140)] }

@Route("GET", "/api/sales")
func salesJson() -> [Sale] { sales() }

@Route("GET", "/sales.csv")
func salesCsv() -> Response {
    let csv = "month,total\n" + sales().map { "\($0.month),\($0.total)\n" }.joined()
    return Response(headers: ["Content-Type": "text/csv; charset=utf-8", "Content-Disposition": "attachment; filename=\"sales.csv\""], body: csv)
}
```

## Elsewhere in the guides

- [Sign-in page](auth-and-middleware.md#signing-in)
- [Upload with progress](uploads-and-storage.md#progress)
- [List that updates for everyone](live.md)
- [Background job with a progress bar](queue-and-schedule.md#progress)
- [Drag and drop](components.md#drag-and-drop)
- [Remembering a choice in the browser](browser-stdlib.md#the-event-and-the-browser)
- [Copy button](browser-stdlib.md#your-own-javascript)
- [Logging requests](auth-and-middleware.md#middleware)
