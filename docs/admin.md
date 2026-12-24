# Admin Console

The admin console is a place for an app's own admin functions at `/_lyn/admin`: lists, forms, CSV imports and actions, and the management of roles and **Permission Objects**. It works in
production too.

While developing it is there. For production, turn it on with the option `--admin` of a built app, or in the bootstrap file, where you can say who gets in:

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    try Schema.create("orders", ifNotExists: true) { t in
        t.id()
        t.string("item")
        t.integer("total")
    }
    try Permissions.createRole(name: "Admin", permissions: ["*"])
    try app.enableAdmin(AdminPanelConfig(ability: "admin.access"))
    registerOrders()
}
```

The console is called after the `name` in `lyn.json`, "Shop Admin", unless you give a `title:`. With an `ability`, users need it to get in. The role `Admin` gives it to those with `admin` in their column `role`, and to whoever signs in with the password from the environment.

## Items

An item is a function with a title, a group and a type, which says how its result is shown. Register it in code that the bootstrap file calls:

```swift
// app/OrdersAdmin.swift
import LynSwift

func registerOrders() {
    Admin.group("Orders", icon: "table", order: 1, description: "What was sold")

    Admin.register(
        "orders.list", group: "Orders", type: .table, title: "Orders", order: 1,
        params: [RpcParamSpec("q", type: .string, optional: true, defaultValue: "")],
        fields: [AdminFieldSpec(name: "q", label: "Item", placeholder: "Tea")]
    ) { args, _ in
        let q = args["q"]?.stringValue ?? ""
        return .array(try db("orders").where("item", "LIKE", "%\(q)%").orderBy("id", "DESC").limit(200).get().map { .object($0) })
    }

    Admin.register("orders.totals", group: "Orders", type: .stats, title: "Totals", order: 2) { _, _ in
        ["orders": .int(Int64(try db("orders").count()))]
    }

    Admin.register(
        "orders.add", group: "Orders", type: .form, title: "Add an order", order: 3, submitLabel: "Save",
        params: [RpcParamSpec("item", type: .string), RpcParamSpec("total", type: .int)]
    ) { args, _ in
        let clean = try validate(args, ["item": "required|max:80", "total": "required|integer|min:0"])
        let id = try db("orders").insert(["item": clean["item"]!, "total": clean["total"]!])
        return .string("Order \(id)")
    }

    Admin.register(
        "orders.import", group: "Orders", type: .import, title: "Import orders", order: 4, columns: ["item", "total"],
        params: [RpcParamSpec("csv", type: .string)]
    ) { args, _ in
        let rows = Csv.parse(args["csv"]?.stringValue ?? "").rows
        try Db.transaction {
            for r in rows { try db("orders").insert(["item": .string(r["item"] ?? ""), "total": .int(Int64(r["total"] ?? "") ?? 0)]) }
        }
        return ["imported": .int(Int64(rows.count))]
    }

    Admin.register(
        "orders.purge", group: "Orders", type: .action, title: "Delete all", order: 5, ability: "orders.purge",
        confirm: "Really delete every order?", danger: true
    ) { _, _ in
        .string("\(try db("orders").delete()) deleted")
    }
}
```

The handler gets the arguments and the request, and returns a `LynValue`. Numbers may arrive as text: check them with `validate`, as above. An error shows in the console, an `RpcError` and a failed
`validate` with their messages.

| Argument | Default | Meaning |
| --- | --- | --- |
| (the first) | | The item's id |
| `group` | `"General"` | Group in the console |
| `type` | `.action` | See [Types](#types) |
| `title` | The id | |
| `description`, `icon` | none | |
| `order` | `100` | Lower first |
| `ability` | none | An ability or permission the user needs for this item, besides the one for the console |
| `params` | none | The inputs: name, type (`.string`, `.int`, `.double`, `.bool`), `optional:`, `defaultValue:` |
| `fields` | none | More about an input: `label`, `input` (`"textarea"`, `"email"`, `"date"` and the like), `options`, `placeholder`, `help`, `required`, `min`, `max`, `step`, `rows` |
| `columns` | none | For an import: the columns of the template |
| `confirm` | none | A question to answer before it runs |
| `danger` | `false` | Shown in red |
| `submitLabel` | `"Run Action"`, `"Submit"`, … | Text of the button |
| `autoLoad` | For lists and figures without required inputs | Run it when the group opens |
| `attributes` | none | More guards, such as `HandlerAttributes(rateLimits: [RateLimitSpec(max: 5)])` |

### Types

| `type` | Return |
| --- | --- |
| `.table`, `.log` | An array of objects. Shown with a filter and an export to CSV |
| `.stats`, `.detail` | An object |
| `.chart` | An array of `["label": "Tea", "value": 12]` |
| `.form` | Anything. The parameters are the inputs |
| `.import` | Anything. A parameter named `csv` gets the text of the file or of what was pasted. `Csv.parse(text)` gives `headers` and `rows`, dictionaries by column name, in small letters, with every value as text |
| `.action` | Anything |
| `.custom` | Anything, shown as JSON |

### With @Admin

A function of a `.lyns` file can say itself that it belongs to the console:

```swift
// ui/api/admin.lyns
@Admin(group: "Orders", type: .table, title: "Biggest orders", order: 6)
func biggestOrders() throws -> [[String: LynValue]] {
    try db("orders").orderBy("total", "DESC").limit(10).get()
}
```

`@Admin` takes `group`, `type`, `title`, `description`, `icon`, `order`, `groupOrder` (of the group), `ability`, `columns`, `confirm`, `danger`, `submitLabel`, `autoLoad` and `hidden`, with the meanings above. The function's parameters are the
inputs. Nobody else can call it: for others it is a function that doesn't exist. Give it a guard of its own (`@Auth`, `@Permission`) if a page calls it too.

### Endpoints that are found by their name

The console also lists endpoints whose URL starts with `/api/admin/` or `/admin/` or whose name starts with `admin_`, grouped by the next part of the URL. Their type is guessed from the name and the method.

**These are ordinary endpoints, open to everyone.** Put `@Auth("admin.access")` or `@Permission` on them. `AdminPanelConfig(autoDiscover: false)` leaves them out of the console; it doesn't close them.

## Who gets in

| Setting in `AdminPanelConfig` | Who gets in |
| --- | --- |
| `guard: { request in … }` | Whoever your function accepts. Nothing else is asked |
| `ability: "admin.access"` | Users signed in to your app, or at the console, who have that [ability](auth-and-middleware.md#gates) |
| `authenticate: { name, password, request in … }` | Whoever signs in with a name and password that your function accepts. It returns the user, or `nil` |
| `LYN_ADMIN_PASSWORD` or `LYN_ADMIN_PASSWORD_HASH` in the environment | Whoever signs in with it |
| None of these | Accounts of your table `users` whose `role` is `admin`, `super`, `superadmin`, `super_admin` or `owner`. Not in production |

In production the app doesn't start with the console on and none of the first four:
`AdminPanel refuses to boot in production without guard, ability, authenticate, or LYN_ADMIN_PASSWORD[_HASH]`.

Other settings: `title`, `prefix: "/back-office"`, `builtInLogin: false` (no sign-in page), and `allowedHosts`, or `LYN_ADMIN_HOSTS`, for the host names it answers to.

Who signs in at the console is signed in there only: in your app `Auth.user()` stays who it was. A user of your app who has the `ability` needs no second sign-in.

Abilities, of the console and of items, are asked of everyone, also of those who sign in with `LYN_ADMIN_PASSWORD`: without the role `Admin` above they see
`Signed-in account lacks the required 'admin.access' permission.`. Someone who is in may use every item without an `ability`. Roles are [another matter](#who-may-change-roles).

### Signing in

With a password from the environment, the name is `LYN_ADMIN_USER`, or `admin`. Better than the password itself is its hash, which `Auth.hash("…")` makes, in `LYN_ADMIN_PASSWORD_HASH`. Put it in single quotes in `.env`:
it contains `$`. More than 10 attempts a minute from one address get 429, and so do more than 20 in five minutes at one account. An address that signed in to the account before isn't held up by the others.

Who signed in stays signed in until the password changes, or the account is gone or no admin any more: the next click then asks again.
When the table with the accounts can't be read, nobody comes in, also not at this computer: the pages answer 403 and the API 503, and the server's log says why. Who was signed in still is once it is back. A password from the
environment, a `guard` and an `authenticate` need no table, so they go on.

While developing, on this machine:

- Without the table `users` and without a password, `lyns serve` opens the console without asking.
- With the table it asks who you are, and the sign-in page has a button for each admin in it. `requireLogin: false` opens the console without that, also while there is no admin yet.
- The buttons are gone once there is a password, an `ability`, a `guard` or an `authenticate`: then those say who gets in.

Both are for a browser on this computer only, by the [same rule as Studio](studio.md#who-can-open-it), and never in production. `requireLogin: false` in production needs a `guard` or an `ability`: with only a password or
`authenticate` nobody would be asked for it, so the console answers everyone with 403. **Run every copy of the app that others can reach, a test site too, with [production mode](building-and-deploying.md#production-mode).**

## Permission Objects

A Permission Object is a permission key the app knows, with a label and a category. Access Control in the console lists them. They come from:

| Source | Example |
| --- | --- |
| Markup | `<button permission="orders.delete">` |
| Guards | `@Permission("orders.view")` |
| Checks in `.lyns` files | `isAllowed("orders.edit")` |
| Code | `Permissions.define("orders.refund", label: "Refund", category: "Orders")` |
| The console | "Permission Objects", for keys that you check in code |

`@Permission("orders.view", label: "See orders", group: "Orders", description: "…")` says how the console shows the key. Without that it makes a label from it.

| In Access Control | |
| --- | --- |
| Roles & Permissions | A role holds permissions, `orders.*` and `*` included |
| User Groups | A group holds users and roles |
| Permission Objects | All keys and where they are used |
| Access Inspector | What one user may do, and through which role or group |

Roles, groups and who is in them are in tables of the default database, whose names start with `lyn_`. A user also has the role whose slug is their column `role`. The same in code is in
[Permissions](auth-and-middleware.md#permissions).

### Who may change roles

Getting into the console isn't enough for Access Control, or a support account could give itself every permission.

| | May |
| --- | --- |
| An admin: `role` is `admin`, `super`, `superadmin`, `super_admin` or `owner`, or the user holds `*` | Change everything |
| Whoever the console's `guard` let in without a user, or `authenticate` returned without a role | Change everything |
| Somebody with the permission `admin.rbac` | Change roles and groups, but only give, take away and edit what they hold themselves |
| Others | Nothing. The tab isn't there, and the API answers 403 |

What the keys allow is up to your code: `isAllowed("orders.delete")`, `@Permission("orders.delete")`.

## The API

What the console's page does, a script can do. Every call needs the header `X-Lyn-Admin: 1` and must come from the same site.

```bash
A=http://127.0.0.1:8080/_lyn/admin/api
curl -c jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' -d '{"username":"admin","password":"…"}' $A/login
# {"ok":true,"user":{"id":"env-admin","name":"admin","email":"admin","role":"admin"}}

curl -b jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' -d '{"id":"orders.add","args":{"item":"Mug","total":9}}' $A/invoke
# {"durationMs":0.31,"ok":true,"result":"Order 2"}

curl -b jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' -d '{"id":"biggestOrders","args":{}}' $A/invoke
# {"durationMs":0.12,"ok":true,"result":[{"id":2,"item":"Mug","total":9}]}
```

| Call | Does |
| --- | --- |
| `POST login`, `POST logout` | |
| `GET schema` | Groups and items with their parameters |
| `GET docs` | The guides that the console shows |
| `POST invoke` | Runs an item: `{"id": …, "args": {…}}` |
| `GET rbac` | Permission Objects, roles, groups and users |
| `POST rbac/permissions` | `{"key": "orders.view", "label": "See orders", "category": "Orders"}` |
| `POST rbac/roles` | `{"name": "Clerk", "permissions": ["orders.*"]}`. With `"id"` it changes that role |
| `POST rbac/groups` | `{"name": "Sales", "roleIds": [1], "memberIds": ["7"]}`. With `"id"` it changes that group. Roles and accounts that don't exist: 422 |
| `DELETE rbac/permissions`, `rbac/roles`, `rbac/groups` | `{"key": …}` or `{"id": …}` |
| `GET rbac/inspect?userId=7&check=orders.view` | The roles and permissions of a user |

Errors look like `{"error":"Forbidden"}`, with 401 for nobody signed in, 403 for not allowed, 422 for failed validation, and 503 while the accounts can't be read.
