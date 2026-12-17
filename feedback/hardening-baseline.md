# Hardening Baseline: Lyn-Swift (`.lyns`)

Verification matrix of `lyn-swift` against the Lyn common hardening baseline (**H-01 through H-35**), matching `phpeir/feedback/hardening-checklist.md`.

| # | Requirement | Status | Implementation in `lyn-swift` |
|---|---|---|---|
| H-01 | Dev tools off in prod, loopback peer, Host allowlist, same-site, pre-middleware | Met | `Studio.refuseRequest()`, `LynApp.handle()` pre-middleware Studio & HMR intercepts using raw socket `remoteAddr` |
| H-02 | Explicit production detection (`LYN_ENV`/`APP_ENV` `production\|prod`), no debug output | Met | `Env.isProduction()`, `ServerRegistry.isDebug()`, `ComponentRegistry.isDebug()`, `ErrorPage.render()` |
| H-03 | No default secret; >= 32 bytes in production | Met | `Env.checkSecret()` used in `Auth`, `OAuth`, `LocalDisk`, `ServiceAuth` |
| H-04 | No version disclosure in health endpoints or `X-Powered-By` | Met | `Response.setHeader` drops `X-Powered-By`; `lyns new --api` health returns `{"status":"ok"}` only |
| H-05 | Default security headers (incl. COOP `same-origin`, HTTPS-only HSTS), overridable | Met | `SecurityHeaders` auto-applied in `LynApp.applySecurityHeadersIfNeeded()`, overridable or disabled via `withoutSecurityHeaders()` |
| H-06 | Request size limits, JSON depth 64, multipart part cap 1000, early 413 | Met | `HttpServer` streaming cap before buffering, `StrictJSONParser` maxDepth 64, `Request.maxMultipartParts = 1000`, `ServerRegistry` 1 MiB cap |
| H-07 | CSRF protection on state-changing RPC/endpoints/Studio/Admin | Met | `Request.isCrossSite()` (`Sec-Fetch-Site` + normalized `Origin` vs `Host` + `Origin: null` refused), `X-Lyn-Rpc: 1`, `X-Lyn-Studio: 1`, `X-Lyn-Admin: 1` |
| H-08 | CR/LF/NUL rejected/stripped in headers, redirects, cookies, outbound | Met | `Response.sanitizeHeaderValue`, `Response.isValidHeaderName`, `PageRedirectSignal`, `Outbound.validateHeaders` |
| H-09 | Open redirect prevention (`//host`, `/\host`, cross-origin `Page.redirect`) | Met | `Request.pathOf()`, `RouteTable.canonicalPath()` (`\` -> `%5C`), `PageRedirectSignal.validateSameOrigin()` + compiled `sameOrigin: true` |
| H-10 | Static files: traversal, double-decode, dotfiles (except `.well-known`), symlinks | Met | `HttpServer.serveStaticFile()` double-decodes, checks `resolvingSymlinksInPath()` root containment, blocks dotfiles |
| H-11 | Session cookies: HttpOnly, SameSite=Lax, Secure in prod/HTTPS, rotation, server invalidation | Met | `Session.isSecureCookie()`, `Session.regenerate()`, `Session.invalidate()` |
| H-12 | Client IP only trusts `X-Forwarded-For` from configured trusted proxies (IP/CIDR) | Met | `Request.clientIp()` right-to-left XFF walk + verified `meshClient` |
| H-13 | Auth/Permission/Middleware guards fail closed across pages, layouts, endpoints, RPC | Met | `Attributes.wrapHttp` & `Attributes.callForRpc`, `Auth.can()`, `Permissions.allowed()` |
| H-14 | Rate limiting active by default, trusted IP keyed, bounded memory (10,000) / `0700` dir | Met | `RateLimiter` evicts expired then oldest past `10_000`; `0700` file directory |
| H-15 | PBKDF2-HMAC-SHA256 >= 600k iterations, bounded count, constant-time, dummy hash, auto-rehash | Met | `LynCrypto.hashPassword`/`verifyPassword`/`passwordNeedsRehash`, `Auth.attempt()` |
| H-16 | Constant-time compares & OS CSPRNG only (`SecRandomCopyBytes`) | Met | `LynCrypto.constantTimeEquals`, `LynCrypto.randomBytes` |
| H-17 | Signed tokens bound to purpose (`typ`) & audience (`aud`) & expiry | Met | `Auth.issueToken`/`verifyToken`, `OAuth.stateType = "lyn-oauth-state"`, `ServiceAuth` `typ: "service"` |
| H-18 | Service mesh signatures (HMAC + Ed25519), body hash, replay cache ON by default, hop cap | Met | `ServiceAuth` (`bh`, `jti` replay cache default ON, 60s TTL), `Mesh` `X-Lyn-Hop` >= 4 -> 508 |
| H-19 | Live channels & job progress default-deny | Met | `Live.canSubscribe()` deny-by-default, 1..32 channel cap, `Queue.isOwner()` |
| H-20 | OAuth verified emails only, session-bound PKCE S256 state | Met | `OAuth.normalizeUser()` separates `email` vs `unverifiedEmail`; signed `HttpOnly` state cookie |
| H-21 | ORM mass assignment default-closed (`guarded = ["*"]`), explicit relation schema | Met | `ModelRepo` in `Sources/LynSwift/Db/Model.swift` |
| H-22 | SQL identifiers strictly validated & dialect-quoted; array bindings refused; real transactions | Met | `Db.quoteIdentifier`, `Db.checkBindings`, `BEGIN IMMEDIATE` + `SAVEPOINT` |
| H-23 | Validator numeric sizing & unknown rule throws | Met | `Validator.measureSize()` & fail-closed default branch |
| H-24 | RPC strict typing, undeclared/extra args refused, read-path projection | Met | `ServerRegistry.bindAndValidateArgs`, `ComponentContext.sendOnly` |
| H-25 | URL attrs (`srcset` incl.) & `navigate()` sanitized; `srcdoc={}` & lowercase `on*={}` compile errors | Met | `Html.safeUrl`, `JsxParser`, `runtime/lyn.js` |
| H-26 | Prototype pollution blocked in runtime & compiler helpers | Met | `runtime/lyn.js` + `runtime/swift.js` (`safeGet`/`safeSet`/`dict`/`merge` reject `__proto__`/`constructor`/`prototype`) |
| H-27 | Embedded island JSON hex-escapes `<>&'"`, U+2028/U+2029, invalid UTF-8 safe | Met | `LynValue.escapeJSONString(..., htmlSafe: true)`, `Html.safeInlineScript` |
| H-28 | SMTP bare CR/LF normalized before dot-stuffing, no silent TLS downgrade, header injection blocked | Met | `SmtpMailTransport.dataSection()`, `MailAddress`, `MailMessage` |
| H-29 | Upload sniffed MIME extension, `safeName()`, `image/*` excludes `image/svg+xml` | Met | `UploadedFile` |
| H-30 | Storage symlink/traversal containment, `0700`/`0600` private files, expiring HMAC URLs | Met | `LocalDisk.resolveSafePath()`, `FilePermissions`, `LogMailTransport`, `FileTokenRevocations` |
| H-31 | Outbound HTTP disables redirects, TLS verification on, explicit timeouts, header checks | Met | `Outbound` + `NoRedirectDelegate` used across OAuth, S3, Mail API, Mercure, Mesh |
| H-32 | `SECURITY.md` at repo root with private vulnerability reporting | Met | `SECURITY.md` |
| H-33 | `.github/dependabot.yml` weekly for Swift, npm, github-actions | Met | `.github/dependabot.yml` |
| H-34 | `.gitignore` excludes `.env`, keys, SQLite DBs, `storage/`, `.build/`, `.lyn-cache/` | Met | `.gitignore` |
| H-35 | Dependency audit: zero external SwiftPM dependencies | Met | `Package.swift` has 0 external dependencies; `runtime/` uses dev-only terser |
