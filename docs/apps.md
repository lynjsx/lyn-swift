# Your app, compiled

`.lyns` files are Swift with markup. `lyns serve` and `lyns build` turn them into a Swift package and compile it, so what
your functions and components do on the server is what Swift does: your types, the standard library, Foundation, errors.

```bash
lyns new shop && cd shop
lyns serve               # builds the app, runs it on http://127.0.0.1:8080, builds it again when a file changes
lyns build               # one optimized program: dist/app
```

It needs the Swift toolchain (6.0 or newer) and the Lyn-Swift checkout that `lyns` was built from (or `LYN_SWIFT_ROOT`).
The first build compiles the framework too. After that, a change takes a few seconds.

- **The package** is in `.lyn-cache/app`. Each `.lyns` file becomes a Swift file with the same lines, so the compiler's
  errors, and those of a crash, name your `.lyns` file and line. (Columns are left out: they would be the generated ones.)
- **A change that doesn't compile** leaves the last build running. The terminal and the pages show the errors until the
  next build works; open pages then update by themselves.
- **`dist/app`** has the browser runtime in it. Copy it with `public/` and a `.env`, and run it there (or with `--dir`):
  `LYN_ENV=production ./app --port 8080`. It also takes `--host`, `--admin`, and runs `queue:work` and `schedule:run` with
  what your bootstrap set up.

## Your own Swift files

`.swift` files in `ui/` and `app/` are compiled with the app. All files are one module, so they use each other's types and
functions without an import, and two components or functions can't have the same name.

A bootstrap file runs before the first request. Name it in `lyn.json` and write `bootstrap(_:)` in it:

```json
{ "sources": { "ui": "App" }, "bootstrap": "app/bootstrap.swift" }
```

```swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    Attributes.registerMiddleware("Team", TeamOnly())
    Live.channel("notes") { user, _ in user != nil }
    app.use(try Cors(allowedOrigins: ["https://example.com"]))
}
```

## What can be called from outside

- A function that starts with a small letter is called over the network only if an event handler or a `live()` calls it.
  Others can't be, whatever their name. Its arguments are checked against its parameters (`400` when they don't fit).
- `@Route("GET", "/api/items/{id}")` makes a function an endpoint. It returns a `Response`, a `String`, markup, or anything
  `Encodable`. Parameters come from the path, the query, a JSON body or a form. A parameter of type `Request` is the request.
- A function with `@Admin` and no guard of its own (`@Auth`, `@Permission`, `@Middleware`) is for the admin console: its
  URL and calls to it answer only who signed in there.
- `@Auth`, `@Permission`, `@RateLimit` and `@Middleware` run for pages, layouts (then for every page in them), endpoints
  and calls from the browser; `live()` runs them for the first load too. On other components, `@Auth` and `@Permission`
  leave the component out for who may not see it. Where a guard would never run, it is a compile error. What the server's
  own code calls directly is not guarded: guard the page.

## A LynProject without compiling

`LynApp(project:)` in a program of your own, or in a test, renders only simple markup from `.lyns` files: values, text,
`?:` and `if`. Everything else, and every call of a server function, is an error that says so. Use `lyns build`.
