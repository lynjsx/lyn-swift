# Components: what runs where

The server runs a component once, as Swift, and sends finished HTML. When state changes, the browser computes again what
depends on it: the text, the attributes, the markup, and the page's title. The compiler writes that code from your Swift.

## Conditions: `if`

An `if` that reads state works the way it reads. Values assigned in its branches update in the browser, and so does the
markup the component returns from them:

```swift
func Inbox(user: String) -> LynNode {
    var messages: [Message] = state(loadMessages(user))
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
        </section>
    )
}
```

`else if`, nested `if`s, `guard`, `if let`, `if` as a value, `?:`, `+=`, `append`, and markup in a local
(`var panel: LynNode = <p>...</p>`) work. `Page.title()`, `Page.head()` and `Page.redirect()` follow the same paths.

### Branches for some visitors only

The server decides a condition that reads no state. The browser gets the answer, and the page has nothing that only the
other branch reads:

```swift
func Salaries(isAdmin: Bool) -> LynNode {
    var open = state(false)
    if !isAdmin {
        return (<p onClick={() => open.toggle()}>{open ? "Ask your manager for access." : "Not for you"}</p>)
    }
    let rows = salaries()
    if open { return (<ul>{rows.map { r in <li>{r.name}: {r.salary}</li> }}</ul>) }
    return (<button onClick={() => open = true}>Show salaries</button>)
}
```

A visitor who isn't an admin gets no `rows`. The same goes for `{isAdmin && open ? secret : "no"}` in markup, for values
assigned in branches, for conditions held in a local in one step or several, for attributes, titles and event handlers,
and for state that only the other branch reads. Put the decision in a `let` when it can fail or calls a function of yours:
`let admin = try isAdmin(user)`. The compiler asks for that where it matters.

A condition on state that is written twice counts as one: after `if open && !isAdmin { return ... }`, what `if open`
guards isn't in the page of a visitor who isn't an admin. Conditions that only mean the same (`n > 0` and `n != 0`) don't.

**What the page still gets:**

- The code of every branch and every event handler, with the text written in it. Data belongs in values, not in literals.
- Of a value with fields (a struct, a dictionary, a `LynValue`), the fields that browser code reads, by name: where
  `user.name` is read, every row's `name` is sent, and never its `passwordHash`. All of it is sent when the code uses it as a
  whole: passes it to a server function, compares it, reads a key that isn't written out (`row[key]`), or puts it in a
  `context()`. In a list, every row is sent, also those a `filter` leaves out.
- The props of a component that the browser renders (next section): the fields its code reads, whatever it decides itself.
- The value of a `context()` that a component on the page uses.
- What a function answers the browser (an event handler's call, a `live()` that asks again) is all of what it returns.

### What can't be followed

Each of these is an error at its line, when the browser needs the value:

- A local changed in a loop, a `switch` or a `do`, or by a method that changes it. Give it its value with `=`.
- A function of yours called where state decides (`if open { x = load() }`), or after a `return` that depends on state. Call
  it above. A function written inside the component runs in the browser, if it only uses what is listed below.
- A `return` inside a loop or a `switch`, in a component with state. Use `if`/`else` or `?:`.
- `state()`, `context()`, `live()` and `call()` after a `return` that depends on state.

## Components in markup that state changes

`{open ? <Panel item={item} /> : nil}` renders `Panel` in the browser, with state of its own. Its code comes along, so it
can't call server functions while it renders, use `live()` or `call()`, or set the page's head: pass it values. `children`
can't be rendered again there either: keep them in the page and hide them with `hidden={!open}`.
Event handlers go on elements, not on components. To share state, use `context()`.

## Swift in the browser

Types matter: `7 / 2` is 3 for Ints, and a Double shows as `5.0`. So the compiler has to know them: from literals, from
annotations, from what your functions return, and from the stored properties of your structs (which are `Codable`). Where
it doesn't, it asks: `let rate: Double = ...`.

- **Values**: Int, Double, String, Bool, Optional, arrays, dictionaries with String keys, your `Codable` structs, `LynValue`.
- **Operators**: arithmetic, comparisons, `&&`, `||`, `!`, `??`, `?:`, ranges, string interpolation.
- **Strings**: `count`, `isEmpty`, `uppercased`, `lowercased`, `hasPrefix`, `hasSuffix`, `contains`, `prefix`, `suffix`,
  `dropFirst`, `dropLast`, `split(separator:)`, `components(separatedBy:)`, `replacingOccurrences`, `trimmingCharacters`.
- **Arrays**: `count`, `isEmpty`, `first`, `last`, `map`, `compactMap`, `flatMap`, `filter`, `reduce`, `sorted`, `reversed`, `contains`,
  `first(where:)`, `firstIndex`, `allSatisfy`, `joined`, `enumerated().map`, `prefix`, `suffix`, `min`, `max`.
- **Functions**: `max`, `min`, `abs`, `floor`, `ceil`, `round`, `pow`, `sqrt`, `clamp`, `sum`, `formatNumber`, `String(format:)`,
  `Int()`, `Double()`, `String()`, `encodeURIComponent`, `isAllowed`, `zIndex`.
- **Event handlers** also have `let`/`var`, `if`, `guard`, `for ... in`, `do`/`catch`, `append`, `insert`, `remove`, `toggle`, assignments to
  elements and fields, `navigate()`, `print()`, and calls to server functions, which wait by themselves.

Anything else is an error, not a guess. Integers in the browser go to 2^53: past that, an operation stops with an error in
the console, and the server refuses to send the number (send it as a String).

`live()` shows its function's rows and follows the tables it reads. Register the channel in your bootstrap:
`Live.channel("notes") { user, _ in user != nil }`.
