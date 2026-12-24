/// Sign-in, and what is behind it, of the apps that `lyns new` makes.
extension Scaffold {
    static let accounts: [(path: String, text: String)] = [
        ("ui/pages/register.lyns", #"""
        import LynSwift

        @RateLimit(max: 5, decaySeconds: 60)
        func signUp(name: String, email: String, password: String) throws {
            let clean = try validate(
                ["name": .string(name.trimmingCharacters(in: .whitespaces)), "email": .string(email.trimmingCharacters(in: .whitespaces).lowercased()), "password": .string(password)],
                ["name": "required|max:80", "email": "required|email|max:190", "password": "required|min:8|max:200"]
            )
            // Before the look for the address, so that the answer takes as long when there is an account with it
            let hash = Auth.hash(password)
            if try db("users").where("email", clean["email"]!).exists() { throw RpcError("There is an account with this email", status: 422) }
            let id = try db("users").insert(["name": clean["name"]!, "email": clean["email"]!, "password": .string(hash), "created_at": .string(ISO8601DateFormatter().string(from: Date()))])
            Auth.login(["id": .int(Int64(id)), "name": clean["name"]!, "email": clean["email"]!])
        }

        func Register() throws -> LynNode {
            if Auth.check() { try Page.redirect("/dashboard") }
            Page.title("Sign up")
            var name = state("")
            var email = state("")
            var password = state("")
            var message = state("")
            return (
                <article class="card">
                    <h1>Sign up</h1>
                    <form onSubmit={(e) => {
                        e.preventDefault()
                        do { try signUp(name: name, email: email, password: password); window.location.assign("/dashboard") }
                        catch { message = error.localizedDescription }
                    }}>
                        <label>Name <input name="name" autocomplete="name" value={name} onInput={(e) => name = e.target.value} required /></label>
                        <label>Email <input name="email" type="email" autocomplete="email" value={email} onInput={(e) => email = e.target.value} required /></label>
                        <label>Password (8 characters or more) <input name="password" type="password" autocomplete="new-password" value={password} onInput={(e) => password = e.target.value} required /></label>
                        <button>Sign up</button>
                    </form>
                    <p class="error" role="alert">{message}</p>
                    <p>You have an account? <a href="/login">Sign in</a></p>
                </article>
            )
        }

        """#),
        ("ui/pages/login.lyns", #"""
        import LynSwift

        @RateLimit(max: 10, decaySeconds: 60)
        @RateLimit(max: 10, decaySeconds: 300, by: "email")
        func signIn(email: String, password: String) throws {
            // (it takes as long for an address without an account)
            guard password.count <= 200, Auth.attempt(identifier: email.trimmingCharacters(in: .whitespaces).lowercased(), password: password) != nil else {
                throw RpcError("Wrong email or password", status: 401)
            }
        }

        func Login() throws -> LynNode {
            if Auth.check() { try Page.redirect("/dashboard") }
            Page.title("Sign in")
            var email = state("")
            var password = state("")
            var message = state("")
            return (
                <article class="card">
                    <h1>Sign in</h1>
                    <form onSubmit={(e) => {
                        e.preventDefault()
                        do { try signIn(email: email, password: password); window.location.assign("/dashboard") }
                        catch { message = error.localizedDescription }
                    }}>
                        <label>Email <input name="email" type="email" autocomplete="email" value={email} onInput={(e) => email = e.target.value} required /></label>
                        <label>Password <input name="password" type="password" autocomplete="current-password" value={password} onInput={(e) => password = e.target.value} required /></label>
                        <button>Sign in</button>
                    </form>
                    <p class="error" role="alert">{message}</p>
                    <p>No account yet? <a href="/register">Sign up</a></p>
                </article>
            )
        }

        """#),
        ("ui/pages/dashboard.lyns", #"""
        import LynSwift

        func signOut() { Auth.logout() }

        @Auth
        func Dashboard() -> LynNode {
            Page.title("Dashboard")
            let name = Auth.user()?["name"]?.stringValue ?? ""
            return (
                <article class="card">
                    <h1>Hello, {name}</h1>
                    <p>Only people who are signed in see this page.</p>
                    <button onClick={() => { signOut(); window.location.assign("/login") }}>Sign out</button>
                </article>
            )
        }

        """#),
        ("database/migrations/2026_01_01_000001_create_users_table.sql", """
        CREATE TABLE IF NOT EXISTS users (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name VARCHAR(160) NOT NULL,
            email VARCHAR(190) NOT NULL UNIQUE,
            password VARCHAR(255) NOT NULL,
            role VARCHAR(64) NOT NULL DEFAULT 'member',
            created_at TEXT NULL
        );
        -- down
        DROP TABLE IF EXISTS users;

        """)
    ]

    static let projects: [(path: String, text: String)] = [
        ("ui/pages/projects.lyns", #"""
        import LynSwift

        struct Project: Codable {
            let id: Int
            let name: String
        }

        // Of whoever is signed in. (The browser can't call it: no handler does)
        func myProjects() throws -> [Project] {
            try db("projects").where("user_id", .string(Auth.id() ?? "")).orderBy("id", "DESC").limit(200).get().map { try LynJson.decode(.object($0)) }
        }

        // @Auth on each function that a handler calls, not only on the page: anyone can call them. And each keeps to the caller's own rows
        @Auth
        func addProject(name: String) throws -> [Project] {
            let clean = try validate(["name": .string(name.trimmingCharacters(in: .whitespaces))], ["name": "required|max:80"])
            try db("projects").insert(["user_id": .string(Auth.id() ?? ""), "name": clean["name"]!])
            return try myProjects()
        }

        @Auth
        func removeProject(id: Int) throws -> [Project] {
            let gone = try db("projects").where("id", .int(Int64(id))).where("user_id", .string(Auth.id() ?? "")).delete()
            if gone == 0 { throw RpcError("You have no such project", status: 404) }
            return try myProjects()
        }

        @Auth
        func Projects() throws -> LynNode {
            Page.title("Projects")
            var projects: [Project] = state(try myProjects())
            var name = state("")
            var message = state("")
            return (
                <article class="card">
                    <h1>Projects</h1>
                    <form onSubmit={(e) => {
                        e.preventDefault()
                        do { projects = try addProject(name: name); name = ""; message = "" } catch { message = error.localizedDescription }
                    }}>
                        <label>A new project <input name="name" value={name} onInput={(e) => name = e.target.value} required /></label>
                        <button>Add</button>
                    </form>
                    <p class="error" role="alert">{message}</p>
                    <ul>{projects.map { p in
                        <li key={p.id}>{p.name} <button type="button" onClick={() => {
                            do { projects = try removeProject(id: p.id); message = "" } catch { message = error.localizedDescription }
                        }}>Delete</button></li>
                    }}</ul>
                </article>
            )
        }

        """#),
        ("ui/pages/settings.lyns", #"""
        import LynSwift

        @Auth
        func saveName(name: String) throws {
            let clean = try validate(["name": .string(name.trimmingCharacters(in: .whitespaces))], ["name": "required|max:80"])
            try db("users").where("id", .string(Auth.id() ?? "")).update(["name": clean["name"]!])
            // Auth.user() is the copy made when the user signed in
            if let row = try db("users").where("id", .string(Auth.id() ?? "")).first() { Auth.login(row) }
        }

        @Auth
        func Settings() -> LynNode {
            Page.title("Settings")
            var name = state(Auth.user()?["name"]?.stringValue ?? "")
            var message = state("")
            let email = Auth.user()?["email"]?.stringValue ?? ""
            return (
                <article class="card">
                    <h1>Settings</h1>
                    <p>{email}</p>
                    <form onSubmit={(e) => {
                        e.preventDefault()
                        do { try saveName(name: name); message = "Saved" } catch { message = error.localizedDescription }
                    }}>
                        <label>Name <input name="name" value={name} onInput={(e) => name = e.target.value} required /></label>
                        <button>Save</button>
                    </form>
                    <p role="status">{message}</p>
                </article>
            )
        }

        """#),
        ("database/migrations/2026_01_01_000002_create_projects_table.sql", """
        CREATE TABLE projects (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            name VARCHAR(80) NOT NULL,
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        );
        CREATE INDEX projects_user_id ON projects (user_id);
        -- down
        DROP TABLE projects;

        """)
    ]
}
