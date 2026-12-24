import Foundation

/// Metadata for `@Permission` / `//lyn:permission` attribute on components, pages, endpoints, and RPCs.
public struct PermissionSpec: Sendable, Equatable {
    public let key: String
    public let label: String
    public let group: String
    public let description: String
    public let fallback: String
    public let enforce: Bool

    public init(
        key: String,
        label: String = "",
        group: String = "",
        description: String = "",
        fallback: String = "",
        enforce: Bool = true
    ) {
        self.key = key
        self.label = label
        self.group = group
        self.description = description
        self.fallback = fallback
        self.enforce = enforce
    }
}

/// Where a permission key comes from: markup, a check or an attribute in a function, `Permissions.define`, or the console.
public struct PermissionSource: Sendable, Equatable {
    public var kind: String
    public var tag: String
    public var file: String?
    public var line: Int?

    public init(kind: String, tag: String, file: String? = nil, line: Int? = nil) {
        self.kind = kind
        self.tag = tag
        self.file = file
        self.line = line
    }

    static func found(_ kind: String, _ file: String, _ line: Int) -> PermissionSource {
        let tag = ["jsx_tag": "<tag permission>", "jsx_component": "<Component permission>", "component_attr": "@Permission", "function_attr": "@Permission"][kind] ?? "isAllowed()"
        return PermissionSource(kind: kind, tag: tag, file: file, line: line)
    }

    var json: LynValue {
        var out = OrderedMap([("kind", .string(kind)), ("tag", .string(tag))])
        if let file { out["file"] = .string(file) }
        if let line { out["line"] = .int(Int64(line)) }
        return .object(out)
    }
}

public struct PermissionObjectRecord: Sendable, Equatable {
    public var key: String
    public var label: String
    public var category: String
    public var description: String
    public var isCustom: Bool
    public var sources: [PermissionSource]
}

public struct RoleRecord: Sendable, Equatable {
    public var id: Int
    public var slug: String
    public var name: String
    public var description: String
    public var isSystem: Bool
    public var permissions: [String]
}

public struct UserGroupRecord: Sendable, Equatable {
    public var id: Int
    public var slug: String
    public var name: String
    public var description: String
    public var roleIds: [Int]
    public var memberIds: [String]
}

/// Granular RBAC Permission Objects system matching `phpeir` `Permissions`:
/// - 7 SQL tables (`lyn_permission_objects`, `lyn_roles`, `lyn_role_permissions`,
///   `lyn_user_groups`, `lyn_user_group_members`, `lyn_group_roles`, `lyn_user_roles`) + in-memory fallback
/// - Wildcards (`*`, `prefix.*`, `prefix:*`), OR (`|`, `,`), AND (`allowedAll`)
/// - Auto-discovery from `.lyns` JSX (`<div permission="k">`), `@Permission`, `isAllowed("k")`, `Permissions.define`
/// - Effective Access Inspector (`inspectUser`)
/// - SSR stripping & `<meta name="lyn-permissions">` hydration parity
public enum Permissions {
    static let tables: Set<String> = ["lyn_permission_objects", "lyn_roles", "lyn_role_permissions", "lyn_user_groups", "lyn_user_group_members", "lyn_group_roles", "lyn_user_roles"]

    private struct MemoryStore {
        var active: Bool = false
        var tablesEnsured: Bool = false
        var definedObjects: [String: PermissionObjectRecord] = [:]
        var discoveredObjects: [String: PermissionObjectRecord] = [:]
        var roles: [Int: RoleRecord] = [:]
        var groups: [Int: UserGroupRecord] = [:]
        var userRoles: [ExactText: Set<Int>] = [:]
        var nextRoleId: Int = 1
        var nextGroupId: Int = 1
        var grantedOverride: [String]? = nil
        var customResolver: (@Sendable ([String: LynValue]?) -> [String])? = nil
    }

    private static let store = Locked(MemoryStore())

    public static func reset() {
        store.withLock { $0 = MemoryStore() }
    }

    public static func isActive() -> Bool {
        store.withLock {
            $0.active || !$0.definedObjects.isEmpty || !$0.discoveredObjects.isEmpty || !$0.roles.isEmpty || $0.grantedOverride != nil || $0.customResolver != nil
        }
    }

    public static func grant(_ permissions: [String]?) {
        store.withLock {
            $0.grantedOverride = permissions?.map(normalizeKey)
            if permissions != nil { $0.active = true }
        }
    }

    public static func resolveUsing(_ resolver: (@Sendable ([String: LynValue]?) -> [String])?) {
        store.withLock {
            $0.customResolver = resolver
            if resolver != nil { $0.active = true }
        }
    }

    public static func normalizeKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func isValidCustomKey(_ key: String) -> Bool {
        let k = normalizeKey(key)
        guard !k.isEmpty, k.count <= 189 else { return false }
        guard let rx = try? NSRegularExpression(pattern: "^[a-z0-9][a-z0-9._:*-]{0,188}$") else { return false }
        return rx.firstMatch(in: k, range: NSRange(location: 0, length: (k as NSString).length)) != nil
    }

    public static func splitKeys(_ expr: String) -> [String] {
        expr.split(whereSeparator: { $0 == "|" || $0 == "," })
            .map { normalizeKey(String($0)) }
            .filter { !$0.isEmpty }
    }

    /// Wildcard matching: `*`, exact match, `prefix.*`, `prefix:*`.
    public static func matches(grant rawGrant: String, needed rawNeed: String) -> Bool {
        let g = normalizeKey(rawGrant)
        let n = normalizeKey(rawNeed)
        if g.isEmpty || n.isEmpty { return false }
        if g == "*" || g == n { return true }
        if g.hasSuffix(".*") {
            let prefix = String(g.dropLast()) // includes '.'
            return n.hasPrefix(prefix)
        }
        if g.hasSuffix(":*") {
            let prefix = String(g.dropLast()) // includes ':'
            return n.hasPrefix(prefix)
        }
        return false
    }

    // MARK: - 7 SQL Tables (exact schema parity with phpeir)

    public static func ensureTables() throws {
        guard Db.isConnected() else { return }
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS lyn_permission_objects (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                perm_key VARCHAR(190) NOT NULL UNIQUE,
                label VARCHAR(190) NOT NULL DEFAULT '',
                category VARCHAR(120) NOT NULL DEFAULT 'General',
                description TEXT,
                is_custom INTEGER NOT NULL DEFAULT 1,
                created_at TEXT,
                updated_at TEXT
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS lyn_roles (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                slug VARCHAR(120) NOT NULL UNIQUE,
                name VARCHAR(160) NOT NULL,
                description TEXT,
                is_system INTEGER NOT NULL DEFAULT 0,
                created_at TEXT,
                updated_at TEXT
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS lyn_role_permissions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                role_id INTEGER NOT NULL,
                permission_key VARCHAR(190) NOT NULL,
                UNIQUE(role_id, permission_key)
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS lyn_user_groups (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                slug VARCHAR(120) NOT NULL UNIQUE,
                name VARCHAR(160) NOT NULL,
                description TEXT,
                created_at TEXT,
                updated_at TEXT
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS lyn_user_group_members (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                group_id INTEGER NOT NULL,
                user_id VARCHAR(120) NOT NULL,
                UNIQUE(group_id, user_id)
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS lyn_group_roles (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                group_id INTEGER NOT NULL,
                role_id INTEGER NOT NULL,
                UNIQUE(group_id, role_id)
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS lyn_user_roles (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id VARCHAR(120) NOT NULL,
                role_id INTEGER NOT NULL,
                UNIQUE(user_id, role_id)
            )
        """)
        store.withLock { $0.tablesEnsured = true; $0.active = true }
    }

    // MARK: - Permission Object Definition & Discovery

    public static func define(_ key: String, label: String = "", category: String = "General", description: String = "", isCustom: Bool = false) {
        let rec = record(key, label, category, description, isCustom)
        guard !rec.key.isEmpty else { return }
        remember(rec)
        if Db.isConnected() { try? write(rec) }
    }

    /// Keeps a permission that the console's user made: `define`, but it says when the database can't be written.
    static func save(_ key: String, label: String, category: String, description: String) throws -> PermissionObjectRecord {
        guard isValidCustomKey(key) else {
            throw RpcError("Invalid permission key '\(key.prefix(200))'. Use lowercase letters, numbers, dots, colons, underscores, or hyphens (e.g. 'tasks.delete').", status: 422)
        }
        let rec = record(key, label, category, description, true)
        if Db.isConnected() { try write(rec) }
        remember(rec)
        return rec
    }

    private static func record(_ key: String, _ label: String, _ category: String, _ description: String, _ isCustom: Bool) -> PermissionObjectRecord {
        let key = normalizeKey(key)
        return PermissionObjectRecord(
            key: key, label: label.isEmpty ? humanizeKey(key) : label, category: category.isEmpty ? inferCategory(key) : category,
            description: description, isCustom: isCustom, sources: [source(isCustom)]
        )
    }
    private static func source(_ isCustom: Bool) -> PermissionSource {
        isCustom ? PermissionSource(kind: "custom", tag: "Admin Custom") : PermissionSource(kind: "defined", tag: "Permissions.define()")
    }
    private static func remember(_ rec: PermissionObjectRecord) {
        store.withLock { st in
            st.definedObjects[rec.key] = rec
            st.active = true
        }
    }
    private static func write(_ rec: PermissionObjectRecord) throws {
        try ensureTables()
        try Db.execute(
            "INSERT INTO lyn_permission_objects (perm_key, label, category, description, is_custom, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(perm_key) DO UPDATE SET label=excluded.label, category=excluded.category, description=excluded.description, updated_at=excluded.updated_at",
            [.string(rec.key), .string(rec.label), .string(rec.category), .string(rec.description), .int(rec.isCustom ? 1 : 0), now, now]
        )
    }

    /// Deletes a permission that was defined, and takes it away from every role that has it. False when there was none.
    @discardableResult
    public static func deleteCustomPermission(_ key: String) throws -> Bool {
        let norm = normalizeKey(key)
        let stored = try Db.isConnected() && atOnce {
            try Db.execute("DELETE FROM lyn_role_permissions WHERE permission_key = ?", [.string(norm)])
            return try Db.execute("DELETE FROM lyn_permission_objects WHERE perm_key = ?", [.string(norm)]) > 0
        }
        return store.withLock { st in
            for id in st.roles.keys { st.roles[id]?.permissions.removeAll { $0 == norm } }
            return st.definedObjects.removeValue(forKey: norm) != nil
        } || stored
    }

    /// Scans a `.lyns` project to auto-discover every `<tag permission="...">`, `@Permission(...)`, and `isAllowed(...)`.
    public static func discoverInProject(_ project: LynProject) -> [PermissionObjectRecord] {
        var found: [String: PermissionObjectRecord] = [:]
        for p in project.discoverPermissions() {
            for single in splitKeys(p.key) {
                var rec = found[single] ?? PermissionObjectRecord(
                    key: single,
                    label: humanizeKey(single),
                    category: inferCategory(single),
                    description: "",
                    isCustom: false,
                    sources: []
                )
                let loc = PermissionSource.found(p.kind, project.relativePath(p.file), p.line)
                if !rec.sources.contains(loc) { rec.sources.append(loc) }
                found[single] = rec
            }
        }
        // What @Permission says about its key
        let specs = ComponentRegistry.all().flatMap(\.attributes.permissions) + ServerRegistry.all().flatMap(\.attributes.permissions)
            + project.routes.pages.flatMap(\.attributes.permissions) + project.routes.endpoints.flatMap(\.attributes.permissions)
        for s in specs {
            let key = normalizeKey(s.key)
            guard var rec = found[key] else { continue }
            if !s.label.isEmpty { rec.label = s.label }
            if !s.group.isEmpty { rec.category = s.group }
            if !s.description.isEmpty { rec.description = s.description }
            found[key] = rec
        }
        store.withLock { st in
            st.discoveredObjects = found
            if !found.isEmpty { st.active = true }
        }
        return allPermissionObjects()
    }

    /// Every permission that is known. (`permissionObjects()`, for who has to know that the database can't be read.)
    public static func allPermissionObjects() -> [PermissionObjectRecord] { (try? permissionObjects(stored: true)) ?? (try? permissionObjects(stored: false)) ?? [] }

    /// - stored: also those that are kept in the database
    static func permissionObjects(stored: Bool = true) throws -> [PermissionObjectRecord] {
        var merged: [String: PermissionObjectRecord] = [:]
        store.withLock { st in
            for (k, v) in st.discoveredObjects { merged[k] = v }
            for (k, v) in st.definedObjects {
                if var existing = merged[k] {
                    if !v.label.isEmpty { existing.label = v.label }
                    if !v.category.isEmpty { existing.category = v.category }
                    if !v.description.isEmpty { existing.description = v.description }
                    existing.sources.append(contentsOf: v.sources.filter { !existing.sources.contains($0) })
                    merged[k] = existing
                } else {
                    merged[k] = v
                }
            }
        }
        for row in stored ? try rows("lyn_permission_objects", "perm_key, label, category, description, is_custom", by: "perm_key") : [] {
            let k = normalizeKey(row["perm_key"]?.coercedString ?? "")
            guard !k.isEmpty else { continue }
            let label = row["label"]?.coercedString ?? humanizeKey(k)
            let cat = row["category"]?.coercedString ?? inferCategory(k)
            let desc = row["description"]?.coercedString ?? ""
            let custom = (row["is_custom"]?.intValue ?? 1) != 0
            if var existing = merged[k] {
                existing.label = label.isEmpty ? existing.label : label
                existing.category = cat.isEmpty ? existing.category : cat
                existing.description = desc.isEmpty ? existing.description : desc
                existing.isCustom = custom
                if !existing.sources.contains(source(custom)) { existing.sources.append(source(custom)) }
                merged[k] = existing
            } else {
                merged[k] = PermissionObjectRecord(key: k, label: label, category: cat, description: desc, isCustom: custom, sources: [source(custom)])
            }
        }
        return merged.values.sorted { ($0.category, $0.key) < ($1.category, $1.key) }
    }

    /// The rows of one of the tables above; none when it isn't there yet. Looking makes no table.
    private static func rows(_ table: String, _ columns: String, by order: String) throws -> [[String: LynValue]] {
        guard Db.isConnected(), try Db.connection().hasTable(table) else { return [] }
        return try Db.query("SELECT \(columns) FROM \(table) ORDER BY \(order)")
    }

    // MARK: - Roles & User Groups CRUD

    private static func normalized(_ keys: [String]) -> [String] { Array(Set(keys.flatMap(splitKeys))).sorted() }
    private static var now: LynValue { .string(ISO8601DateFormatter().string(from: Date())) }

    /// Makes a role, or changes the one with this name: a bootstrap file can say at each start which roles there are.
    @discardableResult
    public static func createRole(name: String, slug: String? = nil, description: String = "", permissions: [String] = [], isSystem: Bool = false) throws -> RoleRecord {
        try createRole(name: name, slug: slug, description: description, permissions: permissions, isSystem: isSystem, replace: true)
    }

    static func createRole(name: String, slug: String?, description: String, permissions: [String], isSystem: Bool, replace: Bool) throws -> RoleRecord {
        let slug = slugify(slug.flatMap { $0.isEmpty ? nil : $0 } ?? name)
        let perms = normalized(permissions)
        func taken() -> RpcError { RpcError("There is a role '\(slug)' already", status: 422) }
        if Db.isConnected() {
            try ensureTables()
            return try Db.transaction {
                let id: Int
                if let there = try Db.query("SELECT id FROM lyn_roles WHERE slug = ?", [.string(slug)]).first?["id"]?.intValue {
                    guard replace else { throw taken() }
                    id = there
                    try Db.execute("UPDATE lyn_roles SET name = ?, description = ?, updated_at = ? WHERE id = ?", [.string(name), .string(description), now, .int(Int64(id))])
                } else {
                    id = try Db.insertGetId(
                        "INSERT INTO lyn_roles (slug, name, description, is_system, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
                        [.string(slug), .string(name), .string(description), .int(isSystem ? 1 : 0), now, now]
                    )
                }
                try setRolePermissions(roleId: id, permissions: perms)
                return RoleRecord(id: id, slug: slug, name: name, description: description, isSystem: isSystem, permissions: perms)
            }
        }
        return try store.withLock { st in
            st.active = true
            let there = st.roles.values.first { $0.slug == slug }
            if there != nil && !replace { throw taken() }
            let id = there?.id ?? st.nextRoleId
            if there == nil { st.nextRoleId += 1 }
            let role = RoleRecord(id: id, slug: slug, name: name, description: description, isSystem: there?.isSystem ?? isSystem, permissions: perms)
            st.roles[id] = role
            return role
        }
    }

    @discardableResult
    public static func updateRole(id: Int, name: String, description: String = "", permissions: [String] = [], slug: String? = nil) throws -> RoleRecord {
        let perms = normalized(permissions)
        let slug = slug.flatMap { $0.isEmpty ? nil : slugify($0) }
        func update(_ roles: [RoleRecord]) throws -> RoleRecord {
            guard let old = roles.first(where: { $0.id == id }) else { throw noRole(id) }
            if let slug, roles.contains(where: { $0.slug == slug && $0.id != id }) { throw RpcError("Another role is called '\(slug)'", status: 422) }
            return RoleRecord(id: id, slug: slug ?? old.slug, name: name, description: description, isSystem: old.isSystem, permissions: perms)
        }
        if Db.isConnected() {
            try ensureTables()
            return try Db.transaction {
                let role = try update(roles())
                try Db.execute("UPDATE lyn_roles SET name = ?, slug = ?, description = ?, updated_at = ? WHERE id = ?", [.string(name), .string(role.slug), .string(description), now, .int(Int64(id))])
                try setRolePermissions(roleId: id, permissions: perms)
                return role
            }
        }
        return try store.withLock { st in
            let role = try update(Array(st.roles.values))
            st.roles[id] = role
            return role
        }
    }

    public static func setRolePermissions(roleId: Int, permissions: [String]) throws {
        let perms = normalized(permissions), id = LynValue.int(Int64(roleId))
        try atOnce {
            guard Db.isConnected() else {
                guard store.withLock({ st in st.roles[roleId]?.permissions = perms; return st.roles[roleId] != nil }) else { throw noRole(roleId) }
                return
            }
            if try Db.query("SELECT 1 FROM lyn_roles WHERE id = ?", [id]).isEmpty { throw noRole(roleId) }
            try Db.execute("DELETE FROM lyn_role_permissions WHERE role_id = ?", [id])
            for p in perms { try Db.execute("INSERT OR IGNORE INTO lyn_role_permissions (role_id, permission_key) VALUES (?, ?)", [id, .string(p)]) }
        }
    }

    /// False when there was no such role.
    @discardableResult
    public static func deleteRole(id: Int) throws -> Bool {
        if Db.isConnected() {
            try ensureTables()
            return try Db.transaction {
                for table in ["lyn_role_permissions", "lyn_group_roles", "lyn_user_roles"] { try Db.execute("DELETE FROM \(table) WHERE role_id = ?", [.int(Int64(id))]) }
                return try Db.execute("DELETE FROM lyn_roles WHERE id = ?", [.int(Int64(id))]) > 0
            }
        }
        return store.withLock { st in
            let was = st.roles.removeValue(forKey: id)
            for gid in st.groups.keys {
                st.groups[gid]?.roleIds.removeAll { $0 == id }
            }
            for uid in st.userRoles.keys {
                st.userRoles[uid]?.remove(id)
            }
            return was != nil
        }
    }

    /// The roles; none when the database can't be read. (`roles()` throws then.)
    public static func allRoles() -> [RoleRecord] { (try? roles()) ?? [] }

    static func roles() throws -> [RoleRecord] {
        guard Db.isConnected() else { return store.withLock { $0.roles.values.sorted { $0.id < $1.id } } }
        var permissions: [Int: [String]] = [:]
        for row in try rows("lyn_role_permissions", "role_id, permission_key", by: "permission_key") {
            if let id = row["role_id"]?.intValue, let key = row["permission_key"]?.stringValue { permissions[id, default: []].append(key) }
        }
        return try rows("lyn_roles", "id, slug, name, description, is_system", by: "id").compactMap { row in
            guard let id = row["id"]?.intValue else { return nil }
            func text(_ key: String) -> String { row[key].map { $0.isNull ? "" : $0.coercedString } ?? "" }
            return RoleRecord(id: id, slug: text("slug"), name: text("name"), description: text("description"), isSystem: (row["is_system"]?.intValue ?? 0) != 0, permissions: permissions[id] ?? [])
        }
    }

    private static let changing = NSRecursiveLock()
    /// Runs a change that looks first: all of it happens, or nothing, and nobody else changes what it looked at.
    static func atOnce<T>(_ change: () throws -> T) throws -> T {
        guard Db.isConnected() else { return try changing.withLock(change) }
        try ensureTables()
        return try Db.transaction(change)
    }

    private static func noRole(_ id: Int) -> RpcError { RpcError("Role #\(id) not found.", status: 422) }
    private static func noGroup(_ id: Int) -> RpcError { RpcError("User group #\(id) not found.", status: 422) }

    /// Makes a group, or changes the one with this name, as `createRole` does.
    @discardableResult
    public static func createUserGroup(name: String, slug: String? = nil, description: String = "", roleIds: [Int] = [], memberIds: [String] = []) throws -> UserGroupRecord {
        try createUserGroup(name: name, slug: slug, description: description, roleIds: roleIds, memberIds: memberIds, replace: true)
    }

    static func createUserGroup(name: String, slug: String?, description: String, roleIds: [Int], memberIds: [String], replace: Bool) throws -> UserGroupRecord {
        let slug = slugify(slug.flatMap { $0.isEmpty ? nil : $0 } ?? name)
        func group(_ id: Int) -> UserGroupRecord {
            UserGroupRecord(id: id, slug: slug, name: name, description: description, roleIds: Array(Set(roleIds)).sorted(), memberIds: memberIds.uniqueExactly.sorted())
        }
        func taken() -> RpcError { RpcError("There is a group '\(slug)' already", status: 422) }
        if Db.isConnected() {
            try ensureTables()
            return try Db.transaction {
                try check(roleIds, among: roles().map(\.id))
                let id: Int
                if let there = try Db.query("SELECT id FROM lyn_user_groups WHERE slug = ?", [.string(slug)]).first?["id"]?.intValue {
                    guard replace else { throw taken() }
                    id = there
                    try Db.execute("UPDATE lyn_user_groups SET name = ?, description = ?, updated_at = ? WHERE id = ?", [.string(name), .string(description), now, .int(Int64(id))])
                } else {
                    id = try Db.insertGetId(
                        "INSERT INTO lyn_user_groups (slug, name, description, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
                        [.string(slug), .string(name), .string(description), now, now]
                    )
                }
                try link(group(id))
                return group(id)
            }
        }
        return try store.withLock { st in
            try check(roleIds, among: st.roles.keys)
            st.active = true
            let there = st.groups.values.first { $0.slug == slug }
            if there != nil && !replace { throw taken() }
            let id = there?.id ?? st.nextGroupId
            if there == nil { st.nextGroupId += 1 }
            st.groups[id] = group(id)
            return group(id)
        }
    }

    private static func check(_ roleIds: [Int], among roles: some Sequence<Int>) throws {
        if let unknown = Set(roleIds).subtracting(roles).min() { throw noRole(unknown) }
    }

    /// Writes which roles and members a group has.
    private static func link(_ g: UserGroupRecord) throws {
        let id = LynValue.int(Int64(g.id))
        try Db.execute("DELETE FROM lyn_group_roles WHERE group_id = ?", [id])
        for role in g.roleIds { try Db.execute("INSERT OR IGNORE INTO lyn_group_roles (group_id, role_id) VALUES (?, ?)", [id, .int(Int64(role))]) }
        try Db.execute("DELETE FROM lyn_user_group_members WHERE group_id = ?", [id])
        for user in g.memberIds { try Db.execute("INSERT OR IGNORE INTO lyn_user_group_members (group_id, user_id) VALUES (?, ?)", [id, .string(user)]) }
    }

    @discardableResult
    public static func updateUserGroup(id: Int, name: String, description: String = "", roleIds: [Int] = [], memberIds: [String] = [], slug: String? = nil) throws -> UserGroupRecord {
        let slug = slug.flatMap { $0.isEmpty ? nil : slugify($0) }
        func update(_ groups: [UserGroupRecord], _ roles: some Sequence<Int>) throws -> UserGroupRecord {
            guard let old = groups.first(where: { $0.id == id }) else { throw noGroup(id) }
            if let slug, groups.contains(where: { $0.slug == slug && $0.id != id }) { throw RpcError("Another group is called '\(slug)'", status: 422) }
            try check(roleIds, among: roles)
            return UserGroupRecord(id: id, slug: slug ?? old.slug, name: name, description: description, roleIds: Array(Set(roleIds)).sorted(), memberIds: memberIds.uniqueExactly.sorted())
        }
        if Db.isConnected() {
            try ensureTables()
            return try Db.transaction {
                let group = try update(groups(), roles().map(\.id))
                try Db.execute("UPDATE lyn_user_groups SET name = ?, slug = ?, description = ?, updated_at = ? WHERE id = ?", [.string(name), .string(group.slug), .string(description), now, .int(Int64(id))])
                try link(group)
                return group
            }
        }
        return try store.withLock { st in
            let group = try update(Array(st.groups.values), st.roles.keys)
            st.groups[id] = group
            return group
        }
    }

    public static func assignRoleToGroup(groupId: Int, roleId: Int) throws {
        try atOnce {
            guard try groups().contains(where: { $0.id == groupId }) else { throw noGroup(groupId) }
            try check([roleId], among: roles().map(\.id))
            if Db.isConnected() {
                try Db.execute("INSERT OR IGNORE INTO lyn_group_roles (group_id, role_id) VALUES (?, ?)", [.int(Int64(groupId)), .int(Int64(roleId))])
            } else { store.withLock { st in if st.groups[groupId]?.roleIds.contains(roleId) == false { st.groups[groupId]?.roleIds.append(roleId) } } }
        }
    }

    public static func addUserToGroup(groupId: Int, userId: String) throws {
        try atOnce {
            guard try groups().contains(where: { $0.id == groupId }) else { throw noGroup(groupId) }
            if Db.isConnected() {
                try Db.execute("INSERT OR IGNORE INTO lyn_user_group_members (group_id, user_id) VALUES (?, ?)", [.int(Int64(groupId)), .string(userId)])
            } else { store.withLock { st in if st.groups[groupId]?.memberIds.containsExactly(userId) == false { st.groups[groupId]?.memberIds.append(userId) } } }
        }
    }

    public static func assignRoleToUser(userId: String, roleId: Int) throws {
        try atOnce {
            try check([roleId], among: roles().map(\.id))
            if Db.isConnected() {
                try Db.execute("INSERT OR IGNORE INTO lyn_user_roles (user_id, role_id) VALUES (?, ?)", [.string(userId), .int(Int64(roleId))])
            } else {
                store.withLock { st in
                    st.active = true
                    st.userRoles[ExactText(userId), default: []].insert(roleId)
                }
            }
        }
    }

    /// False when there was no such group.
    @discardableResult
    public static func deleteUserGroup(id: Int) throws -> Bool {
        if Db.isConnected() {
            try ensureTables()
            return try Db.transaction {
                for table in ["lyn_group_roles", "lyn_user_group_members"] { try Db.execute("DELETE FROM \(table) WHERE group_id = ?", [.int(Int64(id))]) }
                return try Db.execute("DELETE FROM lyn_user_groups WHERE id = ?", [.int(Int64(id))]) > 0
            }
        }
        return store.withLock { $0.groups.removeValue(forKey: id) != nil }
    }

    /// The groups; none when the database can't be read. (`groups()` throws then.)
    public static func allGroups() -> [UserGroupRecord] { (try? groups()) ?? [] }

    /// (a role that doesn't exist, in the rows of an earlier version, isn't a group's: another role could get its id later)
    static func groups() throws -> [UserGroupRecord] {
        guard Db.isConnected() else { return store.withLock { $0.groups.values.sorted { $0.id < $1.id } } }
        let known = Set(try roles().map(\.id))
        var roles: [Int: [Int]] = [:], members: [Int: [String]] = [:]
        for row in try rows("lyn_group_roles", "group_id, role_id", by: "role_id") {
            if let id = row["group_id"]?.intValue, let role = row["role_id"]?.intValue, known.contains(role) { roles[id, default: []].append(role) }
        }
        for row in try rows("lyn_user_group_members", "group_id, user_id", by: "user_id") {
            if let id = row["group_id"]?.intValue, let user = row["user_id"]?.coercedString { members[id, default: []].append(user) }
        }
        return try rows("lyn_user_groups", "id, slug, name, description", by: "id").compactMap { row in
            guard let id = row["id"]?.intValue else { return nil }
            func text(_ key: String) -> String { row[key].map { $0.isNull ? "" : $0.coercedString } ?? "" }
            return UserGroupRecord(id: id, slug: text("slug"), name: text("name"), description: text("description"), roleIds: roles[id] ?? [], memberIds: members[id] ?? [])
        }
    }

    /// The roles that a user has by themselves, not through a group.
    private static func ownRoles(_ user: String) throws -> Set<Int> {
        guard Db.isConnected() else { return store.withLock { $0.userRoles[ExactText(user)] ?? [] } }
        guard try Db.connection().hasTable("lyn_user_roles") else { return [] }
        return Set(try Db.query("SELECT role_id FROM lyn_user_roles WHERE user_id = ?", [.string(user)]).compactMap { $0["role_id"]?.intValue })
    }

    // MARK: - Effective Permission Resolution & Checking

    public static func effectivePermissions(for overrideUser: [String: LynValue]? = nil) -> [String] {
        if let granted = store.withLock({ $0.grantedOverride }) {
            return granted
        }
        let user = overrideUser ?? Auth.user()
        if let custom = store.withLock({ $0.customResolver }) {
            return Array(Set(custom(user).map(normalizeKey).filter { !$0.isEmpty })).sorted()
        }
        guard let user else { return [] }

        var perms = Set<String>()
        // 1. Direct `$user["permissions"]` array
        if let arr = user["permissions"]?.arrayValue {
            for p in arr {
                let k = normalizeKey(p.coercedString)
                if !k.isEmpty { perms.insert(k) }
            }
        }

        let uid = user["id"]?.coercedString ?? ""
        let roleSlug = normalizeKey(user["role"]?.coercedString ?? "")
        let roles = allRoles()
        let roleById = Dictionary(uniqueKeysWithValues: roles.map { ($0.id, $0) })
        var matchedRoleIds = Set<Int>()

        // 2. Role matched via user.role slug
        if !roleSlug.isEmpty {
            for r in roles where normalizeKey(r.slug) == roleSlug {
                matchedRoleIds.insert(r.id)
            }
        }

        // 3. Direct user roles & group roles
        if !uid.isEmpty {
            let groups = allGroups()
            for g in groups where g.memberIds.containsExactly(uid) {
                for rid in g.roleIds { matchedRoleIds.insert(rid) }
            }
            matchedRoleIds.formUnion((try? ownRoles(uid)) ?? [])
        }

        for rid in matchedRoleIds {
            if let r = roleById[rid] {
                for p in r.permissions { perms.insert(normalizeKey(p)) }
            }
        }
        return perms.sorted()
    }

    /// Checks whether user has ANY of the keys in an OR expression (`a|b` or `a,b`) with wildcard matching.
    public static func allowed(_ expression: String, user: [String: LynValue]? = nil) -> Bool {
        let needed = splitKeys(expression)
        guard !needed.isEmpty else { return false }
        let grants = effectivePermissions(for: user)
        guard !grants.isEmpty else { return false }
        for n in needed {
            for g in grants {
                if matches(grant: g, needed: n) { return true }
            }
        }
        return false
    }

    /// Checks whether user has ALL specified permissions.
    public static func allowedAll(_ permissions: [String], user: [String: LynValue]? = nil) -> Bool {
        !permissions.isEmpty && permissions.allSatisfy { allowed($0, user: user) }
    }

    public static func check(_ expression: String, user: [String: LynValue]? = nil) -> Bool {
        allowed(expression, user: user)
    }

    /// What a user may do, and which roles and groups give it: `{user, groups, roles, permissions}`, and `check` with a
    /// `testExpr`. An account in the database, or one that only its id is known of.
    public static func inspectUser(userId: String, testExpr: String? = nil) -> LynValue {
        let user = Auth.resolveUser(byId: userId) ?? ["id": .string(userId)]
        return (try? inspection(user, userId, testExpr)) ?? ["user": .object(user), "groups": [], "roles": [], "permissions": []]
    }

    static func inspection(_ user: [String: LynValue], _ userId: String, _ expression: String?) throws -> LynValue {
        let groups = try groups().filter { $0.memberIds.containsExactly(userId) }
        let roles = try roles()
        var sources: [Int: [String]] = [:]
        for g in groups { for id in g.roleIds { sources[id, default: []].append("group: \(g.name)") } }
        for id in try ownRoles(userId) { sources[id, default: []].append("direct assignment") }
        let own = normalizeKey(user["role"]?.coercedString ?? "")
        if !own.isEmpty { for r in roles where normalizeKey(r.slug) == own { sources[r.id, default: []].append("user.role (\(own))") } }

        var out = OrderedMap([
            // (who it is, not all of the row: there may be tokens in it)
            ("user", .object(OrderedMap([("id", user["id"] ?? .string(userId))] + ["name", "email", "role"].compactMap { k in user[k].map { (k, $0) } }))),
            ("groups", .array(groups.map { .object([("id", .int(Int64($0.id))), ("slug", .string($0.slug)), ("name", .string($0.name))]) })),
            ("roles", .array(roles.compactMap { r in
                sources[r.id].map { .object([
                    ("id", .int(Int64(r.id))), ("slug", .string(r.slug)), ("name", .string(r.name)), ("sources", .array($0.map { .string($0) })),
                    ("permissions", .array(r.permissions.map { .string($0) }))
                ]) }
            })),
            ("permissions", .array(effectivePermissions(for: user).map { .string($0) }))
        ])
        if let key = expression?.trimmingCharacters(in: .whitespaces), !key.isEmpty {
            out["check"] = .object([("key", .string(key)), ("allowed", .bool(allowed(key, user: user)))])
        }
        return .object(out)
    }

    private static func humanizeKey(_ key: String) -> String {
        key.replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: ":", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }

    private static func inferCategory(_ key: String) -> String {
        if let sep = key.firstIndex(where: { $0 == "." || $0 == ":" }) {
            return String(key[..<sep]).capitalized
        }
        return "General"
    }

    /// The name in a role's or group's address: small letters, digits and `-`. One without any gets a name from its hash,
    /// so two of them (管理, 店員) aren't the same.
    static func slugify(_ raw: String) -> String {
        let lower = raw.lowercased()
        var out = ""
        var prevDash = false
        for ch in lower {
            if (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") {
                out.append(ch)
                prevDash = false
            } else if !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return out.isEmpty ? "custom-" + LynCrypto.sha256Hex(raw).prefix(8) : out
    }
}

/// Global permission helpers matching `phpeir` `isAllowed()` / `is_allowed()`.
public func isAllowed(_ key: String) -> Bool { Permissions.allowed(key) }
public func is_allowed(_ key: String) -> Bool { Permissions.allowed(key) }
