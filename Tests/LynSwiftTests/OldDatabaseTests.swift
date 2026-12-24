import XCTest
@testable import LynSwift

/// A database as an app with lyn-swift 0.5.1 left it, with what was in it: jobs that wait and one that a worker had when it was
/// stopped, a failed one, roles and groups, live events, and somebody who is signed in.
final class OldDatabaseTests: ServerTestCase {
    override func tearDown() { Session.reset(); super.tearDown() }

    func testAnAppGoesOnWithTheDatabaseOfTheLastRelease() throws {
        let file = try folder(["migrations/001_kanban.sql": "CREATE TABLE never (id INTEGER);", "migrations/002_more.sql": "CREATE TABLE more (id INTEGER);"]), ran = Locked<[String]>([])
        do { // (as it was put there: by another program)
            let old = try DbConnection(name: "old", path: file + "/app.sqlite")
            try old.executeScript(Self.tables)
            old.close()
        }
        try Db.connect("sqlite:" + file + "/app.sqlite")
        XCTAssertEqual(try Migrator.migrate(directory: file + "/migrations"), ["002_more.sql"], "only the new one")

        // Signed in before, and still; and a new sign-in
        Session.useDefault(DatabaseSessions(whenUsed: "default"))
        Auth.configure(sessionUserResolver: { Session.get("uid").flatMap { Auth.row(id: $0) } })
        let app = LynApp()
        app.routes.addEndpoint(EndpointRoute(pattern: "/me", name: "me") { _, _ in Response.text(Auth.user()?["name"]?.stringValue ?? "nobody") })
        XCTAssertEqual(AppTester(app).get("/me", headers: ["Cookie": "lyn_session=9b931b81c34113936ac8fe13298116856c24c706c40ff125a32382923000bcf0"]).body, "Maya"); XCTAssertEqual(AppTester(app).get("/me").body, "nobody")
        XCTAssertEqual(Auth.verified(identifier: "maya@example.com", password: "demo1234")?["id"], 1); XCTAssertNil(Auth.verified(identifier: "maya@example.com", password: "demo"))

        // Rights
        func may(_ id: Int64, _ what: String) -> Bool { Permissions.allowed(what, user: ["id": .int(id)]) }
        XCTAssertTrue(may(1, "anything.at.all")); XCTAssertTrue(may(4, "tasks.edit") && may(4, "users.manage"), "in a group, and with a role of its own"); XCTAssertFalse(may(9, "tasks.edit"))
        XCTAssertEqual(try Permissions.createRole(name: "New", permissions: ["a.b"]).id, 4)

        // Jobs: the one that a worker had is tried again, and all have their end
        for name in ["export_project_csv", "auto_balance_sprint", "gone_job"] { Queue.register(name) { p, _ in ran.withLock { $0.append("\(name) \(p["actor"]?.stringValue ?? p["a"]?.coercedString ?? "-")") } } }
        XCTAssertEqual(try Queue.work(), 2); XCTAssertEqual(try Queue.retryFailed(), 1); XCTAssertEqual(try Queue.work(), 1)
        XCTAssertEqual(ran.current, ["export_project_csv Maya", "auto_balance_sprint Maya", "gone_job 1"]); XCTAssertEqual(jobProgress(3)?["status"], "completed"); XCTAssertEqual(jobProgress(1)?["result"]?["rows"], 17)
        XCTAssertEqual(try Queue.counts()["failed"], 0)

        // Live events go on behind the last one
        Live.publish(channel: "news", event: "x", payload: 1)
        XCTAssertEqual(Live.transport.since(channels: ["news"], after: 27, limit: 9).events.map(\.event), ["x"])
    }

    private static let tables = #"""
    CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, password TEXT, role TEXT);
    INSERT INTO users VALUES(1,'Maya','maya@example.com','pbkdf2_sha256$600000$jnJ_U8TO_e-gZNRLDOzgag$wmZ8hUtQZ8gTumE7O-tcWgot-yKwwEJbQksca7peC_c','admin');
    INSERT INTO users VALUES(4,'Lucas','lucas@example.com','x','member');
    CREATE TABLE _lyn_migrations ( id INTEGER PRIMARY KEY AUTOINCREMENT, migration VARCHAR(255) NOT NULL UNIQUE, batch INTEGER NOT NULL, ran_at TEXT NOT NULL );
    INSERT INTO _lyn_migrations VALUES(1,'001_kanban.sql',1,'2026-12-23T17:59:14Z');
    CREATE TABLE _lyn_jobs ( id INTEGER PRIMARY KEY AUTOINCREMENT, queue VARCHAR(64) NOT NULL DEFAULT 'default', name VARCHAR(191) NOT NULL, payload TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, max_attempts INTEGER NOT NULL DEFAULT 3, priority INTEGER NOT NULL DEFAULT 0, available_at INTEGER NOT NULL, reserved_at INTEGER NULL, reserved_by VARCHAR(120) NULL, unique_key VARCHAR(191) NULL, last_error TEXT NULL, created_at INTEGER NOT NULL, owner VARCHAR(191) NULL );
    INSERT INTO _lyn_jobs VALUES(2,'default','export_project_csv','{"actor":"Maya","project_id":1}',1,3,0,1798048784,5,'dead',NULL,NULL,1798048784,'1');
    INSERT INTO _lyn_jobs VALUES(3,'default','auto_balance_sprint','{"actor":"Maya","project_id":1}',0,3,0,1798048784,NULL,NULL,NULL,NULL,1798048784,'1');
    CREATE TABLE _lyn_job_unique_keys ( id INTEGER PRIMARY KEY AUTOINCREMENT, queue VARCHAR(64) NOT NULL, unique_key VARCHAR(191) NOT NULL, job_id INTEGER NOT NULL, created_at INTEGER NOT NULL, UNIQUE(queue, unique_key) );
    CREATE TABLE _lyn_failed_jobs ( id INTEGER PRIMARY KEY AUTOINCREMENT, queue VARCHAR(64) NOT NULL, name VARCHAR(191) NOT NULL, payload TEXT NOT NULL, attempts INTEGER NOT NULL, exception_class VARCHAR(191) NOT NULL, error_message TEXT NOT NULL, trace TEXT NOT NULL, failed_at INTEGER NOT NULL );
    INSERT INTO _lyn_failed_jobs VALUES(1,'default','gone_job','{"a":1}',1,'LynFrameworkError','No handler registered for job ''gone_job''','',1798048795);
    CREATE TABLE _lyn_job_progress ( id INTEGER PRIMARY KEY AUTOINCREMENT, job_id INTEGER NOT NULL UNIQUE, queue VARCHAR(64) NOT NULL, name VARCHAR(191) NOT NULL, status VARCHAR(32) NOT NULL, progress INTEGER NOT NULL DEFAULT 0, message TEXT NULL, result TEXT NULL, error TEXT NULL, updated_at INTEGER NOT NULL, expires_at INTEGER NOT NULL, owner VARCHAR(191) NULL );
    INSERT INTO _lyn_job_progress VALUES(1,1,'default','export_project_csv','completed',100,'Completed','{"downloadUrl":"/api/exports/1/download","projectCode":"SFL","rows":17,"storagePath":"exports/project_sfl_job_1.csv","summary":"Exported 17 task(s) for SFL to CSV."}',NULL,1798048784,99999999999,'1');
    INSERT INTO _lyn_job_progress VALUES(3,3,'default','auto_balance_sprint','pending',0,'Queued',NULL,NULL,1798048784,99999999999,'1');
    CREATE TABLE lyn_permission_objects ( id INTEGER PRIMARY KEY AUTOINCREMENT, perm_key VARCHAR(190) NOT NULL UNIQUE, label VARCHAR(190) NOT NULL DEFAULT '', category VARCHAR(120) NOT NULL DEFAULT 'General', description TEXT, is_custom INTEGER NOT NULL DEFAULT 1, created_at TEXT, updated_at TEXT );
    CREATE TABLE lyn_roles ( id INTEGER PRIMARY KEY AUTOINCREMENT, slug VARCHAR(120) NOT NULL UNIQUE, name VARCHAR(160) NOT NULL, description TEXT, is_system INTEGER NOT NULL DEFAULT 0, created_at TEXT, updated_at TEXT );
    INSERT INTO lyn_roles VALUES(1,'admin','Administrator','Full workspace access',1,'2026-12-23T17:59:14Z','2026-12-23T17:59:14Z');
    INSERT INTO lyn_roles VALUES(3,'member','Workspace Member','Create and edit tasks, view insights',0,'2026-12-23T17:59:14Z','2026-12-23T17:59:14Z');
    CREATE TABLE lyn_role_permissions ( id INTEGER PRIMARY KEY AUTOINCREMENT, role_id INTEGER NOT NULL, permission_key VARCHAR(190) NOT NULL, UNIQUE(role_id, permission_key) );
    INSERT INTO lyn_role_permissions VALUES(1,1,'*');
    INSERT INTO lyn_role_permissions VALUES(2,3,'tasks.edit');
    INSERT INTO lyn_role_permissions VALUES(10,3,'insights.export_csv');
    INSERT INTO lyn_role_permissions VALUES(12,3,'tasks.create');
    CREATE TABLE lyn_user_groups ( id INTEGER PRIMARY KEY AUTOINCREMENT, slug VARCHAR(120) NOT NULL UNIQUE, name VARCHAR(160) NOT NULL, description TEXT, created_at TEXT, updated_at TEXT );
    INSERT INTO lyn_user_groups VALUES(1,'workspace-admins','Workspace Admins','Administrators','2026-12-23T17:59:14Z','2026-12-23T17:59:14Z');
    INSERT INTO lyn_user_groups VALUES(3,'product-qa','Product & QA Team','Members','2026-12-23T17:59:14Z','2026-12-23T17:59:14Z');
    CREATE TABLE lyn_user_group_members ( id INTEGER PRIMARY KEY AUTOINCREMENT, group_id INTEGER NOT NULL, user_id VARCHAR(120) NOT NULL, UNIQUE(group_id, user_id) );
    INSERT INTO lyn_user_group_members VALUES(1,1,'1');
    INSERT INTO lyn_user_group_members VALUES(4,3,'4');
    CREATE TABLE lyn_group_roles ( id INTEGER PRIMARY KEY AUTOINCREMENT, group_id INTEGER NOT NULL, role_id INTEGER NOT NULL, UNIQUE(group_id, role_id) );
    INSERT INTO lyn_group_roles VALUES(1,1,1);
    INSERT INTO lyn_group_roles VALUES(3,3,3);
    CREATE TABLE lyn_user_roles ( id INTEGER PRIMARY KEY AUTOINCREMENT, user_id VARCHAR(120) NOT NULL, role_id INTEGER NOT NULL, UNIQUE(user_id, role_id) );
    CREATE TABLE _lyn_live_events ( id INTEGER PRIMARY KEY AUTOINCREMENT, channel VARCHAR(191) NOT NULL, event VARCHAR(120) NOT NULL, payload TEXT NOT NULL, created_at INTEGER NOT NULL );
    INSERT INTO _lyn_live_events VALUES(27,'_lyn_job_progress','update','{"event":"update","table":"_lyn_job_progress"}',1798048795);
    CREATE TABLE _lyn_sessions (id TEXT PRIMARY KEY, data TEXT NOT NULL, expires_at INTEGER NOT NULL);
    INSERT INTO _lyn_sessions VALUES('a0677c978a7f03c15fe9b13b05307020a06903de5fb61941f76dc904ddfcde75','{"data":{"uid":1},"flash":{},"csrf":"be0072e2babf61692cf42414fb31492274d97f7458aff3c8595e2e1455e3bead","expires":99999999999,"cookie":99999999000}',99999999999);
    CREATE INDEX _lyn_sessions_expires ON _lyn_sessions (expires_at);
    INSERT INTO lyn_user_roles VALUES(1,'4',1);
    """#
}
