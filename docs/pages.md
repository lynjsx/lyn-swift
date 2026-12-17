# Pages, Layouts and Navigation

A file in `ui/pages` is a page. Its place and name give the URL:

```swift
// ui/pages/about.lyns
func About() -> LynNode {
    Page.title("About us")
    return (<main><h1>About us</h1></main>)
}
```

| File | URL |
| --- | --- |
| `ui/pages/index.lyns` | `/` |
| `ui/pages/about.lyns` | `/about` |
| `ui/pages/blog/index.lyns` | `/blog` |
| `ui/pages/blog/[slug].lyns` | `/blog/{slug}` (any one segment) |
| `ui/pages/OrderHistory.lyns` | `/order-history` |
| `ui/pages/order_history.lyns` | `/order_history` |
| `ui/pages/docs/[...path].lyns` | everything below `/docs`, such as `/docs/a/b` |
| `ui/pages/layout.lyns` | the [layout](#layouts) of the folder |
| `ui/pages/not_found.lyns` (or `NotFound.lyns`) | the [404 page](#not-found) |

URLs are matched exactly, so `/About` is a 404. `/about/` and `//about` redirect to `/about` (308).

Component names are shared by the whole app, so only one file can have an `Index`. Give the others a name of their own, such as `BlogIndex`.
When a file has several components, the page is the one named like the file, or else the **last one**. `lyns list` shows what each URL leads
to:

```text
Pages (3):
  GET / -> Index
  GET /about -> About
  GET /blog/{slug} -> BlogPost
Endpoints (1):
  POST /api/orders -> createOrder @Auth
Functions that browser code calls (1):
  addToCart
```

## Choosing the URL yourself

`@Route` on a component sets its URL, in any folder under `ui/`. A file can have several:

```swift
// ui/pages/products.lyns
@Route("/products/{sku}")
func Product(sku: String, tab: String = "info") -> LynNode {
    return (<main><h1>{sku}</h1><p>Tab: {tab}</p></main>)
}

@Route("/orders/{id}")
func Order(id: Int) -> LynNode {
    return (<p>Order {id}</p>)
}

@Route("/files/{...path}")
func Files(path: String) -> LynNode {
    return (<p>{path}</p>)
}
```

`{name}` matches one segment, `{...name}` the rest of the path. Fixed URLs win over ones with parameters. A page answers `GET` and `HEAD`;
for other methods write an [endpoint](endpoints.md).

In a file of `ui/pages` with a `@Route`, a component named like the file is still a page at the file's URL too.

## Parameters

Segments and the query string fill the component's parameters by name. `/products/mug?tab=price` calls `Product` with `sku: "mug"` and
`tab: "price"`.

| Parameter | When it doesn't fit |
| --- | --- |
| `id: Int` from a segment | `/orders/x` is a 404 |
| `page: Int = 1` from the query | `?page=x` is a 400 |
| `q: String? = nil`, `page: Int = 1` | Missing: the default |
| `q: String`, not in the path | Missing: a 400, `Missing 'q'` |

`Int`, `Double`, `Bool` (`1`, `true`, `on`, `yes` and their opposites) and `String` work.

**Every parameter of a page can be set from the URL**, also one you meant for yourself. `func Report(isAdmin: Bool = false)` is an admin's
page for anyone who adds `?isAdmin=true`. Ask [`Auth`](auth-and-middleware.md) inside the page instead.

## Title, head and status

| Call | Effect |
| --- | --- |
| `Page.title("Orders")` | The title. Without it, the component's name |
| `Page.meta("description", "…")` | A `<meta>` tag. Names such as `og:title` become `property=` |
| `Page.head("<link rel=\"stylesheet\" href=\"/app.css\">")` | HTML for the `<head>`, as it is. The same text is added once |
| `Page.status(410)` | The status |
| `try Page.redirect("/login")` | Stops, and sends the visitor there (302; `status: 301` for another) |
| `try Page.notFound()` | Stops, and shows the [404 page](#not-found) |
| `Page.path()` | The path of the request. In the browser it follows navigation |
| `Page.url("Product", props: ["sku": "mug", "tab": "price"])` | The URL of a page: `/products/mug?tab=price`. `/` when there is no such page |

A component that calls one with `try` is declared with `throws`:

```swift
// ui/pages/blog/[slug].lyns
func BlogPost(slug: String) throws -> LynNode {
    if slug == "old-name" { try Page.redirect("/blog/new-name", status: 301) }
    guard ["new-name", "hello"].contains(slug) else { try Page.notFound() }
    Page.title("\(slug) · Blog")
    Page.meta("og:title", slug)
    return (<article><h1>{slug}</h1></article>)
}
```

`Page.redirect` refuses other sites, with `Refused cross-origin redirect to 'https://…' (pass external: true to allow)`, so a URL from the
query string can't send visitors away. Pass `external: true` for an address of your own.

A title that reads state follows it: `Page.title("(\(unread)) Inbox")`. `Page.meta`, `Page.status` and `Page.notFound` can't.

## Layouts

`layout.lyns` wraps the pages of its folder and of the folders in it. It takes the page as `children`:

```swift
// ui/pages/layout.lyns
func Layout(children: LynNode) -> LynNode {
    Page.head("<link rel=\"stylesheet\" href=\"/app.css\">")
    return (
        <div class="shell">
            <nav><a href="/">Home</a> <a href="/about">About</a></nav>
            <main>{children}</main>
        </div>
    )
}
```

Layouts nest: a page in `ui/pages/staff/` gets `ui/pages/staff/layout.lyns` inside `ui/pages/layout.lyns`. The page's title wins over a
layout's. A layout may have state of its own, such as an open menu, and keeps it while the visitor moves between its pages.

[Guards](auth-and-middleware.md#guards) on a layout hold for all its pages:

```swift
// ui/pages/staff/layout.lyns
@Auth
func StaffLayout(children: LynNode) -> LynNode {
    return (<div class="staff">{children}</div>)
}
```

Pages with `@Route` outside `ui/pages` get the layout of `ui/pages` only.

## Not found

```swift
// ui/pages/not_found.lyns
func NotFound() -> LynNode {
    Page.title("Not found")
    return (<main><h1>Nothing at {Page.path()}</h1><a href="/">Home</a></main>)
}
```

It is shown with status 404, in the layout of `ui/pages`, for URLs without a page and after `Page.notFound()`. Without such a file the answer
is the text `404 Not Found`.

## Errors

An error in a page is a 500. In development the page shows the error, the request and its SQL. In production it says
`Internal Server Error`. `throw RpcError("Gone", status: 410)` answers with that status and text.

## Static files

Files in `public/` are served from the root: `public/app.css` is `/app.css`. They come before pages and endpoints. Names that start with a dot
are hidden, except `.well-known/`.

Browsers may keep a file for 5 minutes (`Cache-Control: public, max-age=300`). Put a version in the URL, such as `/app.css?v=3`, so that visitors get
a new file at once.

## Navigation

A click on a link to another page of the app doesn't load a new document: the browser fetches the page and swaps what is inside the layout
that both pages share. The layout's state, and [`context()`](context.md), stay. Back, forward, scrolling and the title work as usual.

A link loads normally when it goes to another site, or has `target`, `download`, `data-reload` or `rel="external"`.

In a handler:

```swift
// ui/components/goto.lyns
func create() throws -> Int { 7 }

func CreateButton() -> LynNode {
    return (<button onClick={() => { let id = try create(); navigate("/orders/\(id)") }}>New order</button>)
}
```

| `navigate("/orders", …)` | |
| --- | --- |
| `replace: true` | The back button doesn't come back to this page |
| `shallow: true` | Only the URL changes, and the page stays as it is: for filters and tabs that a link should keep. [Snippets](snippets.md#tabs-that-stay-in-the-url) has an example |
| `title: "Orders"` | With `shallow`: the title |
| `reload: true` | Loads the page anew, as after signing in: state and `context()` start again |

After a swap the browser sends the event `lyn:navigated` on `document`, for scripts of your own such as analytics.

To load every page normally, put `"navigation": "mpa"` in `lyn.json`. Then a page without interactive components has no JavaScript at all in production.
