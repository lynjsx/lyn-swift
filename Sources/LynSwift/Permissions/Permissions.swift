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

public struct PermissionObjectRecord: Sendable, Equatable {
    public var key: String
    public var label: String
    public var category: String
    public var description: String
    public var isCustom: Bool
    public var sources: [String]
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
    private struct MemoryStore {
        var active: Bool = false
        var tablesEnsured: Bool = false
        var definedObjects: [String: PermissionObjectRecord] = [:]
        var discoveredObjects: [String: PermissionObjectRecord] = [:]
        var roles: [Int: RoleRecord] = [:]
        var groups: [Int: UserGroupRecord] = [:]
        var userRoles: [String: Set<Int>] = [:]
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
        let norm = normalizeKey(key)
        guard !norm.isEmpty else { return }
        let rec = PermissionObjectRecord(
            key: norm,
            label: label.isEmpty ? humanizeKey(norm) : label,
            category: category.isEmpty ? inferCategory(norm) : category,
            description: description,
            isCustom: isCustom,
            sources: ["defined"]
        )
        store.withLock { st in
            st.definedObjects[norm] = rec
            st.active = true
        }
        if Db.isConnected() {
            try? ensureTables()
            let now = ISO8601DateFormatter().string(from: Date())
            _ = try? Db.execute(
                "INSERT INTO lyn_permission_objects (perm_key, label, category, description, is_custom, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(perm_key) DO UPDATE SET label=excluded.label, category=excluded.category, description=excluded.description, updated_at=excluded.updated_at",
                [.string(norm), .string(rec.label), .string(rec.category), .string(rec.description), .int(isCustom ? 1 : 0), .string(now), .string(now)]
            )
        }
    }

    public static func deleteCustomPermission(_ key: String) {
        let norm = normalizeKey(key)
        _ = store.withLock { $0.definedObjects.removeValue(forKey: norm) }
        if Db.isConnected() {
            try? ensureTables()
            _ = try? Db.execute("DELETE FROM lyn_permission_objects WHERE perm_key = ?", [.string(norm)])
        }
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
                let loc = "\(project.relativePath(p.file)):\(p.line) (\(p.kind))"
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

    public static func allPermissionObjects() -> [PermissionObjectRecord] {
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
        if Db.isConnected() {
            try? ensureTables()
            if let rows = try? Db.query("SELECT perm_key, label, category, description, is_custom FROM lyn_permission_objects ORDER BY perm_key") {
                for row in rows {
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
                        merged[k] = existing
                    } else {
                        merged[k] = PermissionObjectRecord(key: k, label: label, category: cat, description: desc, isCustom: custom, sources: ["custom"])
                    }
                }
            }
        }
        return merged.values.sorted { ($0.category, $0.key) < ($1.category, $1.key) }
    }

    // MARK: - Roles & User Groups CRUD

    @discardableResult
    public static func createRole(name: String, slug: String? = nil, description: String = "", permissions: [String] = [], isSystem: Bool = false) throws -> RoleRecord {
        let cleanSlug = slugify(slug ?? name)
        let normPerms = Array(Set(permissions.map(normalizeKey).filter { !$0.isEmpty })).sorted()
        if Db.isConnected() {
            try ensureTables()
            let now = ISO8601DateFormatter().string(from: Date())
            if let existing = try Db.query("SELECT id FROM lyn_roles WHERE slug = ?", [.string(cleanSlug)]).first,
               let eid = existing["id"]?.intValue {
                try Db.execute("UPDATE lyn_roles SET name = ?, description = ?, updated_at = ? WHERE id = ?", [.string(name), .string(description), .string(now), .int(Int64(eid))])
                try setRolePermissions(roleId: eid, permissions: normPerms)
                return RoleRecord(id: eid, slug: cleanSlug, name: name, description: description, isSystem: isSystem, permissions: normPerms)
            }
            let id = try Db.insertGetId(
                "INSERT INTO lyn_roles (slug, name, description, is_system, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
                [.string(cleanSlug), .string(name), .string(description), .int(isSystem ? 1 : 0), .string(now), .string(now)]
            )
            try setRolePermissions(roleId: id, permissions: normPerms)
            return RoleRecord(id: id, slug: cleanSlug, name: name, description: description, isSystem: isSystem, permissions: normPerms)
        }
        return store.withLock { st in
            st.active = true
            if let existing = st.roles.values.first(where: { $0.slug == cleanSlug }) {
                let updated = RoleRecord(id: existing.id, slug: cleanSlug, name: name, description: description, isSystem: existing.isSystem, permissions: normPerms)
                st.roles[existing.id] = updated
                return updated
            }
            let id = st.nextRoleId
            st.nextRoleId += 1
            let rec = RoleRecord(id: id, slug: cleanSlug, name: name, description: description, isSystem: isSystem, permissions: normPerms)
            st.roles[id] = rec
            return rec
        }
    }

    @discardableResult
    public static func updateRole(id: Int, name: String, description: String = "", permissions: [String] = [], slug: String? = nil) throws -> RoleRecord {
        let normPerms = Array(Set(permissions.map(normalizeKey).filter { !$0.isEmpty })).sorted()
        let cleanSlug = slug.map(slugify)
        if Db.isConnected() {
            try ensureTables()
            let now = ISO8601DateFormatter().string(from: Date())
            if let s = cleanSlug, !s.isEmpty {
                try Db.execute("UPDATE lyn_roles SET name = ?, slug = ?, description = ?, updated_at = ? WHERE id = ?", [.string(name), .string(s), .string(description), .string(now), .int(Int64(id))])
            } else {
                try Db.execute("UPDATE lyn_roles SET name = ?, description = ?, updated_at = ? WHERE id = ?", [.string(name), .string(description), .string(now), .int(Int64(id))])
            }
            try setRolePermissions(roleId: id, permissions: normPerms)
            if let found = allRoles().first(where: { $0.id == id }) { return found }
            return RoleRecord(id: id, slug: cleanSlug ?? slugify(name), name: name, description: description, isSystem: false, permissions: normPerms)
        }
        return store.withLock { st in
            let existing = st.roles[id]
            let rec = RoleRecord(id: id, slug: (cleanSlug?.isEmpty == false ? cleanSlug! : existing?.slug ?? slugify(name)), name: name, description: description, isSystem: existing?.isSystem ?? false, permissions: normPerms)
            st.roles[id] = rec
            return rec
        }
    }

    public static func setRolePermissions(roleId: Int, permissions: [String]) throws {
        let norm = Array(Set(permissions.map(normalizeKey).filter { !$0.isEmpty })).sorted()
        if Db.isConnected() {
            try ensureTables()
            try Db.execute("DELETE FROM lyn_role_permissions WHERE role_id = ?", [.int(Int64(roleId))])
            for p in norm {
                try Db.execute("INSERT OR IGNORE INTO lyn_role_permissions (role_id, permission_key) VALUES (?, ?)", [.int(Int64(roleId)), .string(p)])
            }
            return
        }
        store.withLock { st in
            if var r = st.roles[roleId] {
                r.permissions = norm
                st.roles[roleId] = r
            }
        }
    }

    public static func deleteRole(id: Int) throws {
        if Db.isConnected() {
            try ensureTables()
            try Db.execute("DELETE FROM lyn_role_permissions WHERE role_id = ?", [.int(Int64(id))])
            try Db.execute("DELETE FROM lyn_group_roles WHERE role_id = ?", [.int(Int64(id))])
            try Db.execute("DELETE FROM lyn_user_roles WHERE role_id = ?", [.int(Int64(id))])
            try Db.execute("DELETE FROM lyn_roles WHERE id = ?", [.int(Int64(id))])
            return
        }
        store.withLock { st in
            st.roles.removeValue(forKey: id)
            for gid in st.groups.keys {
                st.groups[gid]?.roleIds.removeAll { $0 == id }
            }
            for uid in st.userRoles.keys {
                st.userRoles[uid]?.remove(id)
            }
        }
    }

    public static func allRoles() -> [RoleRecord] {
        if Db.isConnected() {
            try? ensureTables()
            guard let rows = try? Db.query("SELECT id, slug, name, description, is_system FROM lyn_roles ORDER BY id") else { return [] }
            let permRows = (try? Db.query("SELECT role_id, permission_key FROM lyn_role_permissions ORDER BY permission_key")) ?? []
            var byRole: [Int: [String]] = [:]
            for pr in permRows {
                if let rid = pr["role_id"]?.intValue, let pk = pr["permission_key"]?.stringValue {
                    byRole[rid, default: []].append(pk)
                }
            }
            return rows.compactMap { row in
                guard let id = row["id"]?.intValue else { return nil }
                return RoleRecord(
                    id: id,
                    slug: row["slug"]?.coercedString ?? "",
                    name: row["name"]?.coercedString ?? "",
                    description: row["description"]?.coercedString ?? "",
                    isSystem: (row["is_system"]?.intValue ?? 0) != 0,
                    permissions: byRole[id] ?? []
                )
            }
        }
        return store.withLock { $0.roles.values.sorted { $0.id < $1.id } }
    }

    @discardableResult
    public static func createUserGroup(name: String, slug: String? = nil, description: String = "", roleIds: [Int] = [], memberIds: [String] = []) throws -> UserGroupRecord {
        let cleanSlug = slugify(slug ?? name)
        if Db.isConnected() {
            try ensureTables()
            let now = ISO8601DateFormatter().string(from: Date())
            let gid: Int
            if let existing = try Db.query("SELECT id FROM lyn_user_groups WHERE slug = ?", [.string(cleanSlug)]).first,
               let eid = existing["id"]?.intValue {
                gid = eid
                try Db.execute("UPDATE lyn_user_groups SET name = ?, description = ?, updated_at = ? WHERE id = ?", [.string(name), .string(description), .string(now), .int(Int64(gid))])
            } else {
                gid = try Db.insertGetId(
                    "INSERT INTO lyn_user_groups (slug, name, description, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
                    [.string(cleanSlug), .string(name), .string(description), .string(now), .string(now)]
                )
            }
            try Db.execute("DELETE FROM lyn_group_roles WHERE group_id = ?", [.int(Int64(gid))])
            for rid in Set(roleIds) {
                try Db.execute("INSERT OR IGNORE INTO lyn_group_roles (group_id, role_id) VALUES (?, ?)", [.int(Int64(gid)), .int(Int64(rid))])
            }
            try Db.execute("DELETE FROM lyn_user_group_members WHERE group_id = ?", [.int(Int64(gid))])
            for uid in Set(memberIds) {
                try Db.execute("INSERT OR IGNORE INTO lyn_user_group_members (group_id, user_id) VALUES (?, ?)", [.int(Int64(gid)), .string(uid)])
            }
            return UserGroupRecord(id: gid, slug: cleanSlug, name: name, description: description, roleIds: Array(Set(roleIds)).sorted(), memberIds: Array(Set(memberIds)).sorted())
        }
        return store.withLock { st in
            st.active = true
            let id = st.groups.values.first(where: { $0.slug == cleanSlug })?.id ?? {
                let n = st.nextGroupId; st.nextGroupId += 1; return n
            }()
            let rec = UserGroupRecord(id: id, slug: cleanSlug, name: name, description: description, roleIds: Array(Set(roleIds)).sorted(), memberIds: Array(Set(memberIds)).sorted())
            st.groups[id] = rec
            return rec
        }
    }

    @discardableResult
    public static func updateUserGroup(id: Int, name: String, description: String = "", roleIds: [Int] = [], memberIds: [String] = [], slug: String? = nil) throws -> UserGroupRecord {
        let cleanSlug = slug.map(slugify)
        let uniqRoles = Array(Set(roleIds)).sorted()
        let uniqMembers = Array(Set(memberIds)).sorted()
        if Db.isConnected() {
            try ensureTables()
            let now = ISO8601DateFormatter().string(from: Date())
            if let s = cleanSlug, !s.isEmpty {
                try Db.execute("UPDATE lyn_user_groups SET name = ?, slug = ?, description = ?, updated_at = ? WHERE id = ?", [.string(name), .string(s), .string(description), .string(now), .int(Int64(id))])
            } else {
                try Db.execute("UPDATE lyn_user_groups SET name = ?, description = ?, updated_at = ? WHERE id = ?", [.string(name), .string(description), .string(now), .int(Int64(id))])
            }
            try Db.execute("DELETE FROM lyn_group_roles WHERE group_id = ?", [.int(Int64(id))])
            for rid in uniqRoles {
                try Db.execute("INSERT OR IGNORE INTO lyn_group_roles (group_id, role_id) VALUES (?, ?)", [.int(Int64(id)), .int(Int64(rid))])
            }
            try Db.execute("DELETE FROM lyn_user_group_members WHERE group_id = ?", [.int(Int64(id))])
            for uid in uniqMembers {
                try Db.execute("INSERT OR IGNORE INTO lyn_user_group_members (group_id, user_id) VALUES (?, ?)", [.int(Int64(id)), .string(uid)])
            }
            if let found = allGroups().first(where: { $0.id == id }) { return found }
            return UserGroupRecord(id: id, slug: cleanSlug ?? slugify(name), name: name, description: description, roleIds: uniqRoles, memberIds: uniqMembers)
        }
        return store.withLock { st in
            let existing = st.groups[id]
            let rec = UserGroupRecord(id: id, slug: (cleanSlug?.isEmpty == false ? cleanSlug! : existing?.slug ?? slugify(name)), name: name, description: description, roleIds: uniqRoles, memberIds: uniqMembers)
            st.groups[id] = rec
            return rec
        }
    }

    public static func assignRoleToGroup(groupId: Int, roleId: Int) throws {
        if Db.isConnected() {
            try ensureTables()
            try Db.execute("INSERT OR IGNORE INTO lyn_group_roles (group_id, role_id) VALUES (?, ?)", [.int(Int64(groupId)), .int(Int64(roleId))])
            return
        }
        store.withLock { st in
            if var g = st.groups[groupId], !g.roleIds.contains(roleId) {
                g.roleIds.append(roleId)
                st.groups[groupId] = g
            }
        }
    }

    public static func addUserToGroup(groupId: Int, userId: String) throws {
        if Db.isConnected() {
            try ensureTables()
            try Db.execute("INSERT OR IGNORE INTO lyn_user_group_members (group_id, user_id) VALUES (?, ?)", [.int(Int64(groupId)), .string(userId)])
            return
        }
        store.withLock { st in
            if var g = st.groups[groupId], !g.memberIds.contains(userId) {
                g.memberIds.append(userId)
                st.groups[groupId] = g
            }
        }
    }

    public static func assignRoleToUser(userId: String, roleId: Int) throws {
        if Db.isConnected() {
            try ensureTables()
            try Db.execute("INSERT OR IGNORE INTO lyn_user_roles (user_id, role_id) VALUES (?, ?)", [.string(userId), .int(Int64(roleId))])
            return
        }
        store.withLock { st in
            st.active = true
            st.userRoles[userId, default: []].insert(roleId)
        }
    }

    public static func deleteUserGroup(id: Int) throws {
        if Db.isConnected() {
            try ensureTables()
            try Db.execute("DELETE FROM lyn_group_roles WHERE group_id = ?", [.int(Int64(id))])
            try Db.execute("DELETE FROM lyn_user_group_members WHERE group_id = ?", [.int(Int64(id))])
            try Db.execute("DELETE FROM lyn_user_groups WHERE id = ?", [.int(Int64(id))])
            return
        }
        _ = store.withLock { $0.groups.removeValue(forKey: id) }
    }

    public static func allGroups() -> [UserGroupRecord] {
        if Db.isConnected() {
            try? ensureTables()
            guard let rows = try? Db.query("SELECT id, slug, name, description FROM lyn_user_groups ORDER BY id") else { return [] }
            let grRows = (try? Db.query("SELECT group_id, role_id FROM lyn_group_roles")) ?? []
            let memRows = (try? Db.query("SELECT group_id, user_id FROM lyn_user_group_members")) ?? []
            var rolesByG: [Int: [Int]] = [:]
            for r in grRows { if let g = r["group_id"]?.intValue, let rid = r["role_id"]?.intValue { rolesByG[g, default: []].append(rid) } }
            var memsByG: [Int: [String]] = [:]
            for m in memRows { if let g = m["group_id"]?.intValue, let uid = m["user_id"]?.coercedString { memsByG[g, default: []].append(uid) } }
            return rows.compactMap { row in
                guard let id = row["id"]?.intValue else { return nil }
                return UserGroupRecord(
                    id: id,
                    slug: row["slug"]?.coercedString ?? "",
                    name: row["name"]?.coercedString ?? "",
                    description: row["description"]?.coercedString ?? "",
                    roleIds: (rolesByG[id] ?? []).sorted(),
                    memberIds: (memsByG[id] ?? []).sorted()
                )
            }
        }
        return store.withLock { $0.groups.values.sorted { $0.id < $1.id } }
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
            for g in groups where g.memberIds.contains(uid) {
                for rid in g.roleIds { matchedRoleIds.insert(rid) }
            }
            if Db.isConnected() {
                try? ensureTables()
                if let ur = try? Db.query("SELECT role_id FROM lyn_user_roles WHERE user_id = ?", [.string(uid)]) {
                    for row in ur { if let rid = row["role_id"]?.intValue { matchedRoleIds.insert(rid) } }
                }
            } else {
                let direct = store.withLock { $0.userRoles[uid] ?? [] }
                matchedRoleIds.formUnion(direct)
            }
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

    /// Effective Access Inspector payload for `/_lyn/admin/api/rbac/inspect`.
    public static func inspectUser(userId: String, testExpr: String? = nil) -> LynValue {
        let resolvedUser = Auth.resolveUser(byId: userId) ?? ["id": .string(userId)]
        let groups = allGroups().filter { $0.memberIds.contains(userId) }
        let roles = allRoles()
        let roleById = Dictionary(uniqueKeysWithValues: roles.map { ($0.id, $0) })

        var roleSources: [(role: RoleRecord, source: String)] = []
        for g in groups {
            for rid in g.roleIds {
                if let r = roleById[rid] { roleSources.append((r, "group: \(g.name)")) }
            }
        }
        let userRoleSlug = normalizeKey(resolvedUser["role"]?.coercedString ?? "")
        if !userRoleSlug.isEmpty, let r = roles.first(where: { normalizeKey($0.slug) == userRoleSlug }) {
            roleSources.append((r, "user.role (\(userRoleSlug))"))
        }
        if Db.isConnected() {
            if let ur = try? Db.query("SELECT role_id FROM lyn_user_roles WHERE user_id = ?", [.string(userId)]) {
                for row in ur {
                    if let rid = row["role_id"]?.intValue, let r = roleById[rid] {
                        roleSources.append((r, "direct assignment"))
                    }
                }
            }
        } else {
            for rid in store.withLock({ $0.userRoles[userId] ?? [] }) {
                if let r = roleById[rid] { roleSources.append((r, "direct assignment")) }
            }
        }

        let effective = effectivePermissions(for: resolvedUser)
        let matrix: [LynValue] = allPermissionObjects().map { obj in
            .object([
                ("key", .string(obj.key)),
                ("label", .string(obj.label)),
                ("category", .string(obj.category)),
                ("allowed", .bool(allowed(obj.key, user: resolvedUser)))
            ])
        }

        var result = OrderedMap([
            ("user", .object(resolvedUser)),
            ("groups", .array(groups.map { .object([("id", .int(Int64($0.id))), ("name", .string($0.name)), ("slug", .string($0.slug))]) })),
            ("roles", .array(roleSources.map { .object([("id", .int(Int64($0.role.id))), ("name", .string($0.role.name)), ("slug", .string($0.role.slug)), ("source", .string($0.source))]) })),
            ("effectivePermissions", .array(effective.map { .string($0) })),
            ("matrix", .array(matrix))
        ])
        if let expr = testExpr, !expr.trimmingCharacters(in: .whitespaces).isEmpty {
            result["testExpression"] = .string(expr)
            result["testAllowed"] = .bool(allowed(expr, user: resolvedUser))
        }
        return .object(result)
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

    private static func slugify(_ raw: String) -> String {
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
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

/// Global permission helpers matching `phpeir` `isAllowed()` / `is_allowed()`.
public func isAllowed(_ key: String) -> Bool { Permissions.allowed(key) }
public func is_allowed(_ key: String) -> Bool { Permissions.allowed(key) }
