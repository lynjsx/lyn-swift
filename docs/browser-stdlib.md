# Swift in the Browser

Event handlers, and everything that depends on state, run in the browser as JavaScript that the compiler writes from your Swift. It gives
the same answers as Swift: `7 / 2` is 3, `"é".count` is 1, a Double shows as `5.0`. What it can't translate is a compile error with its line.

Everything else in a component, and every function outside one, runs on the server, where all of Swift works. So when the browser can't do
something, compute it in a `let` that reads no state, or in a [server function](components.md#server-functions) that a handler calls.

```swift
// ui/pages/order.lyns
struct Line: Codable {
    let name: String
    let price: Double
    var qty: Int
}

func lines() -> [Line] { [Line(name: "Tea", price: 4.5, qty: 1), Line(name: "Mug", price: 12, qty: 2)] }

func Order() -> LynNode {
    let vat = 0.2                                          // the server's: no state in it
    var rows: [Line] = state(lines())
    var code = state("")

    let net = rows.reduce(0.0) { $0 + $1.price * Double($1.qty) }
    let off = code.trimmingCharacters(in: .whitespaces).uppercased() == "TEA10" ? 0.1 : 0.0
    let total = net * (1 - off) * (1 + vat)

    return (
        <main>
            {rows.enumerated().map { i, r in
                <p key={r.name}>{r.name} <input type="number" value={r.qty} onInput={(e) => rows[i].qty = Int(e.target.value) ?? 0} /></p>
            }}
            <input value={code} placeholder="Code" onInput={(e) => code = e.target.value} />
            <p>{rows.filter { $0.qty > 0 }.map(\.name).joined(separator: ", ")}: ${formatNumber(total, 2)}</p>
        </main>
    )
}
```

## Types

The compiler has to know the types, because the same signs mean different things for an Int and a Double. It takes them from literals,
annotations, what your functions return, and the stored properties of your structs, where `var sent = false` is a Bool. It also knows what the functions in your `.swift` files return. Where it doesn't know
a type, it asks for it. Give the value a name and a type:

```text
ui/pages/order.lyns:14:21: The type of `rows` isn't known here. Give it one, so the browser computes the same: `var x: [String] = ...`
```

| Type | Notes |
| --- | --- |
| `Int` | Up to 2^53. An operation that goes past it stops with an error in the console, and the server refuses to send a larger number. Send it as a String |
| `Double`, `String`, `Bool` | |
| Optional | `nil`, `?.`, `??`, `!`, `if let`, `guard let` |
| Arrays, dictionaries with String keys | |
| Your `Codable` structs | Read fields, and change them in state. Creating one, its methods and its computed properties are on the server. A struct with its own `CodingKeys` can't be read |
| `LynValue` | JSON of any shape: `["key"]`, `.stringValue`, `.intValue`, `.doubleValue`, `.boolValue`, `.arrayValue`, `.isNull`, `.coercedString` |

Dates, sets, tuples and enums stay on the server. Turn them into Strings or numbers first: `let day = date.formatted()`.

## Expressions

- `+ - * / %`, comparisons, `&& || !`, `?:`, `??`, `...` and `..<`, string interpolation. Both sides have one type, as in Swift:
  `Double(n) * 1.5`.
- Literals of arrays and dictionaries, `xs[i]`, `d["key"]`, `d["key", default: 0]`.
- Closures: `{ x in x.name }`, `{ $0 > 2 }`, `\.name`, `+`, `<`. Before its value a closure may have `let`s: `{ x in let y = x.price * 2; return "\(y)" }`. Nothing else: decide with `?:`.

| On | There is |
| --- | --- |
| String | `count`, `isEmpty`, `first`, `last`, `uppercased`, `lowercased`, `hasPrefix`, `hasSuffix`, `contains("…")`, `prefix`, `suffix`, `dropFirst`, `dropLast`, `split(separator:)`, `components(separatedBy:)`, `replacingOccurrences(of:with:)`, `trimmingCharacters(in: .whitespaces)` and `.whitespacesAndNewlines` |
| Array | `count`, `isEmpty`, `first`, `last`, `indices`, `map`, `compactMap`, `flatMap`, `filter`, `reduce`, `sorted`, `reversed`, `contains`, `contains(where:)`, `first(where:)`, `firstIndex(of:)`, `firstIndex(where:)`, `allSatisfy`, `joined`, `enumerated().map`, `prefix`, `suffix`, `dropFirst`, `dropLast`, `min()`, `max()` |
| Dictionary | `count`, `isEmpty`, `keys`, `values`. In no order: write `d.keys.sorted().map { … }` |
| Int, Double | `description`, and `rounded()` for a Double |
| Functions | `max`, `min`, `abs`, `floor`, `ceil`, `round`, `sqrt`, `pow`, `clamp(n, low, high)`, `sum(xs)`, `Int(…)`, `Double(…)`, `String(…)`, `String(repeating:count:)`, `String(format:…)`, `formatNumber`, `encodeURIComponent`, `decodeURIComponent`, `isAllowed`, `zIndex` |

`Int("5")` and `Double("5")` are Optionals, as in Swift: `Int(e.target.value) ?? 0`.

Some of these are Lyn's own, and work on the server too:

```swift
print(formatNumber(1234567.891, 2))        // 1,234,567.89
print(clamp(12, 1, 5), sum([1.5, 2]))      // 5 3.5
print(encodeURIComponent("tea & milk"))    // tea%20%26%20milk
```

## In handlers

Handlers and the functions inside a component also have statements:

| Statement | |
| --- | --- |
| `let`, `var` | |
| `if`, `else if`, `if let`, `guard … else { return }` | |
| `for x in xs`, `for i in 0..<5` | Without `where`, `break` and `continue` |
| `do { try … } catch { … }` | `error.localizedDescription`, and [what the server sent](components.md#errors-of-a-server-function): `error.status`, `error.data`. `catch let e as RpcError { … } catch { … }` works too |
| `=`, `+=`, `-=`, `*=`, `/=` | On state, its fields and its elements |
| `append`, `append(contentsOf:)`, `insert(_:at:)`, `remove(at:)`, `removeAll()`, `removeAll { … }`, `removeFirst()`, `removeLast()`, `reverse()`, `removeValue(forKey:)`, `toggle()` | On state |
| `save(x)`, `try save(x)`, `_ = try save(x)` | Calls the server and waits |
| `add()` | Another function of the component that stands above this one |
| `if confirm("Delete it?") { … }`, `guard confirm(…) else { return }` | Asks the visitor. Also `alert(…)` and `prompt(…)`, which gives an Optional |
| `navigate("/orders")` | Goes to a page. `shallow:`, `replace:`, `title:`, `reload:`: see [Navigation](pages.md#navigation) |
| `print(x)` | To the browser's console |

## The event and the browser

The event has `target` and `currentTarget` (with `value`, `checked`, `name`, `id`, `textContent`, `scrollTop` and others), `key`, `code`,
`shiftKey`, `ctrlKey`, `altKey`, `metaKey`, `clientX`, `clientY`, `preventDefault()` and `stopPropagation()`.

Handlers can use `window`, `document`, `navigator`, `location`, `history`, `localStorage`, `sessionStorage` and `console`. Swift doesn't know
the types of what they give, so convert a value before you use it:

```swift
// ui/pages/theme.lyns
func Theme() -> LynNode {
    var theme = state("light")

    func flip() {
        theme = theme == "light" ? "dark" : "light"
        localStorage.setItem("theme", theme)
    }

    return (
        <div class={"page \(theme)"} onMount={() => theme = String(localStorage.getItem("theme") ?? "light")}>
            <button onClick={flip}>{theme == "light" ? "Dark" : "Light"}</button>
            <button onClick={() => {
                if confirm("Forget the theme?") { localStorage.removeItem("theme"); theme = "light" }
            }}>Forget</button>
        </div>
    )
}
```

The browser's functions take closures, in Swift's form and with `window.` or `document.` in front. So there are timers and listeners:

```swift
// ui/components/search.lyns
func search(_ q: String) -> [String] { ["Assam", "Sencha"].filter { $0.lowercased().contains(q.lowercased()) } }

func Search() -> LynNode {
    var q = state("")
    var timer = state(0)
    var found: [String] = state([])

    func ask() { found = search(q) }

    return (
        <section onMount={() => document.addEventListener("keydown", { e in if e.key == "Escape" { q = ""; found = [] } })}>
            <input value={q} onInput={(e) => {
                q = e.target.value
                window.clearTimeout(timer)
                timer = Int(window.setTimeout({ ask() }, 300)) ?? 0
            }} />
            <ul>{found.map { t in <li>{t}</li> }}</ul>
        </section>
    )
}
```

- A listener on `window` or `document` stays when the component goes. On a page that visitors come back to, use an element's own `onKeyDown` where you can.
- What gives a Promise is followed with `.then({ r in … })`, as in JavaScript: a handler doesn't wait for it. For requests to your app there are server functions and
  [`call()`](components.md#requests-with-call), which wait.

## Your own JavaScript

Put a file in `public/` and add it to the page. Handlers reach it through `window`:

```js
// public/copy.js
window.copyText = (text) => navigator.clipboard.writeText(text);
```

```swift
// ui/components/copy.lyns
func CopyButton(text: String) -> LynNode {
    Page.head("<script src=\"/copy.js\"></script>")
    return (<button onClick={() => window.copyText(text)}>Copy</button>)
}
```

To let a script change a component, send an event to one of its elements: a hidden `<input onInput={…} />` whose value the script sets, for
example.

## What isn't there

| Instead of | Write |
| --- | --- |
| `while`, `repeat`, `switch` | `for … in`, `if`/`else if` |
| `row = Row(id: 1)` in a handler | A server function that returns it |
| `Date()`, `UUID()`, `Int.random(in:)` | A server function, or `Double(window.Math.random())` in a `let` |
| `xs.forEach { … }` | `for x in xs { … }` |
| `n.isMultiple(of: 2)` | `n % 2 == 0` |
| `dictionary.map { … }` | `d.keys.sorted().map { k in … }` |
| `onClick={save}` with a method | A function of the component, or a server function |
| `if` in a closure | `?:` |

The errors look like this:

```text
ui/pages/x.lyns:9:34: The browser can't run this Swift: `while n < 3 { n += 1 }`. Put it in a function of its own, which runs on the server
ui/pages/x.lyns:9:93: The browser can't run `.isMultiple()` on an Int. Compute it in a `let` that reads no state, or in a server function
```

## When something fails in the browser

An index out of range, a `nil` that is unwrapped with `!`, or an integer past 2^53 stops the handler or the update, not the app. The page keeps
what it shows, and the console says where:

```text
[Lyn] <Index> click handler failed: RangeError: Index out of range: 3 of 1
```

The window also gets an event `lyn:error`, with `detail.error` and `detail.component`, for error reporting of your own.
