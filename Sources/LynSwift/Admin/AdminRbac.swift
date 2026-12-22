import Foundation

/// Access Control: permissions, roles, groups, and what one user may do.
extension AdminPanel {
    /// The permission to manage roles, for somebody who is no admin.
    public static let rbacAbility = "admin.rbac"

    /// What the caller may change. Getting into the console isn't enough for it: a support account could give itself every
    /// permission. Who has no full access can't give, take away or edit what they don't hold themselves.
    struct RbacAccess {
        let user: [String: LynValue]?
        let full: Bool

        func require(_ permissions: [String]) throws {
            for key in full ? [] : permissions.flatMap(Permissions.splitKeys) where !Permissions.allowed(key, user: user) {
                throw RpcError("This needs the '\(key)' permission, which your account doesn't have.", status: 403)
            }
        }
        func require(roles ids: [Int]) throws {
            if full { return }
            let roles = Permissions.allRoles().filter { ids.contains($0.id) }
            try require(roles.flatMap(\.permissions))
        }
        func require(group id: Int) throws {
            if let group = full ? nil : Permissions.allGroups().first(where: { $0.id == id }) { try require(roles: group.roleIds) }
        }
    }

    func rbacAccess(_ user: [String: LynValue]?) throws -> RbacAccess {
        // The developer without a sign-in, or somebody that the app's own guard let in and doesn't name
        guard let user else { return RbacAccess(user: nil, full: true) }
        // `authenticate` vouches for its users when it doesn't tell them apart by role
        let isVouched = config.authenticate != nil && ability == nil && config.guardFn == nil && (user["role"]?.stringValue ?? "").isEmpty
        let full = isVouched || isAdministrator(user)
        guard full || Permissions.allowed(Self.rbacAbility, user: user) else {
            throw RpcError("Access Control is for administrators and accounts with the '\(Self.rbacAbility)' permission.", status: 403)
        }
        return RbacAccess(user: user, full: full)
    }

    func rbac(_ access: RbacAccess) throws -> LynValue {
        if let project { _ = Permissions.discoverInProject(project) }
        let roles = Permissions.allRoles(), groups = Permissions.allGroups()
        return [
            "ok": true, "dbAvailable": .bool(Db.isConnected()),
            "permissions": .array(Permissions.allPermissionObjects().map { p in
                .object([("key", .string(p.key)), ("label", .string(p.label)), ("category", .string(p.category)), ("description", .string(p.description)), ("isCustom", .bool(p.isCustom)), ("sources", .array(p.sources.map(\.json)))])
            }),
            "roles": .array(roles.map { Self.json($0, groups) }), "groups": .array(groups.map { Self.json($0, roles) }),
            "users": .array(Auth.impersonatableAccounts(limit: 200).map { u in
                let id = u["id"]?.coercedString ?? ""
                func text(_ key: String) -> String? { u[key].flatMap { $0.isNull ? nil : $0.coercedString } }
                return ["id": .string(id), "name": .string(text("name") ?? text("email") ?? "#\(id)"), "email": .string(text("email") ?? ""), "role": .string(text("role") ?? "")]
            })
        ]
    }

    private static func ids(_ list: [Int]) -> LynValue { .array(list.map { .int(Int64($0)) }) }
    private static func texts(_ list: [String]) -> LynValue { .array(list.map { .string($0) }) }

    private static func json(_ r: RoleRecord, _ groups: [UserGroupRecord]) -> LynValue {
        let mine = groups.filter { $0.roleIds.contains(r.id) }.map(\.id)
        return .object([
            ("id", .int(Int64(r.id))), ("slug", .string(r.slug)), ("name", .string(r.name)), ("description", .string(r.description)), ("isSystem", .bool(r.isSystem)),
            ("permissions", texts(r.permissions)), ("permissionCount", .int(Int64(r.permissions.count))), ("groupIds", ids(mine)), ("groupCount", .int(Int64(mine.count)))
        ])
    }

    private static func json(_ g: UserGroupRecord, _ roles: [RoleRecord]) -> LynValue {
        let mine = roles.filter { g.roleIds.contains($0.id) }
        return .object([
            ("id", .int(Int64(g.id))), ("slug", .string(g.slug)), ("name", .string(g.name)), ("description", .string(g.description)), ("roleIds", ids(g.roleIds)),
            ("roles", .array(mine.map { ["id": .int(Int64($0.id)), "slug": .string($0.slug), "name": .string($0.name), "permissionCount": .int(Int64($0.permissions.count))] })),
            ("memberIds", texts(g.memberIds)), ("memberCount", .int(Int64(g.memberIds.count))), ("effectivePermissions", texts(Array(Set(mine.flatMap(\.permissions))).sorted()))
        ])
    }

    /// Runs `save` for a POST and `delete` for a DELETE, whose id can be in the query too.
    private func change(_ request: Request, save: (JsonBody) throws -> (String, LynValue), delete: (JsonBody) throws -> Bool) throws -> Response {
        switch request.method {
        case "POST": return Response.json(.object([("ok", true), try save(JsonBody(request, required: true))]))
        case "DELETE":
            let body = try JsonBody(request)
            return Response.json(["ok": true, "deleted": .bool(try delete(body.isEmpty ? JsonBody(request.query) : body))])
        default: return notAllowed("POST, DELETE")
        }
    }

    private func id(_ body: JsonBody) throws -> Int? { try body.rowId().map { Int($0) } }
    private func name(_ body: JsonBody, _ what: String) throws -> String {
        let name = try body.trimmed("name")
        if name.isEmpty { throw RpcError("\(what) name is required.", status: 422) }
        return name
    }

    func changePermissions(_ request: Request, _ access: RbacAccess) throws -> Response {
        try change(request) { body in
            let key = try body.trimmed("key")
            let (label, category, description) = (try body.trimmed("label"), try body.trimmed("category"), try body.trimmed("description"))
            if !Permissions.splitKeys(key).isEmpty { try access.require([key]) }
            let p = try Permissions.save(key, label: label, category: category, description: description)
            return ("permission", ["key": .string(p.key), "label": .string(p.label), "category": .string(p.category), "description": .string(p.description), "isCustom": true])
        } delete: { body in
            let key = try body.trimmed("key")
            if key.isEmpty { throw RpcError("Permission key is required", status: 400) }
            try access.require([key]) // (it is taken away from every role that has it)
            return try Permissions.deleteCustomPermission(key)
        }
    }

    func changeRoles(_ request: Request, _ access: RbacAccess) throws -> Response {
        try change(request) { body in
            let (id, name, slug, description, permissions) = (try id(body), try name(body, "Role"), try body.trimmed("slug"), try body.trimmed("description"), try body.texts("permissions"))
            try access.require(permissions)
            let role: RoleRecord
            if let id {
                try access.require(roles: [id])
                role = try Permissions.updateRole(id: id, name: name, description: description, permissions: permissions, slug: slug)
            } else {
                role = try Permissions.createRole(name: name, slug: slug, description: description, permissions: permissions, isSystem: false, replace: false)
            }
            return ("role", Self.json(role, Permissions.allGroups()))
        } delete: { body in
            guard let id = try id(body) else { throw RpcError("Role id is required", status: 400) }
            try access.require(roles: [id])
            return try Permissions.deleteRole(id: id)
        }
    }

    func changeGroups(_ request: Request, _ access: RbacAccess) throws -> Response {
        try change(request) { body in
            let (id, name, slug, description) = (try id(body), try name(body, "User group"), try body.trimmed("slug"), try body.trimmed("description"))
            let roles = try body.rowIds("roleIds").map { Int($0) }
            let members = try body.texts("memberIds").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            try access.require(roles: roles)
            if let id { try access.require(group: id) }
            // (somebody who was in the group and whose account is gone can stay: the page sends the whole list)
            let known = Permissions.allGroups().first { $0.id == id }?.memberIds ?? []
            if let nobody = Auth.hasTable && Auth.isFromTable ? members.first(where: { !known.contains($0) && Auth.row(id: .string($0)) == nil }) : nil {
                throw RpcError("No user has the id \(nobody.prefix(200))", status: 422)
            }
            let group = try id.map { try Permissions.updateUserGroup(id: $0, name: name, description: description, roleIds: roles, memberIds: members, slug: slug) }
                ?? Permissions.createUserGroup(name: name, slug: slug, description: description, roleIds: roles, memberIds: members, replace: false)
            return ("group", Self.json(group, Permissions.allRoles()))
        } delete: { body in
            guard let id = try id(body) else { throw RpcError("User group id is required", status: 400) }
            try access.require(group: id)
            return try Permissions.deleteUserGroup(id: id)
        }
    }

    func inspect(_ request: Request) throws -> LynValue {
        let id = (request.query["userId"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty { throw RpcError("Specify userId", status: 400) }
        let account = Auth.account(id: id)
        let found = Permissions.inspect(account ?? ["id": .string(id)], id, request.query["check"])
        // Without a list of accounts, a user is who some group or role knows
        if account == nil && (Auth.hasTable || (found["groups"]?.arrayValue ?? []).isEmpty && (found["roles"]?.arrayValue ?? []).isEmpty) {
            throw RpcError("No user has the id \(id.prefix(200))", status: 404)
        }
        return .object([("ok", true)] + (found.objectValue ?? OrderedMap()).map { ($0.0, $0.1) })
    }
}
