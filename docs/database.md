# Database

Lyn Swift has SQLite built in. There is a query builder, a schema builder, SQL migrations and a small model layer. All calls are
synchronous.

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    try Migrator.migrate(directory: "database/migrations")
}
```

```sql
CREATE TABLE notes (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title VARCHAR(120) NOT NULL,
    done INTEGER NOT NULL DEFAULT 0
);
-- down
DROP TABLE notes;
```

```swift
// ui/pages/index.lyns
struct Note: Codable {
    let id: Int
    let title: String
}

func openNotes() throws -> [Note] {
    try db("notes").where("done", false).orderBy("id", "DESC").get()
        .map { try LynJson.decode(.object($0)) }
}

func addNote(_ title: String) throws {
    let clean = try validate(["title": .string(title)], ["title": "required|max:120"])
    try db("notes").insert(clean)
}

func Index() throws -> LynNode {
    var draft = state("")
    var notes: [Note] = state(try openNotes())
    return (
        <main>
            <input value={draft} onInput={(e) => draft = e.target.value} />
            <button onClick={() => { try addNote(draft); notes = try openNotes(); draft = "" }}>Add</button>
            <ul>{notes.map { n in <li key={n.id}>{n.title}</li> }}</ul>
        </main>
    )
}
```

The SQL is the file `database/migrations/2026_01_01_000001_create_notes.sql`. To update other visitors' pages as well, see
[Live Updates](live.md).

## Connecting

The app opens its database before the bootstrap file runs: the one that `DB_DSN` names, or `database/app.sqlite` in the app's folder. It makes
the file and its folder if they don't exist.

```text
DB_DSN=sqlite:database/app.sqlite
```

The connection has foreign keys on, waits up to 5 seconds for a lock, and uses a write-ahead log (WAL). `sqlite::memory:` is a database in
memory, for tests.

A second database gets a name:

```swift
try Db.connect("sqlite:database/logs.sqlite", name: "logs")
let events = try Db.table("events", connection: "logs").limit(10).get()
print(events.count)
```

Without it: `Database connection 'logs' is not configured`.

**SQLite is the only driver.** The builder can quote names for other databases, but nothing connects to them.

## Queries

`db("notes")` is short for `Db.table("notes")`. A row is a `[String: LynValue]`:

```swift
let rows = try db("notes").where("done", false).orderBy("title").limit(10).get()
let one = try db("notes").where("id", 5).first()                // a row, or nil
let title = one?["title"]?.stringValue ?? "none"
let total = try db("notes").where("title", "LIKE", "%tea%").count()
let page = try db("notes").orderBy("id").paginate(page: 2, perPage: 15)
print(rows.count, title, total, page["lastPage"] ?? .null)
```

```swift
let mine = try db("orders").where("shop", 1)
    .where { $0.where("status", "open").orWhere("total", ">", 100) }
    .sum("total")
print(mine)
```

| Method | Meaning |
| --- | --- |
| `select("id", "title")`, `distinct()` | Columns. Without it, all |
| `where(column, value)` | Equal. `nil` becomes `IS NULL` |
| `where(column, operator, value)`, `orWhere(…)` | `=`, `!=`, `<>`, `<`, `<=`, `>`, `>=`, `LIKE`, `NOT LIKE` |
| `whereIn(column, values)`, `whereNotIn(…)` | An array of `LynValue`. An empty one matches nothing, or everything |
| `whereNull(column)`, `whereNotNull(column)` | |
| `join(table, a, "=", b)`, `leftJoin(…)` | `join("users", "users.id", "=", "notes.user_id")` |
| `groupBy(columns)`, `orderBy(column, "DESC")`, `limit(n)`, `offset(n)` | |
| `where { $0.where(…).orWhere(…) }`, `orWhere { … }` | A group in brackets |
| `get()`, `first()`, `count()`, `exists()` | Read |
| `pluck(column)` | That column of every row |
| `sum(column)`, `avg(column)`, `min(column)`, `max(column)` | `sum` is 0 without rows, the others `nil` |
| `paginate(page:, perPage:)` | `data`, `total`, `page`, `perPage`, `lastPage`. At most 1000 a page |
| `insert(row)` | Returns the new id |
| `update(row)`, `delete()`, `increment(column, by: 1)`, `decrement(…)` | Return the number of rows. **Without a `where` they change every row.** After `limit`, `offset`, `join` or `groupBy` they throw and change nothing: read the ids first, then `whereIn("id", ids)` |
| `upsert(row, uniqueBy: ["email"])` | Insert, or update the row with the same `email` |

Conditions are joined with `AND` and `OR` from left to right, without parentheses. For anything the builder can't say, write SQL with `?` for
values:

```swift
let busy = try Db.select(
    "SELECT user_id, COUNT(*) AS n FROM notes WHERE done = ? GROUP BY user_id HAVING n > ?",
    bindings: [false, 10]
)
let changed = try Db.execute("UPDATE notes SET done = 1 WHERE created_at < ?", ["2026-01-01"])
print(busy.count, changed)
```

Values are always bound, never pasted into the SQL. Names of tables and columns may only have letters, digits and `_`
(`Invalid SQL identifier segment 'id; drop'`), and a condition with a wrong name or operator makes the query fail rather than be left out.

### Types

| Swift | SQLite | Read back as |
| --- | --- | --- |
| `.int`, `.double`, `.string`, `.null` | `INTEGER`, `REAL`, `TEXT`, `NULL` | The same |
| `.bool(true)` | `1` | `.int(1)` |
| `.array`, `.object` | Refused: `SQL bindings must be scalar values (H-22)`. Store `value.toJSONString()` | `.string` |
| `Date` | Store `date.ISO8601Format()` | `.string` |
| `Data` | Can't be bound. Store it as Base64, or in a [file](uploads-and-storage.md) | A BLOB is read as Base64 |

`LynJson.decode(.object(row), as: Note.self)` makes a struct of a row. A `Bool` property doesn't fit the `1` in the row; read that one yourself:
`row["done"]?.intValue == 1`. Columns that the struct doesn't have are skipped.

## Transactions

```swift
try Db.transaction {
    try db("accounts").where("id", 1).decrement("balance", by: 50)
    try db("accounts").where("id", 2).increment("balance", by: 50)
}
Db.afterCommit { print("Moved") }
```

An error rolls everything back and is thrown on. A transaction inside another one is a savepoint. The write lock is taken at the start, and a
busy database is tried three times (`attempts: 3`): only when SQLite itself says that it is busy or locked.

When SQLite ends a transaction by itself, as with a full disk, what follows in it is an error and nothing of it is written. A `COMMIT` in the SQL of a transaction is an error too.

All requests share one connection, and a transaction has it to itself until it ends: other requests wait for it. So keep slow work, such as HTTP
requests and mail, out of it. `Db.afterCommit` runs code when the transaction has been written, or at once outside one.

## Migrations

A migration is an SQL file in `database/migrations/`. What stands after a line `-- down` undoes it.

```bash
lyns make:migration create_orders
# Created migration …/database/migrations/2026_12_18_040643_create_orders.sql
lyns migrate
# Ran 1 migration(s): 2026_12_18_040643_create_orders.sql
lyns migrate:status
#   [ran] 2026_12_18_040643_create_orders.sql (batch 1)
lyns migrate:rollback
# Rolled back 1 migration(s).
```

They run in the order of their names, each in a transaction. Applied ones are kept in the table `_lyn_migrations`. `migrate:rollback` undoes the last
batch, `--steps=2` the last two.

A file that fails leaves nothing behind, and the ones after it don't run. The message begins with its name. A line `-- down` by itself separates the two parts; other comments are comments.

They work on the app in the current folder, or in the folder after the command: `lyns migrate ../shop`. `--path=database/reports` takes the SQL files from another folder of it.

On a server there is no `lyns`: `./app migrate` does the same, or run them in the bootstrap file, as at the top of this page. Copy the folder along. Add new migrations to the end,
and don't change one that has run somewhere.

### Tables in Swift

For a small app, `Schema` in the bootstrap file does too:

```swift
try Schema.create("orders", ifNotExists: true) { t in
    t.id()
    t.string("code", length: 20, unique: true)
    t.integer("user_id")
    t.text("note")
    t.real("total", default: 0)
    t.boolean("paid")
    t.timestamps()
    t.index(["user_id", "paid"])
}
```

| Column | In SQLite |
| --- | --- |
| `id()` | `INTEGER PRIMARY KEY AUTOINCREMENT` |
| `string(name, length:, nullable:, default:, unique:)` | `VARCHAR`, not null |
| `integer`, `real` (`nullable:`, `default:`) | `INTEGER`, `REAL`, not null |
| `boolean(name, default: false)` | `INTEGER`, not null |
| `text(name, nullable: true)` | `TEXT`, null allowed |
| `timestamps()`, `softDeletes()` | `created_at` and `updated_at`; `deleted_at`. Null allowed |
| `unique([…])`, `index([…], unique: false)` | Over several columns |

`Schema.hasTable(name)` and `Schema.dropIfExists(name)` do what they say. To change a table, or for foreign keys, write SQL.

## Models

A model describes the rows of a table, and `ModelRepo` reads and writes them:

```swift
// app/Models.swift
import LynSwift

enum Posts {
    static let repo: ModelRepo = ModelRepo(ModelSchema(
        table: "posts",
        fillable: ["author_id", "title", "meta", "published"],
        hidden: ["draft_key"],
        casts: ["published": .bool, "meta": .json],
        timestamps: true,
        softDeletes: true,
        relations: ["author": .belongsTo({ Authors.repo }, foreignKey: "author_id")]
    ))
}

enum Authors {
    static let repo: ModelRepo = ModelRepo(ModelSchema(
        table: "authors",
        fillable: ["name"],
        timestamps: false,
        relations: ["posts": .hasMany({ Posts.repo }, foreignKey: "author_id")]
    ))
}
```

```swift
var post = try Posts.repo.create(["title": "Tea", "author_id": 1, "meta": ["tags": ["green"]]])
post["title"] = "Green tea"
try Posts.repo.save(&post)

let same = try Posts.repo.findOrFail(post["id"] ?? .null)       // or find(…), which gives nil
let recent = try Posts.repo.where("published", "=", true).orderBy("id", "DESC").limit(5).get()
let authors = try Authors.repo.with("posts").get()
print(same["meta"]?["tags"]?[0] ?? .null, recent.count, authors.first?["posts"]?.arrayValue?.count ?? 0)

try Posts.repo.delete(&post)        // sets deleted_at, because of softDeletes
try Posts.repo.restore(&post)
try Posts.repo.forceDelete(&post)
```

| In `ModelSchema` | Meaning |
| --- | --- |
| `fillable` | Columns that `create`, `fill` and `updateOrCreate` may set. Others are skipped without an error |
| `guarded` | The other way round: with `fillable` empty, every column but these. `["*"]` by default, and then filling throws `Mass assignment refused on 'posts'` |
| `hidden` | Left out of `toDictionary()` and `toValue()`. Put passwords and tokens here |
| `casts` | `.int`, `.double`, `.bool`, `.string`, `.json` |
| `timestamps` | Keep `created_at` and `updated_at`. On by default: the table needs both columns |
| `softDeletes` | `delete` sets `deleted_at`, and queries leave such rows out. `withTrashed()` and `onlyTrashed()` bring them back |
| `primaryKey` | `"id"` by default |
| `relations` | What `with("…")` can load, each with one extra query: `.hasOne`, `.hasMany`, `.belongsTo`, `.belongsToMany` |

`firstOrCreate(where:values:)` and `updateOrCreate(where:values:)` look for a row first. `findOrFail` throws a 404.

A record is read with `post["title"]`; there are no typed properties. Return `post.toValue()` from a server function. Setting a column with
`post["admin"] = true` is your own code and isn't limited by `fillable`.

A relation names the other model, in braces (and write the type, `: ModelRepo`, when two models name each other), and its rows are that model's: without its `hidden` columns and deleted rows. They are joined by `id`, unless you say `localKey:`, `ownerKey:` or `relatedKey:`.

`lyns make:model Post -m` writes a first version to `app/models/Post.swift`, and a migration.

## See what runs

[Studio](studio.md) shows the tables, and the SQL of each request with its time.
