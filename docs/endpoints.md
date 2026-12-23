# JSON Endpoints and Validation

`@Route` on a function that starts with a small letter makes an HTTP endpoint. The file can be anywhere under `ui/`; `ui/api/` is the usual
place.

```swift
// ui/api/health.lyns
@Route("GET", "/api/health")
func health() -> [String: String] { ["status": "ok"] }
```

```bash
curl http://127.0.0.1:8080/api/health
# {"status":"ok"}
```

An endpoint is for other programs, uploads, downloads and forms. For your own pages, calling a
[server function](components.md#server-functions) from a handler is simpler.

## Methods and URLs

```swift
// ui/api/items.lyns
struct Item: Codable {
    let id: Int
    let name: String
    let qty: Int
}

let stock = [1: Item(id: 1, name: "Green tea", qty: 40)]

@Route("GET", "/api/items/{id}")
func showItem(id: Int) throws -> Item {
    guard let item = stock[id] else { throw RpcError("No such item", status: 404) }
    return item
}

@Route("POST", "/api/items")
func createItem(name: String, qty: Int = 1) throws -> Response {
    let clean = try validate(["name": .string(name)], ["name": "required|min:2|max:80"])
    return Response.json(["id": 2, "name": clean["name"] ?? .null, "qty": .int(Int64(qty))], status: 201)
}

@Route("DELETE", "/api/items/{id}")
func deleteItem(id: Int) { print("Deleted \(id)") }
```

```bash
curl http://127.0.0.1:8080/api/items/1
# {"id":1,"name":"Green tea","qty":40}
curl http://127.0.0.1:8080/api/items/9
# {"error":"No such item"}                                                     404
curl -X POST -H 'Content-Type: application/json' -d '{"name":"Teapot"}' http://127.0.0.1:8080/api/items
# {"id":2,"name":"Teapot","qty":1}                                             201
curl -X POST -H 'Content-Type: application/json' -d '{"name":"T"}' http://127.0.0.1:8080/api/items
# {"data":{"errors":{"name":["The name must be at least 2."]}},"error":"The name must be at least 2."}     422
curl -X PUT http://127.0.0.1:8080/api/items
# {"error":"Method Not Allowed"}                                               405, with Allow: POST
```

`@Route("/api/health")` without a method means `GET`. The methods are `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD` and `OPTIONS`, one for each
function. `{name}` is one segment of the path, `{...name}` the rest of it. A `GET` endpoint doesn't answer `HEAD`.

Endpoints come before pages. An endpoint that starts with a capital is a page: see [Pages](pages.md#choosing-the-url-yourself).

## Parameters

A parameter is filled by name from the path, the query string, the JSON body, or a form, in this order. Values become what the parameter is:
any `Codable` type from JSON, and `Int`, `Double`, `Bool` and `String` from the path, the query and forms.

| | Answer |
| --- | --- |
| `id: Int` in the path, and `/api/items/x` | 404: no such URL |
| `qty: Int` in the query, and `?qty=x` | 400 `{"error":"'qty' must be an integer"}` |
| `name: String`, and it isn't there | 400 `{"error":"Missing 'name'"}` |
| `qty: Int`, and the JSON has `"2"` | 400 `{"error":"'qty': Expected Int"}` |
| `q: String? = nil`, `qty: Int = 1` | The default, when it isn't there |

A struct as a parameter is one member of the JSON body: `func add(item: NewItem)` takes `{"item": {"name": "Tea"}}`. For a body that is the
struct itself, take the request.

## The request

A parameter of type `Request`, whatever its name, is the request. It can stand beside others:

```swift
// ui/api/hook.lyns
struct Event: Codable {
    let type: String
    let ids: [Int]
}

@Route("POST", "/api/hook")
func hook(req: Request) throws -> [String: Int] {
    guard req.header("x-signature") == LynCrypto.hmacSHA256Hex(req.bodyString, key: env("HOOK_KEY", "test")) else {
        throw RpcError("Wrong signature", status: 401)
    }
    let event = try LynJson.decode(req.json(), as: Event.self)
    return ["received": event.ids.count]
}
```

| Member | Value |
| --- | --- |
| `req.method`, `req.path` | `"POST"`, `"/api/hook"` |
| `req.query["q"]`, `req.queryString` | Query string. Of a repeated key, the last value |
| `req.routeParams["id"]` | Path parameters, as text |
| `req.header("user-agent")`, `req.headers` | Header; names in small letters in the dictionary |
| `req.cookie("theme")`, `req.cookies` | Cookies |
| `try req.json()` | The JSON body as a `LynValue`. Invalid JSON throws an error that answers 400 |
| `req.formFields["name"]`, `req.files["photo"]` | A form's fields and [files](uploads-and-storage.md) |
| `req.body`, `req.bodyString` | The body as `Data` or text |
| `req.bearerToken` | The token of `Authorization: Bearer …` |
| `req.clientIp()` | The client's address ([behind a proxy](security.md#behind-a-proxy)) |
| `req.isSecure()` | Whether it came over HTTPS |

**Forms need a `Request` parameter.** A `POST` whose body isn't JSON gets 415 (`Content-Type must be application/json`) from a function without
one. With one, the form's fields fill the other parameters as well: `func send(req: Request, name: String)`.

## The response

Return a `Codable` value and it is sent as JSON with status 200. A `String` is sent as text, markup (`LynNode`) as HTML, and a function that
returns nothing answers 204. For anything else return a `Response`:

```swift
// ui/api/responses.lyns
@Route("GET", "/report.csv")
func report() -> Response {
    Response(
        headers: ["Content-Type": "text/csv; charset=utf-8", "Content-Disposition": "attachment; filename=\"report.csv\""],
        body: "id,name\n1,Tea\n"
    )
}

@Route("GET", "/api/old")
func moved() -> Response { Response.redirect("/api/health", status: 301) }

@Route("POST", "/api/theme")
func setTheme() -> Response {
    Response.json(["ok": true]).withCookie(Cookie(name: "theme", value: "dark", maxAge: 86_400))
}
```

| | Sends |
| --- | --- |
| `Response.json(value, status:, headers:)` | A `LynValue`, or a dictionary of them |
| `Response.text(…)`, `Response.html(…)` | Text, HTML |
| `Response(status:, headers:, body:)` | A String or `Data` with your headers |
| `Response.noContent()` | 204 |
| `Response.redirect(url, status: 302)` | A redirect to an address of this site, such as `/account`. Another site's address is refused, as `Page.redirect` does: the answer is a 500 and the log says why. `external: true` allows other sites; never pass that with an address from the visitor |
| `.withHeader(name, value)`, `.withCookie(cookie)` | A copy with one more |

A `Cookie` is `HttpOnly` and `SameSite=Lax` unless you say otherwise. Set `secure: true` in production. Line breaks in header values are removed.

Answers are sent whole. There are no streams: see [Limits](limits.md#requests).

## Errors

| Throw | Answer |
| --- | --- |
| `RpcError("Gone", status: 410, data: ["since": 2024])` | 410 `{"data":{"since":2024},"error":"Gone"}`. The status is 400 if you leave it out |
| `ValidationError`, from `validate` | 422, with the messages in `data.errors` |
| Any other error | 500 `{"error":"Internal Server Error"}`. In development, at the same computer, the error's text |

## Validation

`validate(data, rules)` checks a `[String: LynValue]` and returns the fields you name, and only those. If one fails it throws:

```swift
let clean = try validate(
    ["title": "Tea", "price": "450", "extra": "x"],
    ["title": "required|string|max:80", "price": "required|integer|min:1", "note": "nullable|string"]
)
print(clean["title"]?.stringValue ?? "", clean["price"]?.stringValue ?? "", clean["extra"] == nil)   // Tea 450 true
```

Values aren't converted: `price` is still the text `"450"`. Typed parameters (`price: Int`) are converted before your function runs.

To check a whole JSON body: `try validate(req.json().dictionaryValue ?? [:], […])`.

| Rule | Passes when |
| --- | --- |
| `required` | Present and not empty (`""`, blanks, `null` and `[]` are empty) |
| `nullable` | A missing or `null` value is fine, and comes back as `.null` |
| `sometimes` | The other rules only count when the field is there |
| `string`, `integer` (`int`), `numeric` (`float`), `boolean` (`bool`), `array` | The type fits. Text such as `"5"`, `"4.5"`, `"true"` is fine for numbers and booleans |
| `min:n`, `max:n`, `between:a,b` | With `integer` or `numeric`: the number. With `array`: how many. Otherwise the length of the text |
| `email`, `url`, `uuid`, `ip`, `date`, `slug`, `alpha`, `alpha_num` | The text has that form. `url` means http or https |
| `in:a,b,c`, `not_in:a,b` | One of these, or none of them |
| `regex:/^[a-z]+$/` | Matches. Delimiters keep a pipe character inside the pattern apart from the next rule |
| `same:other`, `different:other`, `confirmed` | Compared with another field; `confirmed` looks at `name_confirmation` |
| `unique:users,email`, `unique:users,email,7` | No row of that table has the value; the second leaves out the row with id 7. The column is the field's name if left out |
| `exists:teams,id` | A row has the value |

Fields that are empty and not `required` pass the other rules. `unique` and `exists` pass without a database. A rule that doesn't exist throws
`Unknown validation rule 'requird'`, which is a 500.

Fields inside others are written with dots, and `*` stands for every element: `"items.*.qty": "required|integer|min:1"`. They come back under
their path, as `clean["items.0.qty"]`.

`ValidationError` has `errors`, a dictionary of messages by field. The messages are in English, such as `The title field is required.` There is
no option for other texts. To show them at the fields of a form, see
[Form with errors per field](snippets.md#form-with-errors-per-field).

Your own rule is a closure:

```swift
let rules: [String: [ValidationRuleItem]] = [
    "code": [.string("required"), .closure { field, value, fail, _ in
        if value.stringValue?.hasPrefix("T-") != true { fail("The \(field) starts with T-.") }
    }],
]
let order = try Validator.validate(["code": "T-12"], rules: rules)
print(order["code"] ?? .null)
```

## Requests from other sites

- `POST`, `PUT` and `PATCH` with a form body that a browser sends from another site are refused with 403: `Cross-site request refused`.
- For JSON from another site, a browser asks for permission first (CORS). Give it in the bootstrap file:

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    app.use(try Cors(allowedOrigins: ["https://app.example.com"], allowCredentials: true))
}
```

`try Cors()` allows every origin, without cookies. Other options: `allowedMethods`, `allowedHeaders` and `maxAge` (600 seconds). `*` together with
`allowCredentials` is refused.

## Guards

`@Auth`, `@Permission`, `@RateLimit` and `@Middleware` work on endpoints as everywhere: see [Auth and Middleware](auth-and-middleware.md#guards).

```swift
// ui/api/team.lyns
@Route("GET", "/api/team")
@Auth
@RateLimit(max: 30, decaySeconds: 60)
func team() -> [String] { ["Ann", "Bo"] }
```

## Limits

A JSON body may have up to 1 MB and 64 levels, a form with files up to 50 MB and 1000 parts. Larger ones get 413.
