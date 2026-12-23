# Auth, Permissions and Middleware

## Signing in

The table `users` needs the columns `id`, `email` and `password`, as `lyns new` makes it. `Auth.hash` makes the password's hash, and `Auth.attempt`
checks one and signs in:

```swift
// ui/pages/login.lyns
@RateLimit(max: 10, decaySeconds: 60)
func signIn(email: String, password: String) throws -> String {
    guard let user = Auth.attempt(identifier: email, password: password) else {
        throw RpcError("Wrong email or password", status: 401)
    }
    return user["name"]?.stringValue ?? ""
}

func Login() throws -> LynNode {
    if Auth.check() { try Page.redirect("/account") }
    var email = state("")
    var password = state("")
    var message = state("")

    return (
        <form onSubmit={(e) => {
            e.preventDefault()
            do { try signIn(email: email, password: password); window.location.assign("/account") }
            catch { message = error.localizedDescription }
        }}>
            <input type="email" value={email} onInput={(e) => email = e.target.value} />
            <input type="password" value={password} onInput={(e) => password = e.target.value} />
            <button>Sign in</button>
            <p class="error">{message}</p>
        </form>
    )
}
```

```swift
// ui/pages/account.lyns
func signOut() { Auth.logout() }

@Auth
func Account() -> LynNode {
    let name = Auth.user()?["name"]?.stringValue ?? ""
    return (
        <main>
            <p>Hello, {name}</p>
            <button onClick={() => { signOut(); window.location.assign("/login") }}>Sign out</button>
        </main>
    )
}
```

```swift
// ui/pages/register.lyns
@RateLimit(max: 5, decaySeconds: 60)
func signUp(name: String, email: String, password: String) throws {
    let clean = try validate(
        ["name": .string(name), "email": .string(email), "password": .string(password)],
        ["name": "required|max:80", "email": "required|email|unique:users", "password": "required|min:10|max:200"]
    )
    let id = try db("users").insert(["name": clean["name"]!, "email": clean["email"]!, "password": .string(Auth.hash(password))])
    Auth.login(["id": .int(Int64(id)), "name": .string(name), "email": .string(email)])
}

func Register() -> LynNode {
    var name = state("")
    var email = state("")
    var password = state("")
    var message = state("")

    return (
        <form onSubmit={(e) => {
            e.preventDefault()
            do { try signUp(name: name, email: email, password: password); window.location.assign("/account") }
            catch { message = error.localizedDescription }
        }}>
            <input placeholder="Name" value={name} onInput={(e) => name = e.target.value} />
            <input type="email" value={email} onInput={(e) => email = e.target.value} />
            <input type="password" value={password} onInput={(e) => password = e.target.value} />
            <button>Sign up</button>
            <p class="error">{message}</p>
        </form>
    )
}
```

After signing in or out, load the next page with `window.location.assign`, so that nothing of the old page stays.

| Call | Meaning |
| --- | --- |
| `Auth.attempt(identifier:, password:)` | Finds the user by email (or by a column `username`), checks the password, signs in. `nil` if it fails, after the same time for an unknown user |
| `Auth.login(user)` | Signs in a user you found yourself, a dictionary with at least `id` |
| `Auth.logout()` | Ends the session |
| `Auth.user()`, `Auth.id()`, `Auth.check()` | The signed-in user without the password, their id as a String, whether there is one |
| `Auth.hash(password)`, `Auth.verify(password, against: hash)` | PBKDF2-SHA256, 600,000 rounds. An old hash is replaced at the next sign-in |

`Auth.user()` is the copy made when the user signed in. A changed name or role shows after the next sign-in. Read the row where it matters.

Other names go into the bootstrap file: `Auth.configure(table: "members", passwordColumn: "pass", identifierColumn: "login", loginRedirect: "/login")`.

## Guards

A guard is an attribute on a function. Those that don't let a visitor through answer before the function runs:

```swift
// ui/pages/reports.lyns
func myReports() -> [String] { ["May", "June"] }

@Permission("reports.delete")
func deleteReport(name: String) { print("Deleted \(name)") }

@Auth("reports.view")
func Reports() -> LynNode {
    var names: [String] = state(myReports())
    return (
        <ul>{names.map { n in
            <li>{n} <button permission="reports.delete" onClick={() => { deleteReport(name: n); names.removeAll { $0 == n } }}>Delete</button></li>
        }}</ul>
    )
}
```

| Guard | Lets through |
| --- | --- |
| `@Auth` | Signed-in users |
| `@Auth("ability")` | Users who can do that: a [gate](#gates), or else a permission |
| `@Permission("key")` | Users with that [permission](#permissions) |
| `@RateLimit(max: 60, decaySeconds: 60)` | So many calls in that time from one address, or from one network (/64) of IPv6 |
| `@Middleware("Name")` | What [your middleware](#middleware) lets through |

Several can stand together; they run in this order: rate limit, `@Auth`, `@Permission`, `@Middleware`.

| On | Who isn't let through gets |
| --- | --- |
| A page, or the layout around it | `@Auth` and `@Permission` without a user: a redirect to `/login`. Otherwise 403 |
| An endpoint | 401 or 403 as JSON |
| A function that a handler, `live()` or `call()` calls | An error, 401 or 403. Its message is `Unauthenticated` or `Missing permission 'reports.delete'` |
| Any other component | Nothing: the component is left out, with what stands inside its tag and the data for it. Only `@Auth` and `@Permission` work there |

Too many calls answer 429. Pages and endpoints say in `Retry-After` how many seconds to wait.

**A guard stops what comes from outside, not your own calls.** `Reports` above runs `myReports()` on the server, and no guard is asked: the page has its
own. A guard that would never run is an error:

```text
ui/pages/pay.lyns:3:1: @Auth guards calls from the browser, and no event handler or live() calls pay(): the server's own code does, which no guard stops. Guard the page or the endpoint that shows it, or ask in the function (Auth.user(), isAllowed(...))
```

Values in guards are written out: `@RateLimit(max: limit)` is an error. `@RateLimit(max: 5, decaySeconds: 300, by: "email")` counts by the argument
`email` instead of the address, wherever the call has it: in the URL, the JSON or the form. A call without one counts by the address.

Counters are in memory; `RateLimiter.useDirectory("storage/limits")` in the bootstrap file keeps them in files, for several processes or after a restart.

What else a function needs to check, it asks itself. An id from the browser may be anyone's:

```swift
// ui/api/notes.lyns
@Auth
@Route("DELETE", "/api/notes/{id}")
func deleteNote(id: Int) throws {
    let mine = try db("notes").where("id", id).where("user_id", Auth.id()).delete()
    if mine == 0 { throw RpcError("No such note", status: 404) }
}
```

## Permissions

A permission is a key such as `reports.delete`. A user has those of their roles. Roles are made in the [admin console](admin.md#permission-objects) or in
code:

```swift
let editor = try Permissions.createRole(name: "Editor", permissions: ["reports.*", "articles.publish"])
let staff = try Permissions.createUserGroup(name: "Staff", roleIds: [editor.id], memberIds: ["7"])
try Permissions.assignRoleToUser(userId: "8", roleId: editor.id)
print(staff.slug, Permissions.allowed("reports.view", user: ["id": 8]))   // staff true
```

`createRole` and `createUserGroup` update the one with the same name if there is one, so this can run at every start.

| A user's permissions come from | |
| --- | --- |
| `role` | The role whose slug is the user's column `role`: `editor` |
| Roles given to the user, and to the groups they are in | By the user's `id` |
| `permissions` | A list in the user's own data: `Auth.login(["id": 7, "permissions": ["reports.view"]])` |

`reports.*` and `reports:*` stand for everything below, `*` for everything. Ask with:

| | |
| --- | --- |
| `isAllowed("reports.view")` | In server code, markup and handlers |
| `isAllowed("reports.view\|reports.delete")` | One of them |
| `Permissions.allowedAll(["a", "b"])` | All of them, on the server |
| `permission="reports.view"` in markup | Leaves the element or component out: see [Components](components.md#permissions-in-markup) |

`Permissions.resolveUsing { user in [...] }` in the bootstrap file replaces all of this with a rule of your own.

Permissions are checked anew for each request, so a change in the console works at once.

## Gates

A gate is a rule in code, for abilities that depend on more than a key:

```swift
// app/bootstrap.swift
import Foundation
import LynSwift

struct LogRequests: MiddlewareProtocol {
    func handle(_ request: Request, next: @escaping @Sendable (Request) throws -> Response) throws -> Response {
        let start = Date()
        let response = try next(request)
        print(request.method, request.path, response.status, Int(Date().timeIntervalSince(start) * 1000), "ms")
        return response
    }
}

func bootstrap(_ app: LynApp) throws {
    Auth.defineGate("order.edit") { user, args in
        user["role"] == "admin" || user["id"] == args.first
    }
    Attributes.registerMiddleware("ApiKey", ClosureMiddleware { request, next in
        guard let key = request.header("x-api-key"), LynCrypto.constantTimeEquals(key, env("API_KEY", "dev")) else {
            return Response.json(["error": "Wrong key"], status: 401)
        }
        return try next(request)
    })
    app.use(LogRequests())
}
```

```swift
let owner: LynValue = 7
if Auth.can("order.edit", args: [owner]) { print("may edit") }
try Auth.authorize("order.edit", args: [owner])     // throws 401 or 403
```

Without a user a gate isn't asked: the answer is no. An ability without a gate is looked up as a permission.

## Middleware

A middleware stands around a request: it can answer itself, or call `next` and change the answer. The bootstrap file above has two:

- `app.use(LogRequests())` is for every request, also those for files of the framework, but not for [Studio](studio.md).
- `registerMiddleware("ApiKey", …)` gives one a name, and it runs where `@Middleware("ApiKey")` says so:

```swift
// ui/api/stock.lyns
@Route("GET", "/api/stock")
@Middleware("ApiKey")
func stockLevels() -> [String: Int] { ["tea": 40] }
```

They run in the order of `app.use`. A name that isn't registered refuses every request: `Unknown middleware 'ApiKy'`.

On a function called from a handler, `next` gives an empty answer, not the result, and an answer of 400 or more becomes the caller's error, with its `error` as the message.

### Logging errors

Errors that nobody expected, so all but `RpcError` and `ValidationError`, are written to standard error, with the place where they happened. Visitors only read that something went wrong:

```text
[error] notes(): SQL prepare failed: no such table: notes [SQL: SELECT * FROM "notes"]
```

To send them elsewhere, say so in the bootstrap file. The function gets pages, endpoints, functions and items of the admin console:

```swift
ErrorLog.use { error, place in
    print("[error] \(place): \(error)")
}
```

## Sessions

Every visitor can have a session, signed in or not. It begins, with its cookie, when something is kept in it; reading starts none:

```swift
Session.put("theme", "dark")
let theme = Session.get("theme")?.stringValue ?? "light"
Session.forget("theme")
Session.flash("notice", "Saved")                 // for the next page
let notice = Session.pullFlash("notice")         // read once
print(theme, notice ?? .null)
```

| | |
| --- | --- |
| Where | In the app's database, table `_lyn_sessions`: they go on after a restart, and other processes know them. The table has a hash of the id that is in the cookie, not the id |
| How long | 2 hours after the last request. `Session.configure(ttlSeconds: 86_400)` in the bootstrap file makes it a day |
| The cookie | `lyn_session`, `HttpOnly`, `SameSite=Lax`, and `Secure` in production. So over plain HTTP nobody can sign in there, unless `SESSION_SECURE_COOKIE=false` |

Signing in gives the session a new id. Choose another place in the bootstrap file:

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    Session.use(RedisSessions(try RedisResp2Client(url: env("REDIS_URL", "redis://127.0.0.1:6379")))) // several servers
}
```

`Session.use(MemorySessions())` keeps them in memory, and a restart ends them. When the store can't be reached, the visitor is a guest for that request and keeps the cookie.

## Tokens

A signed token says who someone is without a session. It is for programs, apps, and several servers:

```swift
// ui/api/token.lyns
@Route("POST", "/api/token")
@RateLimit(max: 10, decaySeconds: 60)
func token(email: String, password: String) throws -> [String: String] {
    guard let user = Auth.attempt(identifier: email, password: password), let id = user["id"] else {
        throw RpcError("Wrong email or password", status: 401)
    }
    return ["token": try Auth.issueToken(payload: ["sub": id, "user": .object(user)], ttlSeconds: 86_400, type: Auth.tokenAccess)]
}

@Route("GET", "/api/me")
@Auth
func me() -> [String: LynValue] { Auth.user() ?? [:] }
```

```bash
curl -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8080/api/me
# {"created_at":null,"email":"ann@example.com","id":1,"name":"Ann","role":"member"}
```

A request with a valid token of the type `Auth.tokenAccess` has its user, everywhere. `user` in the payload is that user; without it the user is `id` from
`sub`, with `email`, `name` and `role` if they are there. Anyone can read a token: put no secrets in it. It is signed with `APP_KEY`.

| | |
| --- | --- |
| `Auth.issueToken(payload:, ttlSeconds: 3600, type: "token", audience:)` | For other uses, such as a link in a mail: choose a `type` of your own |
| `try Auth.verifyToken(text, expectedType: "reset")` | The payload. Throws 401: `Token expired`, `Invalid token signature`, `Token purpose mismatch` |
| `Auth.revokeUserTokens(userId: "7")` | All tokens of a user until now. `Auth.revokeToken(jti:)` for one, by the `jti` in its payload |
| `Auth.useStatelessToken(cookieName: "token")` | Accepts the token from a cookie as well. Set that cookie yourself, with `httpOnly` and `secure` |

Revoked tokens are remembered in memory. `Auth.configure(revocations: FileTokenRevocations(directory: "storage/revoked"))` keeps them in files.

## Signing in with Google, GitHub and others

Register the provider in the bootstrap file, and write two endpoints:

```swift
// app/OAuth.swift
import LynSwift

/// Call it in bootstrap()
func registerProviders() {
    OAuth.configureGitHub(
        clientId: env("GITHUB_ID"),
        clientSecret: env("GITHUB_SECRET"),
        redirectUri: "https://shop.example.com/oauth/github/callback"
    )
}
```

```swift
// ui/api/oauth.lyns
@Route("GET", "/oauth/{provider}")
func oauthStart(provider: String) throws -> Response {
    let start = try OAuth.authorize(provider: provider)
    return Response.redirect(start.url, external: true).withCookie(start.stateCookie)
}

@Route("GET", "/oauth/{provider}/callback")
func oauthDone(provider: String, req: Request) throws -> Response {
    let person = try OAuth.handleCallback(provider: provider, request: req)
    guard let email = person.email else { throw RpcError("Your \(provider) account has no confirmed email address", status: 403) }
    let id = try db("users").where("email", email).first()?["id"]
        ?? .int(Int64(try db("users").insert(["email": .string(email), "name": .string(person.name ?? email), "password": ""])))
    Auth.login(["id": id, "email": .string(email), "name": .string(person.name ?? email)], request: req)
    return Response.redirect("/account").withCookie(OAuth.clearStateCookie())
}
```

`OAuth.configureGoogle`, `configureDiscord` and `configureMicrosoft` take the same arguments; `OAuth.registerProvider` is for any other service with
OAuth 2. The sign-in uses PKCE and a signed state cookie of 10 minutes.

`person.email` is only set when the provider says the address is confirmed. Microsoft doesn't say, so it is in `person.unverifiedEmail`: never use that to find an
existing account. A profile without an id is refused (502).
