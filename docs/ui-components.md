# UI Components

`lyns ui:add <Name>` copies a component into your app. The file is yours from then on: change it as you like.

```bash
lyns ui:list
#   DataTable — Reactive searchable, sortable, multi-select, paginated data table in pure .lyns.
#   Pagination — Zero-JS SPA-ready pagination navigation bar with windowing and aria-current.
#   VirtualList — 60fps windowed virtual scroller for 10,000+ rows with live filtering.
#   CrudPanel — Self-contained reactive CRUD table with search, inline form validation, and pagination.
lyns ui:add Pagination
# Installed Pagination to /Users/ann/hello/ui/components/Pagination.lyns
```

`--force` overwrites the file if it is there.

**In 0.1.0 these four are only frames**, whatever the list says: `DataTable`, `VirtualList` and `CrudPanel` have the search box and the buttons with their state, but take and show no
rows. `Pagination` shows "Page 1 of 5" and one link. Fill them in, or start from the ones below, which work as they are.

## Pages of a list

```swift
// ui/components/pager.lyns
func Pager(page: Int, last: Int, url: String) -> LynNode {
    let page = clamp(page, 1, max(1, last))         // it may come from the URL
    let from = max(1, page - 2)
    let to = min(last, page + 2)
    return (
        <nav aria-label="Pages">
            {page > 1 ? <a href={"\(url)?page=\(page - 1)"} rel="prev">Back</a> : nil}
            {from <= to ? Array(from...to).map { n in
                <a href={"\(url)?page=\(n)"} aria-current={n == page ? "page" : nil}>{n}</a>
            } : []}
            {page < last ? <a href={"\(url)?page=\(page + 1)"} rel="next">Next</a> : nil}
        </nav>
    )
}
```

```swift
// ui/pages/customers.lyns
struct Customer: Codable {
    let id: Int
    let name: String
    let city: String
}

func Customers(page: Int = 1) throws -> LynNode {
    let found = try db("customers").orderBy("name").paginate(page: page, perPage: 20)
    let rows = try LynJson.decode(found["data"] ?? [], as: [Customer].self)
    return (
        <main>
            <ul>{rows.map { c in <li>{c.name}, {c.city}</li> }}</ul>
            <Pager page={page} last={found["lastPage"]?.intValue ?? 1} url="/customers" />
        </main>
    )
}
```

The page has no JavaScript of its own: the links load the next page in place.

## A table to search and sort

For lists of up to some hundred rows, that the browser gets at once:

```swift
// ui/components/customer-table.lyns
func CustomerTable(rows: [Customer]) -> LynNode {
    var search = state("")
    var sort = state("name")
    var up = state(true)

    let found = rows.filter { search.isEmpty || ($0.name + " " + $0.city).lowercased().contains(search.lowercased()) }
    let sorted = found.sorted { a, b in sort == "name" ? (up ? a.name < b.name : b.name < a.name) : (up ? a.city < b.city : b.city < a.city) }

    func by(_ column: String) {
        up = sort == column ? !up : true
        sort = column
    }

    return (
        <section>
            <input type="search" value={search} placeholder="Search" onInput={(e) => search = e.target.value} />
            <table>
                <thead>
                    <tr>
                        <th><button onClick={() => by("name")}>Name {sort == "name" ? (up ? "↑" : "↓") : ""}</button></th>
                        <th><button onClick={() => by("city")}>City {sort == "city" ? (up ? "↑" : "↓") : ""}</button></th>
                    </tr>
                </thead>
                <tbody>{sorted.map { c in <tr key={c.id}><td>{c.name}</td><td>{c.city}</td></tr> }}</tbody>
            </table>
            <p>{sorted.count} of {rows.count}</p>
        </section>
    )
}
```

Use it as `<CustomerTable rows={rows} />`. The page gets the fields that the code reads: `id`, `name` and `city`.

## A page over a table

```bash
lyns make:crud Post
# Generated CRUD page: /Users/ann/hello/ui/pages/PostManager.lyns
```

The file has functions to list, save and delete rows of the table `posts`, and a page `/posts` with a form that adds one. In 0.1.0 the page doesn't show the rows yet, and the functions are
open to everyone unless you pass `--auth`. The table must exist, with a column `name`. `--force` overwrites the file.

`lyns make Card` makes an empty component in `ui/components/`, and `lyns make Counter --island` one with state.

## Sharing a component

`ui:export` puts a `.lyns` file into a bundle, a JSON file with its name, version and source. `ui:install` puts it into another app:

```bash
lyns ui:export ui/components/pager.lyns --version 1.2.0 --out=./pager.lyn-ui.json
# Exported bundle to ./pager.lyn-ui.json
cd ../other-app
lyns ui:install ../hello/pager.lyn-ui.json
# Installed bundle to /Users/ann/other-app/ui/components/Pager.lyns
```

Only install bundles you have read: their code runs on your server. A bundle has one file. If it uses types or functions of other files, add those too.
