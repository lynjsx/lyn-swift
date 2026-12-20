# Shared Context

`context(key, first)` is state that several components of a page share. It is used like `state()`, but only handlers can change it:

```swift
// ui/components/shop.lyns
func AddToCart(sku: String) -> LynNode {
    var cart: [String] = context("cart", [])
    return (<button onClick={() => cart.append(sku)}>Add {sku}</button>)
}

func CartBadge() -> LynNode {
    var cart: [String] = context("cart", [])
    return (<span class="badge">Cart: {cart.count}</span>)
}
```

```swift
// ui/pages/index.lyns
func Index() -> LynNode {
    return (<main><CartBadge /><AddToCart sku="tea" /><AddToCart sku="mug" /></main>)
}
```

A click on either button updates the badge. The components don't need to know each other; the key joins them. The key is a string literal,
and the first value has the same type everywhere.

The value lives as long as the page in the browser, and stays while the visitor follows links within the app. Loading a page anew starts
with what the server renders, so save what must last on the server: in the [session](auth-and-middleware.md#sessions), for example.

## Values from the server

The first component that names a key decides its value, unless the server has set it. A page can do that before its components render:

```swift
// ui/pages/cart.lyns
func savedCart() -> [String] { Session.get("cart")?.arrayValue?.compactMap(\.stringValue) ?? [] }

func saveCart(_ skus: [String]) {
    Session.put("cart", .array(skus.prefix(50).map { .string($0) }))
}

func Cart() throws -> LynNode {
    Context.set("cart", try LynJson.encode(savedCart()))
    return (<main><CartBadge /><AddToCart sku="tea" /><SaveCart /></main>)
}

func SaveCart() -> LynNode {
    var cart: [String] = context("cart", [])
    return (<button onClick={() => saveCart(cart)}>Save</button>)
}
```

`Context.set` takes a `LynValue`; `LynJson.encode` makes one of any `Codable` value. During a request it holds for that request only. In the
bootstrap file it sets a value for every request: never put something there that belongs to one user.

`Context.define` computes a value when something asks for it, once per request:

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    Context.define("me") { .string(Auth.user()?["name"]?.stringValue ?? "guest") }
    Context.define("stripe_key", serverOnly: true) { .string(Env.get("STRIPE_KEY") ?? "") }
    Context.define("report", allow: ["Report*"]) { .string("May") }
    Context.define("tools", guard: { _ in isAllowed("admin.tools") }) { .array([.string("wipe")]) }
}
```

`try Context.get("me")` reads a value in server code.

## Who may read a key

The value of `context()` is part of the page's source. For values that the browser must never get, or only some components, give
`Context.define` or `Context.set` a rule:

| Option | Meaning |
| --- | --- |
| `serverOnly: true` | Only `Context.get` may read it |
| `allow: ["Report*"]` | Only these components may use it. `*` stands for anything |
| `guard: { component in … }` | Asked each time |

A component that isn't allowed throws, and the page shows that error instead:

```text
Context key 'stripe_key' is server-only and cannot be exposed to the browser.
Component 'Other' is not allowed to access context 'report'.
Access denied to context 'tools' by guard policy.
```

With `Context.strict(true)` only keys that the server set or defined can be used:
`Context key 'crat' is not defined (strict mode enabled). Did you mean 'cart'?`

## Layers: zIndex

`zIndex` gives layers an order without scattered numbers, the same on the server and in the browser:

| Layer | Value |
| --- | --- |
| `base` | 0 |
| `sticky` | 100 |
| `dropdown` | 200 |
| `overlay` | 300 |
| `drawer` | 400 |
| `modal` | 500 |
| `popover` | 600 |
| `toast` | 700 |
| `tooltip` | 800 |

```swift
// ui/components/modal.lyns
func Modal() -> LynNode {
    var open = state(false)
    let layer = zIndex("modal")
    return (
        <div>
            <button onClick={() => open = true}>Open</button>
            <div class="modal" hidden={!open} style={["z-index": "\(layer)"]}>
                <button onClick={() => open = false}>Close</button>
            </div>
        </div>
    )
}
```

`zIndex("modal", offset: 5)` adds an offset. `zIndexNext("modal")` gives the next free number above the layer, for windows that open on top of
each other, and `zIndexRelease("modal", value: n)` gives it back. An unknown layer is 0. `ZIndex.configure(["modal": 1000])` in the bootstrap file
changes the numbers for the server; the browser keeps those of the table, so compute them in a `let` that reads no state, as above.
