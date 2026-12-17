import Foundation

/// ActiveRecord ORM Cast types matching `phpeir` `Model::$casts`.
public enum ModelCast: String, Sendable {
    case int, double, bool, string, json
}

/// ActiveRecord relation definitions for N+1-free batched `with(...)` eager loading (H-21 safe: explicit schema, no arbitrary method reflection).
public enum ModelRelationDef: Sendable {
    case hasOne(relatedTable: String, foreignKey: String, localKey: String)
    case hasMany(relatedTable: String, foreignKey: String, localKey: String)
    case belongsTo(relatedTable: String, foreignKey: String, ownerKey: String)
    case belongsToMany(relatedTable: String, pivotTable: String, foreignPivotKey: String, relatedPivotKey: String, localKey: String, relatedKey: String)
}

/// Schema specification for an ActiveRecord `ModelRepo`.
/// H-21: Default-closed mass assignment (`guarded = ["*"]` by default; `fillable` allow-list opens specific attributes).
public struct ModelSchema: Sendable {
    public let table: String
    public let primaryKey: String
    public let fillable: [String]
    public let guarded: [String]
    public let hidden: [String]
    public let casts: [String: ModelCast]
    public let timestamps: Bool
    public let softDeletes: Bool
    public let relations: [String: ModelRelationDef]

    public init(
        table: String,
        primaryKey: String = "id",
        fillable: [String] = [],
        guarded: [String] = ["*"],
        hidden: [String] = [],
        casts: [String: ModelCast] = [:],
        timestamps: Bool = true,
        softDeletes: Bool = false,
        relations: [String: ModelRelationDef] = [:]
    ) {
        self.table = table
        self.primaryKey = primaryKey
        self.fillable = fillable
        self.guarded = guarded
        self.hidden = hidden
        self.casts = casts
        self.timestamps = timestamps
        self.softDeletes = softDeletes
        self.relations = relations
    }

    public func isFillable(_ key: String) -> Bool {
        guard Db.isValidIdentSegment(key) else { return false }
        let normKey = key.trimmingCharacters(in: .whitespaces).lowercased()
        if !fillable.isEmpty {
            return fillable.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == normKey }
        }
        let normGuarded = Set(guarded.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        if normGuarded.contains("*") { return false }
        return !normGuarded.contains(normKey)
    }

    public var isTotallyGuarded: Bool {
        fillable.isEmpty && guarded.map({ $0.trimmingCharacters(in: .whitespaces) }).contains("*")
    }
}

/// ActiveRecord model instance with dirty tracking, casts, hidden stripping, and eager-loaded relations.
public struct ModelRecord: Sendable {
    public let schema: ModelSchema
    public var attributes: [String: LynValue]
    public var original: [String: LynValue]
    public var loadedRelations: [String: LynValue] = [:]
    public var exists: Bool

    public init(schema: ModelSchema, attributes: [String: LynValue] = [:], exists: Bool = false) {
        self.schema = schema
        var castAttrs: [String: LynValue] = [:]
        for (k, v) in attributes {
            castAttrs[k] = Self.castValue(v, as: schema.casts[k])
        }
        self.attributes = castAttrs
        self.original = exists ? castAttrs : [:]
        self.exists = exists
    }

    public subscript(key: String) -> LynValue? {
        get { attributes[key] ?? loadedRelations[key] }
        set {
            if let v = newValue {
                attributes[key] = Self.castValue(v, as: schema.casts[key])
            } else {
                attributes.removeValue(forKey: key)
            }
        }
    }

    /// Mass-assignment fill enforcing H-21 default-closed `$guarded = ["*"]`.
    public mutating func fill(_ input: [String: LynValue]) throws {
        if schema.isTotallyGuarded && !input.isEmpty {
            throw LynFrameworkError("Mass assignment refused on '\(schema.table)': model is totally guarded (define fillable allow-list)")
        }
        for (k, v) in input {
            if schema.isFillable(k) {
                attributes[k] = Self.castValue(v, as: schema.casts[k])
            }
        }
    }

    public var dirtyAttributes: [String: LynValue] {
        var diff: [String: LynValue] = [:]
        for (k, v) in attributes where original[k] != v {
            diff[k] = v
        }
        return diff
    }

    public var isDirty: Bool { !dirtyAttributes.isEmpty }

    public func toDictionary() -> [String: LynValue] {
        let hiddenSet = Set(schema.hidden.map { $0.lowercased() })
        var out: [String: LynValue] = [:]
        for (k, v) in attributes where !hiddenSet.contains(k.lowercased()) {
            out[k] = v
        }
        for (rk, rv) in loadedRelations where !hiddenSet.contains(rk.lowercased()) {
            out[rk] = rv
        }
        return out
    }

    public func toValue() -> LynValue { .object(toDictionary()) }

    private static func castValue(_ val: LynValue, as cast: ModelCast?) -> LynValue {
        guard let cast, !val.isNull else { return val }
        switch cast {
        case .int:
            if let i = val.int64Value { return .int(i) }
            if let s = val.stringValue, let i = Int64(s) { return .int(i) }
            return .int(0)
        case .double:
            if let d = val.doubleValue { return .double(d) }
            if let s = val.stringValue, let d = Double(s) { return .double(d) }
            return .double(0)
        case .bool:
            switch val {
            case .bool(let b): return .bool(b)
            case .int(let i): return .bool(i != 0)
            case .string(let s):
                let lower = s.trimmingCharacters(in: .whitespaces).lowercased()
                return .bool(!["false", "off", "no", "0", ""].contains(lower))
            default: return .bool(val.isTruthy)
            }
        case .string:
            return .string(val.coercedString)
        case .json:
            if case .string(let s) = val, let parsed = try? LynValue.parseJSON(s) {
                return parsed
            }
            return val
        }
    }
}

/// ActiveRecord Repository providing `create`, `save`, `find`, `findOrFail` (404 RpcError),
/// `firstOrCreate`, `updateOrCreate`, soft deletes (`withTrashed`/`onlyTrashed`/`restore`/`forceDelete`),
/// and batched N+1-free `with(...)` eager loading!
public final class ModelRepo: @unchecked Sendable {
    public let schema: ModelSchema
    public let connectionName: String
    private var eagerRelations: [String] = []
    private var includeTrashed: Bool = false
    private var onlyTrashedMode: Bool = false
    private var conditions: [(String, String, LynValue)] = []
    private var orderClause: (String, String)?
    private var limitClause: Int?

    public init(_ schema: ModelSchema, connectionName: String = "default") {
        self.schema = schema
        self.connectionName = connectionName
    }

    private func clone() -> ModelRepo {
        let copy = ModelRepo(schema, connectionName: connectionName)
        copy.eagerRelations = eagerRelations
        copy.includeTrashed = includeTrashed
        copy.onlyTrashedMode = onlyTrashedMode
        copy.conditions = conditions
        copy.orderClause = orderClause
        copy.limitClause = limitClause
        return copy
    }

    public func with(_ relations: String...) -> ModelRepo {
        let c = clone()
        c.eagerRelations.append(contentsOf: relations)
        return c
    }

    public func withTrashed() -> ModelRepo {
        let c = clone()
        c.includeTrashed = true
        return c
    }

    public func onlyTrashed() -> ModelRepo {
        let c = clone()
        c.onlyTrashedMode = true
        return c
    }

    public func `where`(_ col: String, _ op: String = "=", _ val: LynValue) -> ModelRepo {
        let c = clone()
        c.conditions.append((col, op, val))
        return c
    }

    public func orderBy(_ col: String, _ dir: String = "ASC") -> ModelRepo {
        let c = clone()
        c.orderClause = (col, dir)
        return c
    }

    public func limit(_ n: Int) -> ModelRepo {
        let c = clone()
        c.limitClause = n
        return c
    }

    private func baseQuery() -> QueryBuilder {
        let q = Db.table(schema.table, connection: connectionName)
        if schema.softDeletes {
            if onlyTrashedMode { _ = q.whereNotNull("deleted_at") }
            else if !includeTrashed { _ = q.whereNull("deleted_at") }
        }
        for (col, op, val) in conditions { _ = q.where(col, op, val) }
        if let (col, dir) = orderClause { _ = q.orderBy(col, dir) }
        if let lim = limitClause { _ = q.limit(lim) }
        return q
    }

    public func get() throws -> [ModelRecord] {
        let rows = try baseQuery().get()
        var models = rows.map { ModelRecord(schema: schema, attributes: $0, exists: true) }
        if !eagerRelations.isEmpty && !models.isEmpty {
            try eagerLoad(&models)
        }
        return models
    }

    public func first() throws -> ModelRecord? {
        try limit(1).get().first
    }

    public func find(_ id: LynValue) throws -> ModelRecord? {
        try self.where(schema.primaryKey, "=", id).first()
    }

    public func findOrFail(_ id: LynValue) throws -> ModelRecord {
        guard let found = try find(id) else {
            throw RpcError("\(schema.table) record not found", status: 404)
        }
        return found
    }

    public func create(_ input: [String: LynValue]) throws -> ModelRecord {
        var rec = ModelRecord(schema: schema, exists: false)
        try rec.fill(input)
        try save(&rec)
        return rec
    }

    public func save(_ record: inout ModelRecord) throws {
        let now = ISO8601DateFormatter().string(from: Date())
        if !record.exists {
            var payload = serializeForDb(record.attributes)
            if schema.timestamps {
                payload["created_at"] = payload["created_at"] ?? .string(now)
                payload["updated_at"] = payload["updated_at"] ?? .string(now)
            }
            let newId = try Db.table(schema.table, connection: connectionName).insert(payload)
            if record.attributes[schema.primaryKey] == nil {
                record.attributes[schema.primaryKey] = .int(Int64(newId))
            }
            if schema.timestamps {
                record.attributes["created_at"] = payload["created_at"]
                record.attributes["updated_at"] = payload["updated_at"]
            }
            record.original = record.attributes
            record.exists = true
        } else {
            var dirty = serializeForDb(record.dirtyAttributes)
            if dirty.isEmpty { return }
            if schema.timestamps {
                dirty["updated_at"] = .string(now)
                record.attributes["updated_at"] = .string(now)
            }
            guard let pk = record.attributes[schema.primaryKey] else {
                throw LynFrameworkError("Cannot update model without primary key '\(schema.primaryKey)'")
            }
            _ = try Db.table(schema.table, connection: connectionName).where(schema.primaryKey, "=", pk).update(dirty)
            record.original = record.attributes
        }
    }

    public func delete(_ record: inout ModelRecord) throws {
        guard let pk = record.attributes[schema.primaryKey] else { return }
        if schema.softDeletes {
            let now = ISO8601DateFormatter().string(from: Date())
            _ = try Db.table(schema.table, connection: connectionName).where(schema.primaryKey, "=", pk).update(["deleted_at": .string(now)])
            record.attributes["deleted_at"] = .string(now)
        } else {
            try forceDelete(&record)
        }
    }

    public func restore(_ record: inout ModelRecord) throws {
        guard schema.softDeletes, let pk = record.attributes[schema.primaryKey] else { return }
        _ = try Db.table(schema.table, connection: connectionName).where(schema.primaryKey, "=", pk).update(["deleted_at": .null])
        record.attributes["deleted_at"] = .null
    }

    public func forceDelete(_ record: inout ModelRecord) throws {
        guard let pk = record.attributes[schema.primaryKey] else { return }
        _ = try Db.table(schema.table, connection: connectionName).where(schema.primaryKey, "=", pk).delete()
        record.exists = false
    }

    public func firstOrCreate(where match: [String: LynValue], values extra: [String: LynValue] = [:]) throws -> ModelRecord {
        var q = self
        for (k, v) in match { q = q.where(k, "=", v) }
        if let existing = try q.first() { return existing }
        var combined = match
        for (k, v) in extra { combined[k] = v }
        return try create(combined)
    }

    public func updateOrCreate(where match: [String: LynValue], values updates: [String: LynValue]) throws -> ModelRecord {
        var q = self
        for (k, v) in match { q = q.where(k, "=", v) }
        if var existing = try q.first() {
            try existing.fill(updates)
            try save(&existing)
            return existing
        }
        var combined = match
        for (k, v) in updates { combined[k] = v }
        return try create(combined)
    }

    private func serializeForDb(_ map: [String: LynValue]) -> [String: LynValue] {
        var out: [String: LynValue] = [:]
        for (k, v) in map {
            switch v {
            case .array, .object:
                out[k] = .string(v.toJSONString())
            default:
                out[k] = v
            }
        }
        return out
    }

    /// Batched N+1-free eager loading for `hasOne`, `hasMany`, `belongsTo`, and `belongsToMany` (H-21 safe).
    private func eagerLoad(_ models: inout [ModelRecord]) throws {
        for relName in eagerRelations {
            guard let def = schema.relations[relName] else {
                throw LynFrameworkError("Unknown relation '\(relName)' on model '\(schema.table)'")
            }
            switch def {
            case .hasOne(let relTable, let fk, let lk):
                let keys = models.compactMap { $0.attributes[lk] }
                let rows = try Db.table(relTable, connection: connectionName).whereIn(fk, keys).get()
                var byFk: [String: [String: LynValue]] = [:]
                for r in rows { if let k = r[fk]?.coercedString { byFk[k] = r } }
                for i in models.indices {
                    let k = models[i].attributes[lk]?.coercedString ?? ""
                    models[i].loadedRelations[relName] = byFk[k].map { .object($0) } ?? .null
                }
            case .hasMany(let relTable, let fk, let lk):
                let keys = models.compactMap { $0.attributes[lk] }
                let rows = try Db.table(relTable, connection: connectionName).whereIn(fk, keys).get()
                var byFk: [String: [LynValue]] = [:]
                for r in rows { if let k = r[fk]?.coercedString { byFk[k, default: []].append(.object(r)) } }
                for i in models.indices {
                    let k = models[i].attributes[lk]?.coercedString ?? ""
                    models[i].loadedRelations[relName] = .array(byFk[k] ?? [])
                }
            case .belongsTo(let relTable, let fk, let ok):
                let keys = models.compactMap { $0.attributes[fk] }
                let rows = try Db.table(relTable, connection: connectionName).whereIn(ok, keys).get()
                var byOk: [String: [String: LynValue]] = [:]
                for r in rows { if let k = r[ok]?.coercedString { byOk[k] = r } }
                for i in models.indices {
                    let k = models[i].attributes[fk]?.coercedString ?? ""
                    models[i].loadedRelations[relName] = byOk[k].map { .object($0) } ?? .null
                }
            case .belongsToMany(let relTable, let pivotTable, let fpk, let rpk, let lk, let rk):
                let keys = models.compactMap { $0.attributes[lk] }
                let pivots = try Db.table(pivotTable, connection: connectionName).whereIn(fpk, keys).get()
                let relatedIds = pivots.compactMap { $0[rpk] }
                let relRows = relatedIds.isEmpty ? [] : try Db.table(relTable, connection: connectionName).whereIn(rk, relatedIds).get()
                var relById: [String: [String: LynValue]] = [:]
                for r in relRows { if let id = r[rk]?.coercedString { relById[id] = r } }
                var byParent: [String: [LynValue]] = [:]
                for p in pivots {
                    if let pid = p[fpk]?.coercedString, let rid = p[rpk]?.coercedString, let row = relById[rid] {
                        byParent[pid, default: []].append(.object(row))
                    }
                }
                for i in models.indices {
                    let k = models[i].attributes[lk]?.coercedString ?? ""
                    models[i].loadedRelations[relName] = .array(byParent[k] ?? [])
                }
            }
        }
    }
}
