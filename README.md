# Lyn-Swift (`.lyns`)

**Native Swift 6 full-stack reactive web framework — zero JavaScript framework, zero bundler, zero external SwiftPM dependencies, and no Node.js required at runtime.**

Write reactive UI components as typed Swift functions with JSX-style markup (`.lyns`), zero `async`/`await` boilerplate (server RPCs auto-await and `call()` tracks external requests & multipart file uploads with live `progress`), realtime `live()` database subscriptions (SQLite write hooks, ETag `304`, native SSE `?stream=1`, Redis RESP2, Mercure), durable background job queues with live progress tracking, multipart uploads & Local + pure-Swift AWS SigV4 S3/R2 storage, Mailer (`.lyns` HTML emails, hardened SMTP, Resend/Postmark/Mailgun), 5-field Cron Scheduler, OAuth 2.0 PKCE S256, a microservices mesh (`lyns split:plan`, HMAC-SHA256 + CryptoKit Ed25519 + replay protection), native C SQLite3 + multi-dialect Query Builder / Migrations / ActiveRecord ORM, a built-in LSP 3.17 server (`lyns lsp`), HTTP & headless browser E2E testing (`AppTester` & `BrowserSession`), an auto-discovered Application Admin Console (`/_lyn/admin`) with RFC-4180 CSV Import & Granular RBAC Permission Objects, and **Lyn Studio (`/_lyn/studio`)**.

- **LynJSX Ecosystem Umbrella**: https://lynjsx.com (Lyn PHP, Lyn Rails, Lyn Go, Lyn Perl, Lyn Python, Lyn Java, Lyn C#, Lyn Zig, **Lyn Swift**)
- **Docs & AI Reference**: [`docs/README.md`](docs/README.md) · [`docs/components.md`](docs/components.md) · [`docs/apps.md`](docs/apps.md) · [`llms.txt`](llms.txt) · [`feedback/hardening-baseline.md`](feedback/hardening-baseline.md)
- **Requirements**: **Swift 6.0+** (zero external SwiftPM package dependencies; embedded minified browser runtime; `lyns serve` and `lyns build` use the Swift toolchain and this checkout to compile your app; Node.js is only needed if you run headless browser E2E tests or rebuild `runtime/dist/*`)

```swift
import LynSwift

@RateLimit(max: 60, decaySeconds: 60)
func addToCart(sku: String, qty: Int) throws -> Int {
    return max(1, qty)
}

@Route("/")
@Permission("shop.view", label: "Browse Catalog", group: "Shop")
func ProductCard(sku: String = "PRO-1", name: String = "Ceremonial Uji Matcha", price: Double = 29.0) -> LynNode {
    var qty = state(1)
    var inCart = state(0)
    let total = Double(qty) * price

    return (
        <article class="card" permission="shop.view">
            <h2>{name}</h2>
            <p>{qty} × ${formatNumber(price, 2)} = <b>${formatNumber(total, 2)}</b></p>
            <button onClick={() => qty = max(1, qty - 1)}>−</button>
            <button onClick={() => qty = qty + 1}>+</button>
            <button onClick={() => inCart = addToCart(sku, qty)}>Add to cart</button>
            {inCart > 0 ? <p>{inCart} in your cart</p> : nil}
        </article>
    )
}
```

That's the whole model:

- **Finished HTML on first paint.** `ProductCard` renders on the server in native Swift 6: `lyns serve` compiles your app ([docs/apps.md](docs/apps.md)).
- **`if`, `guard` and `?:` follow state.** The browser computes again what depends on state, and gets only the data of what the visitor may see ([docs/components.md](docs/components.md)). What it can't follow is a compile error with file and line.
- **Zero JS on static pages.** Static `.lyns` components emit **0 bytes** of component JavaScript. Interactive islands ship an embedded minified runtime (`/_lyn/lyn.js`) and tree-shake only the exact `__pe.swift.*` helpers they call.
- **Direct Server Functions (RPC).** Calling a lowercase Swift function from an event handler compiles to `await window.__lyn.callServer(...)` over `POST /_lyn/rpc` with `X-Lyn-Rpc: 1`, same-origin CSRF checks, strict JSON type coercion (`400`), structured validation (`422`), and `@Auth` / `@Permission` / `@RateLimit` / `@Middleware` / `@Service` guards.

---

## Quickstart

Lyn-Swift needs macOS 14 or newer and Swift 6 (Xcode 16 or newer). It doesn't build on Linux yet: it uses Darwin, CryptoKit, CommonCrypto and the system's SQLite. The tests also need Node.

```bash
# Build LynSwift library & lyns CLI binary (zero external SwiftPM dependencies)
swift build

# Run the full test suite (compiler, H-01..H-35 security hardening, backend batteries, Studio/Admin/RBAC, LSP, HTTP, Node E2E)
swift test

# Scaffold a new project (presets: default, --minimal, --api, --saas)
./bin/lyns new my-app
cd my-app

# Check all .lyns files for compile & security errors
../bin/lyns check

# Compile this app, run it, and compile it again on changes, with Lyn Studio (/_lyn/studio) and the Admin Console (/_lyn/admin)
../bin/lyns serve --admin --port 8080

# One optimized program, dist/app, with the browser runtime in it
../bin/lyns build
```

Run any of the 4 standard full-stack showcase apps immediately (their Swift is part of the `lyns` program, so they start without a build):

| Showcase App | Command | Highlights |
| --- | --- | --- |
| **Koto Tea & Craft** (`examples/site`) | `./bin/lyns serve examples/site --admin --port 8080` | Multi-page storefront, 0-byte-JS About page, Cart RPC, Custom 404, Store KPIs Admin |
| **SprintFlow** (`examples/kanban`) | `./bin/lyns serve examples/kanban --admin --port 8080` | HTML5 Drag-and-Drop Kanban, `call()` upload `$progress`, `@Service("analytics")`, CSV Import Admin, RBAC |
| **ShiftGrid** (`examples/roster`) | `./bin/lyns serve examples/roster --admin --port 8080` | Hospital Shift Roster, unit filters, open-shift claiming, 0-byte-JS Staff Directory |
| **BayaniCoop** (`examples/coop`) | `./bin/lyns serve examples/coop --admin --port 8080` | Credit & savings cooperative portal, CBU deposits, Loan calculator, RBAC Approvals Queue |

---

## Feature Parity with Lyn PHP (`phpeir`)

- **Reactivity & Compiler (`.lyns`)**: `state()`, `context()` (`serverOnly`/`allow`/`guard`/`readonly`/`strict`), `live()`, `call()` (`progress`), derived values, local handlers, HTML5 Drag-and-Drop, `onMount`, `html={...}` (`data-pe-html`), `permission="..."` SSR stripping, Source Map v3 (redacting server functions), native Swift emitter (`SwiftEmitter`), tree-shaken `__pe.swift.*` stdlib, and 0 bytes JS on static pages.
- **Pages, Layouts, Endpoints & Z-Index**: File-based routing (`ui/pages/products/[slug].lyns`), `@Route`, `<lyn-slot>` SPA navigation, `Layout.lyns`, `NotFound.lyns`, reactive `Page.title/meta/head/path/redirect/notFound`, JSON & multipart endpoints, and semantic `ZIndex` layers (`base: 0`..`tooltip: 800`) with SSR + browser parity.
- **Realtime, Queue, Scheduler & Microservices**: `Live` (`channel` deny-by-default, `watch` auto-tracking, ETag `304`, native SSE `?stream=1`, pure-Swift RESP2 `RedisLiveTransport`, HS256 `MercureLiveTransport`), durable `Queue` (4 SQL tables, priority, delay, `uniqueKey` dedup, lease fencing, exponential backoff, dead-letter retry, `jobProgress()` + `Queue.isOwner()`), 5-field `CronExpression` + `fcntl` overlap-locked `Schedule`, and Microservice `Mesh` (`lyns split:plan`) (`ServiceAuth` HMAC-SHA256 + CryptoKit Ed25519 + single-use replay cache + `X-Lyn-Hop` 508 loop protection + round-robin failover).
- **Database, Cache, Storage & Mail**: Native C `SQLite3` driver (WAL, `BEGIN IMMEDIATE`, nested `SAVEPOINT`, `afterCommit()`), multi-dialect `QueryBuilder` (H-22), `Schema`, `Migrator`, ActiveRecord `ModelRepo` (default-closed H-21 `guarded = ["*"]`, casts, soft deletes, N+1-free `with()` eager loading), `Cache` (Memory + tags / File / Redis RESP2), `UploadedFile` (magic-byte sniffing, `safeName()`, SVG excluded from `image/*`), `LocalDisk` (symlink containment + HMAC signed URLs) + pure-Swift AWS SigV4 `S3Disk`, and `Mailer` (`.lyns` HTML emails, hardened SMTP dot-stuffing, Resend/Postmark/Mailgun via no-redirect `Outbound`, queued delivery).
- **Security Hardening Baseline (H-01 – H-35)**: Default `SecurityHeaders` (incl. `COOP: same-origin` & HTTPS-only HSTS), `Cors`, `Outbound` no-redirect client, `Session` cookie rotation & invalidation, bounded/file `RateLimiter`, PBKDF2-HMAC-SHA256 (600k + dummy hash + auto-rehash), signed revocable tokens (`FileTokenRevocations`), OAuth 2.0 PKCE S256 (verified-only emails + `typ: "lyn-oauth-state"`), `Validator` (28 rules, HTTP 422), and unified `Attributes` enforcement across pages, layouts, endpoints, and RPCs.
- **Lyn Studio, Admin Console, RBAC, UIKit, CLI, LSP & Testing**: `/_lyn/studio` (7 tabs, 25 APIs, Request & SQL Profiler, Dev Error Page, SSE HMR), `/_lyn/admin` (fail-closed in prod, rate-limited login, localhost dev quick login, 9 typed renderers, RFC-4180 CSV Import, 9-guide Docs dock, Granular RBAC with 7 `lyn_*` SQL tables & Effective Access Inspector), `UiKit` (`DataTable`, `Pagination`, `VirtualList`, `CrudPanel`, `.lyn-ui.json`), 29 `lyns` CLI commands, `lyns lsp` (LSP 3.17), and `AppTester` / `BrowserSession` testing harness.

Lyn-Swift is MIT licensed.
