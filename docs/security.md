# Security

What Lyn Swift does by itself, what you must do, and where this version has gaps.

## Check these first

1. Put a [guard](auth-and-middleware.md#guards) on every page, endpoint and server function that isn't for everyone. A function that a handler calls can be called by anyone, with any arguments.
2. Check ids: that a note exists doesn't mean it is this user's. Ask for both in the query.
3. A page's parameters come from the URL, all of them. Never decide access by one.
4. Guard endpoints under `/api/admin/` like any other. The [admin console](admin.md#endpoints-that-are-found-by-their-name) lists them, but doesn't protect them.
5. Set `LYN_ENV=production` and an `APP_KEY` of at least 32 bytes wherever others can reach the app, test sites included. It prints
   `(production)` when it starts. A name that Lyn doesn't know, such as `staging`, counts as production too.
6. Behind a web server, set [`LYN_TRUSTED_PROXIES`](#behind-a-proxy).
7. Pass `external: true` to `Page.redirect` and `Response.redirect` only with addresses of your own. Without it both refuse other sites, also `//evil.example`, `/\\evil.example` and an address with a space in front.
8. Check indexes and Optionals from outside before you use them: `xs[i]` out of range [stops the app](limits.md#swift) for everyone.

## What reaches the browser

- Text and attributes are escaped. `html={…}`, `RawHtml(…)` and `Page.head(…)` aren't: they are for HTML you trust.
- URL attributes with a scheme other than `http`, `https`, `mailto`, `tel`, `sms` or `blob` become `about:blank`. Images may use `data:image/…`, except SVG.
- `srcdoc={…}` and `onclick={…}` are compile errors.
- State, the values that browser code reads, and the code and text of every branch and handler are in the page's source. Of structs and dictionaries only the fields that are read go there. The exact rules are in
  [What the page still gets](components.md#what-the-page-still-gets).
- A server function's answer is sent whole.

## Requests

| Check | Details |
| --- | --- |
| Server functions | Only those that browser code calls; others answer 404. Only `POST` with `Content-Type: application/json` and `X-Lyn-Rpc: 1`, from the same origin. At most 1 MB, 64 levels of JSON, 100 calls in a batch. Arguments must fit the parameters |
| Endpoints | `POST`, `PUT` and `PATCH` with a form from another site are refused. At most 1 MB, or 50 MB and 1000 parts for a form with files |
| Headers | Line breaks in values are removed, and headers with an invalid name are left out |
| Static files | Only files really inside `public/`. Names that start with a dot are hidden, except `.well-known` |

The page of a visitor who has a session has its token in `<meta name="csrf-token">`, and the browser sends it along, but the server doesn't check it: the checks above are what stops forged requests. `Session.verifyCsrf(token)` is there for forms of your
own.

## Response headers

Set on every answer that doesn't have them already:

| Header | Value |
| --- | --- |
| `X-Content-Type-Options` | `nosniff` |
| `X-Frame-Options` | `SAMEORIGIN` |
| `Referrer-Policy` | `strict-origin-when-cross-origin` |
| `Cross-Origin-Opener-Policy` | `same-origin` |
| `Permissions-Policy` | `camera=(), microphone=(), geolocation=()` |
| `Content-Security-Policy` | `base-uri 'self'; object-src 'none'; frame-ancestors 'self'` |
| `Strict-Transport-Security` | Over HTTPS: `max-age=31536000` |

Files of `public/` are sent without these, except `X-Content-Type-Options`.

Change them in the bootstrap file. An empty value leaves a header out:

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    app.use(SecurityHeaders([
        "Content-Security-Policy": "default-src 'self'; script-src 'self' 'unsafe-inline'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'",
        "X-Frame-Options": "DENY",
        "Cross-Origin-Opener-Policy": "",
    ]))
}
```

The policy that is set by default doesn't limit scripts. A stricter one needs `'unsafe-inline'` in `script-src`: a component's code is in the page, and there is no option for a nonce. An OAuth sign-in in a popup needs
`Cross-Origin-Opener-Policy` off. `app.withoutSecurityHeaders()` removes them all.

## Behind a proxy

The client's address is the one that connected. Behind a web server that is the web server's, so name the ones you trust:

```text
LYN_TRUSTED_PROXIES=127.0.0.1,10.0.0.0/8
```

Then `request.clientIp()` and rate limits use `X-Forwarded-For` (from the right, skipping trusted addresses), and `X-Forwarded-Proto: https` counts as HTTPS. Without it, calls of server functions over HTTPS are refused:
see [Behind a web server](building-and-deploying.md#behind-a-web-server). In code: `Request.trustProxies(["10.0.0.0/8"])`.

## Passwords, sessions, tokens

Passwords are stored as PBKDF2-SHA256 with 600,000 rounds. A wrong password and an unknown user take the same time. Put a `@RateLimit` on your own sign-in function: the one of the console has its own.

Session cookies are `HttpOnly`, `SameSite=Lax`, and `Secure` in production. Signing in changes the session's id, signing out ends the session on the server.

`APP_KEY` signs tokens, OAuth state and storage links. There is no default: without it those calls fail with `… is not configured (set APP_KEY or explicit secret)`. Make one with `openssl rand -hex 32`. Changing it ends all
tokens and links. Keep `.env` out of version control, and out of `public/`.

## Requests that the app makes

`Outbound.request`, and all that uses it (OAuth, mail, S3, services), checks certificates, has a time limit and never follows redirects. It goes wherever it is told, also inside your network: don't pass it a URL from a
visitor without checking it.

## Development tools

[Studio](studio.md) and `/_lyn/hmr` exist only outside production. They answer this computer only, refuse unknown host names (which stops DNS rebinding), requests from other sites and those that a proxy passed on, and
are outside your middleware, so a CORS rule can't open them. A raw TCP forward (`ssh -R`, `ngrok tcp`) and a proxy that passes no address on look like you: see [Who can open Studio](studio.md#who-can-open-it).

Only the same browser gets the source of your components for its debugger. An error's details (its text, the code around it, the SQL) are shown to a browser at this computer only,
by the same rule, and without passwords and the secret values of `.env`; anybody else reads `Internal Server Error`. Still, run each copy that others can reach in production mode.

## What isn't safe yet

- Sessions have a copy of the user's data from when they signed in, also after a restart: a changed column `role` counts after the next sign-in. Roles given in the console count at once, and the console itself looks at the account each time.
- A service of a [split app](microservices.md) still answers requests for its pages and endpoints: keep it off the public network.

## Reporting a problem

See [SECURITY.md](../SECURITY.md).
