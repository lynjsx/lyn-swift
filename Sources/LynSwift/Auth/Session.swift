import Foundation

/// Server-side session & CSRF manager with H-11 hardened cookies:
/// - `HttpOnly`, `SameSite=Lax`, `Secure` automatically in production/HTTPS (overridable via `SESSION_SECURE_COOKIE=false`)
/// - Session ID and CSRF token rotated on login (`regenerate()`)
/// - Server-side invalidation on logout (`invalidate()`)
public enum Session {
    public static let cookieName = "lyn_session"
    public static let defaultTtlSeconds = 7200

    public struct Record: Sendable {
        public var id: String
        public var data: [String: LynValue]
        public var flash: [String: LynValue]
        public var csrfToken: String
        public var expiresAt: TimeInterval
        /// When the browser last got the cookie, which expires there by itself
        var cookieAt: TimeInterval = Date().timeIntervalSince1970
    }

    private struct Store {
        var sessions: [String: Record] = [:]
        var secureCookieOverride: Bool?
        var ttl = Session.defaultTtlSeconds
    }

    private static let store = Locked(Store())
    /// This request's session, and the cookie its response sets
    private static let mine = PerRequest<(activeId: String?, pendingCookie: Cookie?)>((nil, nil))

    public static func reset() {
        store.withLock { $0 = Store() }
        mine.clear()
    }

    /// How long a session lasts after its last use: 2 hours, unless you say otherwise.
    public static func configure(ttlSeconds: Int) {
        store.withLock { $0.ttl = max(1, ttlSeconds) }
    }

    private static func cookie(_ id: String, _ ttl: Int, secure: Bool) -> Cookie {
        Cookie(name: cookieName, value: id, path: "/", maxAge: ttl, httpOnly: true, secure: secure, sameSite: "Lax")
    }

    public static func configureSecureCookie(_ secure: Bool?) {
        store.withLock { $0.secureCookieOverride = secure }
    }

    /// Determines whether session cookies carry the `Secure` attribute (H-11).
    public static func isSecureCookie(for request: Request? = nil) -> Bool {
        if let ov = store.withLock({ $0.secureCookieOverride }) { return ov }
        if let envVal = Env.get("SESSION_SECURE_COOKIE")?.trimmingCharacters(in: .whitespaces).lowercased(), !envVal.isEmpty {
            return envVal == "true" || envVal == "1" || envVal == "yes"
        }
        if Env.isProduction() { return true }
        return request?.isSecure() ?? false
    }

    /// Loads or starts a session from an incoming HTTP request cookie.
    @discardableResult
    public static func start(from request: Request) -> String {
        let now = Date().timeIntervalSince1970
        let incomingId = request.cookie(cookieName)
        let secure = isSecureCookie(for: request)
        return store.withLock { st in
            // Prune expired sessions lazily
            if st.sessions.count > 1000 {
                st.sessions = st.sessions.filter { $0.value.expiresAt > now }
            }
            if let sid = incomingId, var rec = st.sessions[sid], rec.expiresAt > now {
                rec.expiresAt = now + Double(st.ttl)
                mine.current.activeId = sid
                // The browser's cookie goes on with the session, now and then
                let renew = now - rec.cookieAt > Double(st.ttl) / 12
                mine.current.pendingCookie = renew ? cookie(sid, st.ttl, secure: secure) : nil
                if renew { rec.cookieAt = now }
                st.sessions[sid] = rec
                return sid
            }
            let newId = LynCrypto.randomHex(32)
            let rec = Record(
                id: newId,
                data: [:],
                flash: [:],
                csrfToken: LynCrypto.randomHex(32),
                expiresAt: now + Double(st.ttl)
            )
            st.sessions[newId] = rec
            mine.current.activeId = newId
            mine.current.pendingCookie = cookie(newId, st.ttl, secure: secure)
            return newId
        }
    }

    private static func ensureActiveId() -> String {
        let now = Date().timeIntervalSince1970
        let secure = isSecureCookie()
        return store.withLock { st in
            if let id = mine.current.activeId, let rec = st.sessions[id], rec.expiresAt > now {
                return id
            }
            let newId = LynCrypto.randomHex(32)
            st.sessions[newId] = Record(
                id: newId,
                data: [:],
                flash: [:],
                csrfToken: LynCrypto.randomHex(32),
                expiresAt: now + Double(st.ttl)
            )
            mine.current.activeId = newId
            mine.current.pendingCookie = cookie(newId, st.ttl, secure: secure)
            return newId
        }
    }

    public static func id() -> String {
        ensureActiveId()
    }

    public static func put(_ key: String, _ value: LynValue) {
        let sid = ensureActiveId()
        store.withLock { st in
            st.sessions[sid]?.data[key] = value
        }
    }

    public static func get(_ key: String) -> LynValue? {
        let sid = ensureActiveId()
        return store.withLock { $0.sessions[sid]?.data[key] }
    }

    public static func forget(_ key: String) {
        let sid = ensureActiveId()
        store.withLock { _ = $0.sessions[sid]?.data.removeValue(forKey: key) }
    }

    public static func flash(_ key: String, _ value: LynValue) {
        let sid = ensureActiveId()
        store.withLock { $0.sessions[sid]?.flash[key] = value }
    }

    public static func pullFlash(_ key: String) -> LynValue? {
        let sid = ensureActiveId()
        return store.withLock { $0.sessions[sid]?.flash.removeValue(forKey: key) }
    }

    public static func csrfToken() -> String {
        let sid = ensureActiveId()
        return store.withLock { $0.sessions[sid]?.csrfToken ?? "" }
    }

    public static func verifyCsrf(_ candidate: String?) -> Bool {
        guard let candidate, !candidate.isEmpty else { return false }
        return LynCrypto.constantTimeEquals(csrfToken(), candidate)
    }

    /// Rotates session ID and CSRF token (called on login & privilege changes, H-11).
    @discardableResult
    public static func regenerate(request: Request? = nil) -> String {
        let oldId = ensureActiveId()
        let now = Date().timeIntervalSince1970
        let secure = isSecureCookie(for: request)
        return store.withLock { st in
            let oldData = st.sessions.removeValue(forKey: oldId)?.data ?? [:]
            let newId = LynCrypto.randomHex(32)
            st.sessions[newId] = Record(
                id: newId,
                data: oldData,
                flash: [:],
                csrfToken: LynCrypto.randomHex(32),
                expiresAt: now + Double(st.ttl)
            )
            mine.current.activeId = newId
            mine.current.pendingCookie = cookie(newId, st.ttl, secure: secure)
            return newId
        }
    }

    /// Invalidates session server-side and expires the cookie (called on logout, H-11).
    public static func invalidate(request: Request? = nil) {
        let secure = isSecureCookie(for: request)
        store.withLock { st in
            if let oldId = mine.current.activeId {
                st.sessions.removeValue(forKey: oldId)
            }
            mine.current.activeId = nil
            mine.current.pendingCookie = Cookie(
                name: cookieName,
                value: "",
                path: "/",
                maxAge: 0,
                httpOnly: true,
                secure: secure,
                sameSite: "Lax"
            )
        }
    }

    /// Attaches any pending `Set-Cookie` header to an outgoing response.
    public static func applyPendingCookie(to response: Response) -> Response {
        guard let cookie = { () -> Cookie? in
            let c = mine.current.pendingCookie
            mine.current.pendingCookie = nil
            return c
        }() else {
            return response
        }
        return response.withCookie(cookie)
    }

    public static func sessionExists(_ id: String) -> Bool {
        let now = Date().timeIntervalSince1970
        return store.withLock { ($0.sessions[id]?.expiresAt ?? 0) > now }
    }
}
