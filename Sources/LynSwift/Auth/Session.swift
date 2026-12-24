import Foundation

/// Server-side session & CSRF manager with H-11 hardened cookies:
/// - `HttpOnly`, `SameSite=Lax`, `Secure` automatically in production/HTTPS (overridable via `SESSION_SECURE_COOKIE=false`)
/// - Session ID and CSRF token rotated on login (`regenerate()`)
/// - Server-side invalidation on logout (`invalidate()`)
/// An app made by `lyns` keeps them in its database (see `DatabaseSessions`), unless its bootstrap file says otherwise.
public enum Session {
    public static let cookieName = "lyn_session"
    public static let defaultTtlSeconds = 7200

    private struct Settings {
        var store: any SessionStore = MemorySessions()
        var isChosen = false
        var secureCookieOverride: Bool?
        var ttl = Session.defaultTtlSeconds
    }

    /// The session a thread's request has, as it was when the request read or changed it last
    private struct Mine {
        var id: String?
        var session: SessionData?
        var cookie: Cookie?
        /// The store failed: what the request puts in the session isn't kept, and the visitor's cookie stays as it is
        var isLost = false
        var secure: Bool?
    }

    private static let settings = Locked(Settings())
    private static let mine = PerRequest(Mine())

    public static func reset() {
        settings.withLock { $0 = Settings() }
        spare.current = MemorySessions()
        ErrorLog.forgetSaid()
        mine.clear()
    }

    /// Where sessions are kept: `DatabaseSessions()`, `RedisSessions(...)`, `MemorySessions()` or a store of your own.
    /// Call it in the bootstrap file: the sessions of the store before aren't in the new one.
    public static func use(_ store: any SessionStore) {
        settings.withLock { $0.store = store; $0.isChosen = true }
        mine.clear()
    }

    /// The store of an app whose bootstrap file didn't choose one.
    static func useDefault(_ store: any SessionStore) {
        settings.withLock { if !$0.isChosen { $0.store = store } }
    }

    /// How long a session lasts after its last use: 2 hours, unless you say otherwise.
    public static func configure(ttlSeconds: Int) {
        settings.withLock { $0.ttl = max(1, ttlSeconds) }
    }

    /// The sessions of people who signed in while the store couldn't be written, such as with the console's password while the
    /// database is down. They hold in this program, until it ends.
    private static let spare = Locked(MemorySessions())

    private struct Stores: SessionStore {
        let chosen: any SessionStore
        func load(_ key: String) throws -> SessionData? {
            if let here = spare.current.load(key) { return here }
            return try chosen.load(key)
        }
        func save(_ key: String, _ session: SessionData) throws { try chosen.save(key, session) }
        func change(_ key: String, _ body: (inout SessionData) -> Void) throws -> SessionData? {
            if let here = spare.current.change(key, body) { return here }
            return try chosen.change(key, body)
        }
        func delete(_ key: String) throws {
            if spare.current.load(key) != nil { return spare.current.delete(key) }
            try chosen.delete(key)
        }
    }
    private static var store: any SessionStore { Stores(chosen: settings.withLock { $0.store }) }
    private static var ttl: Int { settings.withLock { $0.ttl } }
    private static var now: TimeInterval { Date().timeIntervalSince1970 }
    private static func key(_ id: String) -> String { LynCrypto.sha256Hex(id) }

    private static func cookie(_ id: String, secure: Bool) -> Cookie {
        Cookie(name: cookieName, value: id, path: "/", maxAge: ttl, httpOnly: true, secure: secure, sameSite: "Lax")
    }

    public static func configureSecureCookie(_ secure: Bool?) {
        settings.withLock { $0.secureCookieOverride = secure }
    }

    /// Determines whether session cookies carry the `Secure` attribute (H-11).
    public static func isSecureCookie(for request: Request? = nil) -> Bool {
        if let ov = settings.withLock({ $0.secureCookieOverride }) { return ov }
        if let envVal = Env.get("SESSION_SECURE_COOKIE")?.trimmingCharacters(in: .whitespaces).lowercased(), !envVal.isEmpty {
            return envVal == "true" || envVal == "1" || envVal == "yes"
        }
        if Env.isProduction() { return true }
        return request?.isSecure() ?? false
    }

    /// Loads or starts a session from an incoming HTTP request cookie.
    @discardableResult
    public static func start(from request: Request) -> String {
        read(from: request)
        return ensureActiveId()
    }

    /// Loads the session that the request's cookie names. A visitor without one gets it when something is kept in it: `put`, `flash`,
    /// `csrfToken()`, `id()` or signing in.
    static func read(from request: Request) {
        mine.clear()
        let secure = isSecureCookie(for: request)
        mine.current.secure = secure
        if let id = request.cookie(cookieName), !id.isEmpty {
            do {
                if var found = try store.load(key(id)) {
                    let at = now, ttl = Double(self.ttl)
                    // The session goes on with its use, and so does the browser's cookie: written now and then, not at every request
                    if at - found.cookieAt > ttl / 12 || found.expiresAt - at > ttl {
                        guard let renewed = try store.change(key(id), { $0.expiresAt = at + ttl; $0.cookieAt = at }) else { return }
                        found = renewed
                        mine.current.cookie = cookie(id, secure: secure)
                    }
                    mine.current.id = id
                    mine.current.session = found
                }
            } catch {
                // Not a new session: its cookie would sign the visitor out for good
                ErrorLog.reportNowAndThen(error, at: "reading a session")
                mine.current.isLost = true
                _ = begin([:], secure: secure)
            }
        }
    }

    /// A new session for this request, with a new id.
    private static func begin(_ data: [String: LynValue], secure: Bool) -> String {
        let id = LynCrypto.randomHex(32), at = now
        var fresh = SessionData(csrfToken: LynCrypto.randomHex(32), expiresAt: at + Double(ttl), cookieAt: at)
        fresh.data = data
        mine.current.id = id
        mine.current.session = fresh
        if mine.current.isLost { return id }
        do {
            try store.save(key(id), fresh)
            mine.current.cookie = cookie(id, secure: secure)
        } catch {
            ErrorLog.reportNowAndThen(error, at: "saving a session")
            mine.current.isLost = true
        }
        return id
    }

    private static func ensureActiveId() -> String {
        if active() != nil, let id = mine.current.id { return id }
        return begin([:], secure: mine.current.secure ?? isSecureCookie())
    }

    /// The visitor's session, if there is one.
    private static func active() -> SessionData? {
        guard let id = mine.current.id else { return nil }
        // A request keeps what it read; other code (a test, a job) sees what is there now
        if RequestScope.isActive || mine.current.isLost { return mine.current.session }
        guard let there = try? store.load(key(id)) else { return nil }
        mine.current.session = there
        return there
    }

    /// The token of the session that the visitor has: a page that only shows something starts none.
    static var csrfTokenOfActive: String? { active()?.csrfToken }

    private static func change(_ body: (inout SessionData) -> Void) {
        let id = ensureActiveId()
        if !mine.current.isLost {
            do {
                if let changed = try store.change(key(id), body) {
                    mine.current.session = changed
                    return
                }
                // Another request signed out meanwhile: the rest of this one sees its own change, and nothing is kept
            } catch {
                ErrorLog.reportNowAndThen(error, at: "saving a session")
            }
        }
        if var s = mine.current.session { body(&s); mine.current.session = s }
    }

    public static func id() -> String {
        ensureActiveId()
    }

    public static func put(_ key: String, _ value: LynValue) {
        change { $0.data[key] = value }
    }

    public static func get(_ key: String) -> LynValue? {
        active()?.data[key]
    }

    public static func forget(_ key: String) {
        if get(key) != nil { change { $0.data[key] = nil } }
    }

    public static func flash(_ key: String, _ value: LynValue) {
        change { $0.flash[key] = value }
    }

    public static func pullFlash(_ key: String) -> LynValue? {
        guard active()?.flash[key] != nil else { return nil }
        let pulled = Locked<LynValue?>(nil)
        change { s in pulled.current = s.flash.removeValue(forKey: key) }
        return pulled.current
    }

    public static func csrfToken() -> String {
        _ = ensureActiveId()
        return mine.current.session?.csrfToken ?? ""
    }

    public static func verifyCsrf(_ candidate: String?) -> Bool {
        guard let candidate, !candidate.isEmpty else { return false }
        return LynCrypto.constantTimeEquals(csrfToken(), candidate)
    }

    /// Rotates session ID and CSRF token (called on login & privilege changes, H-11).
    @discardableResult
    public static func regenerate(request: Request? = nil) -> String {
        let data = active()?.data ?? [:]
        end()
        let secure = isSecureCookie(for: request)
        mine.current.isLost = false // (what the visitor had before is over)
        let id = begin(data, secure: secure)
        if mine.current.isLost, let session = mine.current.session {
            spare.current.save(key(id), session)
            mine.current.isLost = false
            mine.current.cookie = cookie(id, secure: secure)
        }
        return id
    }

    /// Invalidates session server-side and expires the cookie (called on logout, H-11).
    public static func invalidate(request: Request? = nil) {
        end()
        mine.current.id = nil
        mine.current.session = nil
        mine.current.cookie = Cookie(
            name: cookieName, value: "", path: "/", maxAge: 0, httpOnly: true, secure: isSecureCookie(for: request), sameSite: "Lax"
        )
    }

    /// Deletes this request's session from the store.
    private static func end() {
        guard let id = mine.current.id, !mine.current.isLost else { return }
        do { try store.delete(key(id)) } catch { ErrorLog.reportNowAndThen(error, at: "ending a session") }
    }

    /// Attaches any pending `Set-Cookie` header to an outgoing response.
    public static func applyPendingCookie(to response: Response) -> Response {
        guard let cookie = mine.current.cookie else { return response }
        mine.current.cookie = nil
        return response.withCookie(cookie)
    }

    public static func sessionExists(_ id: String) -> Bool {
        (try? store.load(key(id))) != nil
    }
}
