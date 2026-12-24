# UI Components

`lyns ui:add <Name>` copies a component into your app. The file is yours from then on: change it as you like.

```bash
lyns ui:list
#   DataTable — Rows with a search box, columns to sort by and pages, in the browser.
#   Pagination — Links to the pages of a list, without JavaScript.
#   VirtualList — A long list that scrolls, with a search box: only the lines in view are in the page.
lyns ui:add Pagination
# Installed Pagination to /Users/ann/hello/ui/components/Pagination.lyns
```

`--force` overwrites the file if it is there.

| | |
| --- | --- |
| `<DataTable rows={try db("users").get()} columns={["name", "email"]} title="Users" perPage={15} />` | The page gets the columns that you name, and all rows: for some hundred, not thousands |
| `<Pagination page={page} last={12} url="/users?page=" />` | The number comes at the end of `url` |
| `<VirtualList lines={names} rowHeight={32} height={480} />` | Takes Strings, and sends all of them |

They have class names, `lyn-table`, `lyn-pages` and `lyn-list`, and no styles. Below are smaller ones to start your own from.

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
lyns make:crud Post --fields=title:string,price:float
# Created /Users/ann/hello/ui/pages/PostManager.lyns
# Created /Users/ann/hello/database/migrations/2026_12_24_231527_create_posts_table.sql
# Next:
#   lyns migrate
#   lyns serve
# Then open http://127.0.0.1:8080/posts
# Whoever is signed in can open it and change the rows. Sign up at http://127.0.0.1:8080/register, or sign in at http://127.0.0.1:8080/login.
```

The page `/posts` lists the rows of the table `posts`, 20 at a time, with a search, a form to add and change them, and a button to delete one. A table that isn't there gets a
[migration](database.md#migrations) with the fields that you name. Of one that is there the page takes the columns and the checks, without `--fields`. It needs a column `id`.

- **The functions and the page have `@Auth`**: whoever is signed in can use them, and others are sent to `/login`. For fewer people, put `@Permission("posts.edit")` in its place. `--public` leaves the guard out.
- **The page over the table `users` has `@Auth("admin")`**: only admins can open it, unless you add `--public`. In an app of `lyns new` that is who has `admin` in the column `role`; `app/bootstrap.swift` says so with
  `Auth.defineGate("admin")`. To make an account an admin, run this in Studio, under Database, with "Allow write queries": `UPDATE users SET role = 'admin' WHERE email = 'you@example.com'`.
- An app without a page `/login` (`--minimal`, `--api`) has no way in: make one as in [Signing in](auth-and-middleware.md#signing-in), or use `--public`.
- `--virtual` makes one list that scrolls, with only the rows in view in the page, instead of pages of 20.
- A table that is there is used as it is, whatever its name: `make:crud Person` uses `person`. Its `id` may be text.
- Columns that hold secrets or rights by their names are left out of the list, the form and what the page saves: `password`, `secret`, `token`, `hash`, `salt` or `otp` in the name, and `role`, `roles`, `is_admin`, `is_staff`, `is_superuser`,
  `admin` and `permissions`. The file says which, and which of them can't be empty: a new row needs a value for those from your code. `created_at` and `updated_at` are filled in.
- `--fields=title,price:float,in_stock:bool,notes:text:nullable` names the columns yourself. The types are `string`, `text`, `int`, `float`, `decimal`, `bool`, `date`, `datetime`, `email` and `varchar(40)`, each with `:nullable` too. They are taken as they are, `role` too: then let only those in who may give rights.

The file is yours: change it as you like. `--force` writes it again.

`lyns make:component Card` makes an empty component in `ui/components/`, and `lyns make:component Counter --island` one with state.

## Sharing a component

`ui:export` puts a `.lyns` file into a bundle, a JSON file with its name, version and source. `ui:install` puts it into another app:

```bash
lyns ui:export ui/components/pager.lyns --version 1.2.0 --out=pager.lyn-ui.json
# Exported bundle to pager.lyn-ui.json
cd ../other-app
lyns ui:install ../hello/pager.lyn-ui.json
# Installed bundle to /Users/ann/other-app/ui/components/Pager.lyns
```

Only install bundles you have read: their code runs on your server. A bundle has one file. If it uses types or functions of other files, add those too.
