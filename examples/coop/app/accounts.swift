import LynSwift

/// Who a visitor can be with one click, to see what each role may do.
let demoPeople = [
    Demo(name: "Elena Santos", role: "Board Chair", email: "elena@coop.local"),
    Demo(name: "Marco Reyes", role: "Loan Officer", email: "marco@coop.local"),
    Demo(name: "Carla Mendoza", role: "Regular Member", email: "carla@coop.local"),
    Demo(name: "Sofia Cruz", role: "Store Clerk & Petty Cash", email: "sofia@coop.local"),
    Demo(name: "David Lim", role: "Treasurer & Accountant", email: "david@coop.local"),
    Demo(name: "Ramon Torres", role: "Board Director", email: "ramon@coop.local")
]

func configureAuth() {
    Auth.configure(
        table: "members", passwordColumn: "passwordHash", identifierColumn: "email", loginRedirect: "/login",
        userLoader: { idOrEmail in (try? Store.all(Member.self))?.first { String($0.id) == idOrEmail || $0.email == idOrEmail.lowercased() }.map { account($0, hash: true) } },
        accountsLoader: { limit in ((try? Store.all(Member.self)) ?? []).prefix(limit).map { account($0) } },
        sessionUserResolver: {
            if let id = Session.get("coop_member_id")?.intValue { return (try? Store.find(id, as: Member.self)).map { account($0) } }
            // In the demo a visitor is the chair of the board, until they sign out
            if Env.isProduction() || Session.get("coop_signed_out")?.boolValue == true { return nil }
            return (try? Store.find(1, as: Member.self)).map { account($0) }
        }
    )
}

private func account(_ m: Member, hash: Bool = false) -> [String: LynValue] {
    var out: [String: LynValue] = ["id": .int(Int64(m.id)), "name": .string(m.name), "email": .string(m.email), "role": .string(m.role), "status": .string(m.status)]
    if hash { out["passwordHash"] = .string(m.passwordHash) }
    return out
}

/// nil: signed out.
func startSession(_ id: Int?) {
    Session.regenerate()
    for key in [Auth.sessionUserKey, Auth.impersonateKey, "coop_member_id", "coop_signed_out"] { Session.forget(key) }
    if let id { Session.put("coop_member_id", .int(Int64(id))) } else { Session.put("coop_signed_out", .bool(true)) }
}

// MARK: Who asks

func currentMember() throws -> Member? { try Auth.user()?["id"]?.intValue.map { try Store.find($0) } }

func activeMember() throws -> Member {
    guard let m = try currentMember() else { throw RpcError("Please sign in first.", status: 401) }
    guard m.isActive else { throw RpcError("Your membership is awaiting approval.", status: 403) }
    return m
}
func staffMember() throws -> Member {
    let m = try activeMember()
    guard m.isStaff else { throw RpcError("Staff/Director permission required.", status: 403) }
    return m
}
func director() throws -> Member {
    let m = try activeMember()
    guard m.isDirector else { throw RpcError("Board Director role required.", status: 403) }
    return m
}

/// For the portal's pages: who isn't a member yet goes to where they can become one.
func viewer() throws -> Viewer {
    guard let m = try currentMember() else { try Page.redirect("/login") }
    if !m.isActive { try Page.redirect("/pending") }
    return Viewer(id: m.id, name: m.name, email: m.email, isStaff: m.isStaff, isDirector: m.isDirector)
}
