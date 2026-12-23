import Foundation

/// Signing in at the console: with the password from the environment, an account of the table `users`, or the app's own
/// `authenticate`; and, while developing, with one click at this computer. It signs nobody in to the app itself.
extension AdminPanel {
    /// What the session signed in with (see `mark`): when that changes, the session is over
    private static let markKey = sessionAuthKey + "_mark"
    /// Values of `users.role` that make an administrator
    static let adminRoles = ["admin", "super", "superadmin", "super_admin", "owner"]

    /// Who signed in at the console, as their account is now. Nil, and forgotten, when what they signed in with isn't good
    /// any more: the password changed, the account is gone or no administrator's, or a quick sign-in is used from elsewhere.
    func consoleUser(_ request: Request) -> [String: LynValue]? {
        guard let stored = Session.get(Self.sessionAuthKey)?.dictionaryValue else { return nil }
        if let user = current(stored, Session.get(Self.markKey)?.stringValue, request) { return user }
        // (when the accounts can't be read just now, it may be good again in a moment)
        if (try? Auth.accounts(limit: 1)) != nil { forgetSignIn() }
        return nil
    }

    private func current(_ stored: [String: LynValue], _ mark: String?, _ request: Request) -> [String: LynValue]? {
        // (without a mark it is an authenticator's, whose users only the app knows)
        guard let mark else { return config.authenticate != nil ? stored : nil }
        let parts = mark.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        switch parts[0] {
        case "env" where parts.count == 3:
            return LynCrypto.constantTimeEquals(mark, Self.environmentMark(salt: parts[1])) ? stored : nil
        case "account", "quick":
            if parts[0] == "quick" && !mayQuickSignIn(request) { return nil }
            guard let id = stored["id"], let account = Auth.row(id: id) ?? (parts[0] == "quick" ? Auth.account(id: id.coercedString) : nil),
                  ability != nil || isAdministrator(account), LynCrypto.constantTimeEquals(mark, Self.accountMark(parts[0], account)) else { return nil }
            return Auth.stripPassword(account)
        default: return nil
        }
    }

    private static func accountMark(_ kind: String, _ account: [String: LynValue]) -> String {
        "\(kind):" + LynCrypto.sha256Hex("lyn-admin|\(account[Auth.passwordColumn]?.coercedString ?? "")").prefix(32)
    }

    private static let lastMark = Locked<(key: String, mark: String)?>(nil)

    /// Tells one set of LYN_ADMIN_* from another without keeping them in the session. Salted and slow, because
    /// LYN_ADMIN_PASSWORD is the password itself: who can read the sessions must not be able to guess it quickly.
    private static func environmentMark(salt: String) -> String {
        let secret = "\(environmentUser)|\(environment("PASSWORD_HASH") ?? environment("PASSWORD") ?? "")"
        let key = LynCrypto.sha256Hex("\(salt)|\(secret)")
        if let last = lastMark.current, last.key == key { return last.mark } // (each request asks)
        let mark = "env:\(salt):" + LynCrypto.hexEncode(LynCrypto.pbkdf2SHA256(password: secret, salt: Data(salt.utf8), iterations: 20_000, keyLength: 16))
        lastMark.current = (key, mark)
        return mark
    }

    private static var environmentUser: String { environment("EMAIL") ?? environment("USER") ?? "admin" }

    func isAdministrator(_ user: [String: LynValue]) -> Bool {
        Self.adminRoles.contains((user["role"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased())
            || Permissions.allowed("*", user: user) || Auth.can("admin", user: user)
    }

    /// Who somebody is, for the page: not all that is known of them.
    static func shown(_ user: [String: LynValue]) -> LynValue {
        .object([("id", (user["id"] ?? .null).pageSafe)] + ["name", "email", "role"].map { key in
            let value = user[key] ?? (key == "name" ? user["email"] ?? .null : .null)
            return (key, value.isNull ? .null : .string(value.coercedString))
        })
    }

    private func forgetSignIn() {
        Session.forget(Self.sessionAuthKey)
        Session.forget(Self.markKey)
    }

    private func signedIn(_ user: [String: LynValue], mark: String?, _ request: Request) -> Response {
        let user = Auth.stripPassword(user)
        Session.regenerate(request: request)
        Session.put(Self.sessionAuthKey, .object(user))
        if let mark { Session.put(Self.markKey, .string(mark)) } else { Session.forget(Self.markKey) }
        return Response.json(["ok": true, "user": Self.shown(user)])
    }

    // MARK: With a password

    func signIn(_ request: Request) throws -> Response {
        func tooMany(_ seconds: Int) -> Response { error("Too many login attempts. Try again in \(seconds)s.", 429, headers: [("Retry-After", "\(seconds)")]) }
        let address = RateLimiter.addressKey(request.clientIp())
        let mine = RateLimiter.attempt(key: "lyn_admin_login:\(address)", maxAttempts: 10, decaySeconds: 60)
        if !mine.allowed { return tooMany(mine.retryAfter) }
        let body = try JsonBody(request)
        let name = try body.trimmed(["email", "username", "identity"].first(where: body.has) ?? "email")
        let password = try body.text("password")
        guard !name.isEmpty, !password.isEmpty else { return error("Email/username and password are required.", 422) }
        // Per account too: many addresses could guess one password between them. An address that signed in to the account
        // before isn't held up by the others, so they can't lock its owner out
        let account = LynCrypto.sha256Hex(name.lowercased())
        let bucket = "lyn_admin_login_account:\(account)", known = "lyn_admin_login_known:\(account):\(address)"
        if RateLimiter.hits(key: known) == 0 {
            let all = RateLimiter.attempt(key: bucket, maxAttempts: 20, decaySeconds: 300)
            if !all.allowed { return tooMany(all.retryAfter) }
        }
        guard try config.authenticate != nil || Self.hasPassword || Self.reading({ try Auth.checkedTable() }) else {
            return error("Nobody can sign in: make the table users, set LYN_ADMIN_PASSWORD_HASH, or pass authenticate: to AdminPanelConfig.", 400)
        }

        let user: [String: LynValue], mark: String?
        if let given = config.authenticate?(name, password, request) {
            (user, mark) = (given, nil)
        } else if Self.isEnvironmentPassword(name, password) {
            let who = Self.environmentUser
            (user, mark) = (["id": "env-admin", "name": .string(who), "email": .string(who), "role": "admin"], Self.environmentMark(salt: LynCrypto.randomHex(8)))
        } else if config.authenticate == nil, let row = try Self.account(name, password) {
            if ability == nil && !isAdministrator(row) {
                return error("This account isn't an administrator's (a role of \(Self.adminRoles.joined(separator: ", "))). To let others in, pass ability: to AdminPanelConfig.", 403)
            }
            (user, mark) = (row, Self.accountMark("account", row))
        } else {
            return error("Invalid email/username or password.", 401)
        }
        if let ability, !Auth.can(ability, user: user) { return error("Account does not have the required '\(ability)' permission.", 403) }
        // (the address's count stays: signing in to an account of one's own must not buy more guesses at another)
        RateLimiter.clear(key: bucket)
        _ = RateLimiter.attempt(key: known, maxAttempts: .max, decaySeconds: 30 * 86_400)
        return signedIn(user, mark: mark, request)
    }

    /// Addresses are kept in small letters most of the time, and typed as they come.
    private static func account(_ name: String, _ password: String) throws -> [String: LynValue]? {
        _ = try reading { try Auth.accounts(limit: 1) } // (a database that can't be read isn't a wrong password)
        let small = name.lowercased()
        return Auth.verified(identifier: small, password: password) ?? (small == name ? nil : Auth.verified(identifier: name, password: password))
    }

    private static func isEnvironmentPassword(_ name: String, _ password: String) -> Bool {
        let isUser = LynCrypto.constantTimeEquals(name.lowercased(), environmentUser.lowercased())
        if let hash = environment("PASSWORD_HASH") { return LynCrypto.verifyPassword(password, against: hash) && isUser }
        if let plain = environment("PASSWORD") { return LynCrypto.constantTimeEquals(password, plain) && isUser }
        return false
    }

    func signOut(_ request: Request) -> Response {
        forgetSignIn()
        Auth.enterConsole(as: nil)
        Auth.logout(request: request)
        return Response.json(["ok": true])
    }

    // MARK: With one click, at this computer

    /// The quick sign-in asks for no password, so it is only for the developer at this computer: while developing, when
    /// nothing else decides who gets in, and for a request to a name of this computer. A name in `allowedHosts` doesn't
    /// count: it may be a tunnel's.
    private func mayQuickSignIn(_ request: Request) -> Bool { isDevelopersOnly && request.isLocal }

    /// The administrators among the accounts, when this request may sign in as one of them.
    private func quickAccounts(_ request: Request) -> [[String: LynValue]] {
        guard mayQuickSignIn(request) else { return [] }
        let admins = Auth.impersonatableAccounts(limit: 1000).filter { Self.adminRoles.contains(($0["role"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased()) }
        return Array(admins.prefix(50))
    }

    func quickSignIn(_ request: Request) throws -> Response {
        guard mayQuickSignIn(request) else { return error("Quick admin picker is only available on localhost in development", 403) }
        guard let id = try JsonBody(request).id()?.coercedString else { return error("Specify an admin account id", 422) }
        _ = try Self.reading { try Auth.accounts(limit: 1) }
        guard let picked = quickAccounts(request).first(where: { $0["id"]?.coercedString == id }) else {
            return error("Admin account not found or does not have an admin role", 403)
        }
        return signedIn(picked, mark: Self.accountMark("quick", Auth.row(id: picked["id"] ?? .null) ?? picked), request)
    }

    func signInPage(_ request: Request) -> String {
        var login = OrderedMap([
            ("studioUrl", config.studioUrl.flatMap { $0.isEmpty ? nil : .string($0) } ?? .null),
            ("devAccounts", .array(quickAccounts(request).map { account in
                .object([("id", .string(account["id"]?.coercedString ?? ""))] + ["name", "email", "role"].map { key in
                    (key, account[key].flatMap { $0.isNull ? nil : .string($0.coercedString) } ?? .null)
                })
            }))
        ])
        // The developer, but at a name such as myapp.test: the quick sign-in works for them at localhost
        if isDevelopersOnly, LocalVisitor.isLocal(request), !LocalVisitor.asksForThisComputer(request), Auth.hasTable { login["openAtLocalhost"] = true }
        return SharedPages.signIn(prefix: prefix, title: title, login: .object(login))
    }
}
