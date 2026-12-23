import Foundation

/// The component library that Studio's Online Explorer shows: a GitHub repository. Everything is read at one commit, and
/// `lyn-ui.lock.json` keeps which one an installed component came from.
enum RemoteRegistry {
    static let defaultRepo = "lynjsx/swift-components"
    static let defaultBranch = "main"
    static let lockFile = "lyn-ui.lock.json"
    /// The most bytes read of one file or listing: a component is a few KB
    static let maxBytes = 5_242_880
    /// How long a listing is kept, and a branch's commit: one action (a demo is two files) sees one commit
    static let listSeconds: TimeInterval = 300, commitSeconds: TimeInterval = 60

    private static let commits = Locked<[String: (sha: String, at: Date)]>([:])
    static func reset() { commits.current = [:] }

    struct File {
        let file: String, source: String, bundle: LynValue?, repo: String, branch: String, commit: String, url: String, sha256: String
        var kind: String { bundle != nil || file.hasSuffix(".lyn-ui.json") ? "bundle" : file.hasSuffix(".md") ? "markdown" : "lyn" }
    }

    // MARK: The list

    /// What the repository has: from its registry.json or, without one, from the names of its files.
    static func list(repo givenRepo: String, branch givenBranch: String, cacheDir: String?, refresh: Bool) throws -> OrderedMap {
        let repo = try checkRepo(givenRepo), branch = try checkBranch(givenBranch)
        let cache = cacheDir.map { ($0 as NSString).appendingPathComponent("remote-ui-\(LynCrypto.sha256Hex("\(repo)@\(branch)")).json") }
        if !refresh, let cache, let made = (try? FileManager.default.attributesOfItem(atPath: cache))?[.modificationDate] as? Date,
           (0..<listSeconds).contains(Date().timeIntervalSince(made)), let data = FileManager.default.contents(atPath: cache),
           var kept = (try? LynValue.parseJSON(data))?.objectValue, kept["items"]?.arrayValue != nil {
            kept["cached"] = true
            return kept
        }
        func done(_ source: String, _ items: [LynValue], _ commit: String?) -> OrderedMap {
            let words = { (key: String) -> [LynValue] in
                Set(items.flatMap { i in i[key]?.stringValue.map { [$0] } ?? i[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }.filter { !$0.isEmpty }).sorted().map { .string($0) }
            }
            let out = OrderedMap([
                ("repo", .string(repo)), ("branch", .string(branch)), ("commit", commit.map { .string($0) } ?? .null), ("source", .string(source)),
                ("empty", .bool(items.isEmpty)), ("cached", false), ("categories", .array(words("category"))), ("tags", .array(words("tags"))), ("items", .array(items))
            ])
            if let cache { try? Files.write(LynValue.object(out).toJSONString(), to: cache, overwrite: true) }
            return out
        }
        guard let commit = try resolve(repo, branch) else { return done("github", [], nil) } // no such branch, or no commits yet

        let listing = try fetch("https://raw.githubusercontent.com/\(repo)/\(commit)/registry.json")
        if listing.status == 200, let data = try? LynValue.parseJSON(listing.body, maxDepth: 32), data.objectValue != nil || data.arrayValue != nil {
            return done("registry.json", (data["components"]?.arrayValue ?? data.arrayValue ?? []).compactMap { entry($0, repo, commit) }, commit)
        }
        let tree = try fetch("https://api.github.com/repos/\(repo)/git/trees/\(commit)?recursive=1")
        if [404, 409].contains(tree.status) { return done("github", [], commit) }
        guard tree.status == 200 else { throw LynFrameworkError("Could not query GitHub repository \(repo) (HTTP \(tree.status))") }
        let nodes = (try? LynValue.parseJSON(tree.body))?["tree"]?.arrayValue ?? []
        return done("github-tree", fromPaths(nodes.compactMap { $0["type"]?.stringValue == "blob" ? $0["path"]?.stringValue : nil }, repo, commit), commit)
    }

    private static func entry(_ e: LynValue, _ repo: String, _ commit: String) -> LynValue? {
        func text(_ values: LynValue?..., or fallback: String = "") -> String {
            for v in values { switch v { case .string(let s)?: return s; case .int?, .double?: return v!.coercedString; default: continue } }
            return fallback
        }
        func path(_ key: String, _ allowed: (String) -> Bool) -> String? {
            guard let given = e[key]?.stringValue else { return nil }
            let p = String(given.drop { $0 == "/" })
            return allowed(p) ? p : nil
        }
        guard let file = path("file", isComponent) else { return nil }
        let by = e["contributor"] ?? .null
        let site = text(by["website"], e["website"]).trimmingCharacters(in: .whitespacesAndNewlines)
        return item(
            repo, commit, name: text(e["name"], or: baseName(file)), version: text(e["version"], or: "1.0.0"), description: text(e["description"]),
            category: text(e["category"], or: "General"), author: text(by["name"], e["author"], or: owner(repo)), website: isWebsite(site) ? site : nil,
            date: text(by["date"], e["contributedAt"], e["date"]), tags: (e["tags"]?.arrayValue ?? []).map { text($0) }.filter { !$0.isEmpty },
            file: file, demo: path("demo", isReadable), docs: path("docs", isReadable), faq: path("faq", isReadable), image: path("image", isImage)
        )
    }

    private static func item(
        _ repo: String, _ commit: String, name: String, version: String = "1.0.0", description: String, category: String, author: String, website: String?, date: String = "",
        tags: [String], file: String, demo: String? = nil, docs: String? = nil, faq: String? = nil, image: String? = nil
    ) -> LynValue {
        func opt(_ s: String?) -> LynValue { s.map { .string($0) } ?? .null }
        return .object([
            ("name", .string(name)), ("version", .string(version)), ("description", .string(description)), ("category", .string(category)),
            ("author", .string(author)), ("website", opt(website)), ("contributedAt", .string(date)), ("tags", .array(tags.map { .string($0) })),
            ("file", .string(file)), ("demo", opt(demo)), ("docs", opt(docs)), ("faq", opt(faq)), ("image", opt(image)),
            ("imageUrl", opt(image.map { rawUrl(repo, commit, $0) })), ("kind", .string(file.hasSuffix(".lyn-ui.json") ? "bundle" : "lyn"))
        ])
    }

    /// `components/<Category>/<Name>/{component,demo,docs,faq,preview}/...`, the same without a category, and files by themselves.
    private static func fromPaths(_ paths: [String], _ repo: String, _ commit: String) -> [LynValue] {
        struct Found { let name: String, category: String; var parts: [String: String] = [:] }
        var keys: [String] = [], found: [String: Found] = [:], single: [String] = []
        for path in paths {
            var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if parts.first == "components" { parts.removeFirst() }
            let sections: Set = ["component", "demo", "docs", "faq", "preview"]
            let isName = { (s: String) in !s.isEmpty && s.utf8.allSatisfy { ($0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x5F || $0 == 0x2D } }
            if let at = parts.dropLast().firstIndex(where: sections.contains), at == 1 || at == 2, parts[..<at].allSatisfy(isName) {
                let name = parts[at - 1]
                let category = at == 2 ? parts[0].split { $0 == "-" || $0 == "_" }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") : "Components"
                let key = "\(category)/\(name)"
                if found[key] == nil { keys.append(key); found[key] = Found(name: name, category: category) }
                let fits = parts[at] == "component" ? isComponent(path) : parts[at] == "preview" ? isImage(path) : isReadable(path)
                if fits, found[key]?.parts[parts[at]] == nil { found[key]?.parts[parts[at]] = path }
            } else if isComponent(path) {
                single.append(path)
            }
        }
        let site = "https://github.com/\(owner(repo))"
        func kind(_ file: String) -> String { file.hasSuffix(".lyn-ui.json") ? "bundle" : "lyn" }
        return keys.compactMap { key in
            guard let f = found[key], let file = f.parts["component"] else { return nil }
            return item(
                repo, commit, name: f.name, description: "Component package from \(repo)", category: f.category, author: owner(repo), website: site,
                tags: [f.category.lowercased(), kind(file)] + ["demo", "docs", "faq"].filter { f.parts[$0] != nil },
                file: file, demo: f.parts["demo"], docs: f.parts["docs"], faq: f.parts["faq"], image: f.parts["preview"]
            )
        } + single.map { file in
            let folder = ((file as NSString).deletingLastPathComponent as NSString).lastPathComponent
            let category = folder.isEmpty ? "General" : folder.prefix(1).uppercased() + folder.dropFirst()
            return item(repo, commit, name: baseName(file), description: "Component from \(repo) (\(file))", category: category, author: owner(repo), website: site, tags: [category.lowercased(), kind(file)], file: file)
        }
    }

    // MARK: One file

    /// A file at the commit that `branch` (or a commit) is.
    static func preview(_ given: String, repo givenRepo: String, branch givenBranch: String) throws -> File {
        let repo = try checkRepo(givenRepo), branch = try checkBranch(givenBranch)
        let file = String(given.drop { $0 == "/" })
        guard isReadable(file) else { throw LynFrameworkError("Invalid remote component file path: '\(file.prefix(200))'") }
        guard let commit = try resolve(repo, branch) else { throw LynFrameworkError("\(repo) has no branch or commit '\(branch)'") }
        let url = rawUrl(repo, commit, file)
        var answer = try fetch(url)
        if answer.status >= 500 {
            // GitHub's file server has hiccups that its API doesn't
            let api = try fetch("https://api.github.com/repos/\(repo)/contents/\(encoded(file))?ref=\(commit)")
            if api.status == 200, let text = (try? LynValue.parseJSON(api.body))?["content"]?.stringValue, let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) { answer = (200, data) }
        }
        guard answer.status == 200 else { throw LynFrameworkError("Could not fetch \(file) from \(repo) (HTTP \(answer.status))") }
        let text = String(decoding: answer.body, as: UTF8.self)
        let bundle = file.hasSuffix(".lyn-ui.json") ? (try? LynValue.parseJSON(text, maxDepth: 32)).flatMap { $0.objectValue == nil ? nil : $0 } : nil
        return File(file: file, source: bundle?["source"]?.stringValue ?? text, bundle: bundle, repo: repo, branch: branch, commit: commit, url: url, sha256: LynCrypto.sha256Hex(answer.body))
    }

    /// The commit a branch is at (a commit is itself, without asking), or nil when there is none.
    static func resolve(_ repo: String, _ branch: String) throws -> String? {
        if isCommit(branch) { return branch.lowercased() }
        let key = "\(repo)@\(branch)"
        if let known = commits.withLock({ $0[key] }), (0..<commitSeconds).contains(Date().timeIntervalSince(known.at)) { return known.sha }
        let answer = try fetch("https://api.github.com/repos/\(repo)/commits/\(branch)")
        // 404: no such repository or branch; 409: an empty repository; 422: no commit has that name
        if [404, 409, 422].contains(answer.status) { return nil }
        if [301, 302, 307, 308].contains(answer.status) { throw LynFrameworkError("\(repo) has moved on GitHub: use its current owner/name") }
        guard answer.status == 200, let sha = (try? LynValue.parseJSON(answer.body))?["sha"]?.stringValue, isCommit(sha) else {
            // Not the branch's name instead: then nothing would say which code was installed
            let limited = [403, 429].contains(answer.status) ? ": GitHub's limit for this address is reached, try again later" : ""
            throw LynFrameworkError("Could not resolve \(repo)@\(branch) to a commit (HTTP \(answer.status))\(limited)")
        }
        commits.withLock { $0[key] = (sha.lowercased(), Date()) }
        return sha.lowercased()
    }

    // MARK: Installing

    /// Puts a component of the repository into the project, and into its lock file. `commit`: the one the user looked at,
    /// whatever the branch is at by now.
    static func install(_ given: String, repo: String, branch: String, commit: String?, in project: LynProject, force: Bool) throws -> (path: String, commit: String, sha256: String) {
        let file = String(given.drop { $0 == "/" })
        guard isComponent(file) else { throw LynFrameworkError("Only .lyns, .lswift or .lyn-ui.json component files can be installed: '\(file.prefix(200))'") }
        let found = try preview(file, repo: repo, branch: commit ?? branch)
        let lock = (project.rootDir as NSString).appendingPathComponent(lockFile)
        for (_, e) in try read(lock) where e["repo"]?.stringValue == found.repo && e["file"]?.stringValue == file && e["commit"]?.stringValue == found.commit && e["sourceSha256"]?.stringValue != found.sha256 {
            throw LynFrameworkError("\(file) from \(found.repo)@\(found.commit) doesn't match the sha256 in \(lockFile): the download was changed on the way, nothing was installed")
        }
        let path: String
        if let bundle = found.bundle {
            path = try UiKit.install(bundle.toJSONString(), in: project, force: force)
        } else if file.hasSuffix(".lyn-ui.json") {
            path = try UiKit.install(found.source, in: project, force: force) // (says what is wrong with it)
        } else {
            path = try UiKit.write(found.source, name: UiKit.safeName(baseName(file)), in: project, force: force)
        }
        let sha = LynCrypto.sha256Hex(try Data(contentsOf: URL(fileURLWithPath: path)))
        let entry = LynValue.object([
            ("repo", .string(found.repo)), ("branch", .string(try checkBranch(branch))), ("commit", .string(found.commit)), ("file", .string(file)), ("url", .string(found.url)),
            ("sourceSha256", .string(found.sha256)), ("sha256", .string(sha)), ("installedAt", .string(ISO8601DateFormatter().string(from: Date())))
        ])
        try project.whileChanging { // (another install may have added its own since)
            var all = try read(lock)
            all[project.relativePath(path)] = entry
            let sorted = OrderedMap(all.dictionary.keys.sorted().map { ($0, all[$0] ?? .null) })
            try Files.write(LynValue.object([("lockfileVersion", 1), ("components", .object(sorted))]).toJSONString(pretty: true) + "\n", to: lock, overwrite: true)
        }
        return (path, found.commit, sha)
    }

    private static func read(_ lock: String) throws -> OrderedMap {
        guard let data = FileManager.default.contents(atPath: lock) else { return OrderedMap() }
        if data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) { return OrderedMap() }
        // Never written over when it can't be read: it is the record of what was installed
        guard let all = (try? LynValue.parseJSON(data))?["components"]?.objectValue else { throw LynFrameworkError("\(lock) is not a Lyn UI lock file") }
        return all
    }

    // MARK: Checks

    static func isCommit(_ text: String) -> Bool { text.wholeMatch(of: /[0-9a-fA-F]{40}|[0-9a-fA-F]{64}/) != nil }

    private static func checkRepo(_ given: String) throws -> String {
        let repo = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard repo.wholeMatch(of: /[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+/) != nil, !repo.split(separator: "/").contains(where: { $0.allSatisfy { $0 == "." } }) else {
            throw LynFrameworkError("Invalid GitHub repository format '\(repo.prefix(200))' (expected owner/repo)")
        }
        return repo
    }

    private static func checkBranch(_ given: String) throws -> String {
        let branch = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard branch.wholeMatch(of: /[A-Za-z0-9_.\/-]+/) != nil, !branch.contains("..") else { throw LynFrameworkError("Invalid branch name: '\(branch.prefix(200))'") }
        return branch
    }

    private static func isSafe(_ given: String) -> Bool { let file = Html.signs(given); return !file.isEmpty && !file.hasPrefix("/") && !file.contains("..") && !file.contains("\\") && !file.unicodeScalars.contains { $0.value < 0x20 } }
    private static func isComponent(_ file: String) -> Bool { isSafe(file) && (SourceFile.isSource(file) || file.hasSuffix(".lyn-ui.json")) }
    private static func isReadable(_ file: String) -> Bool { isComponent(file) || isSafe(file) && file.hasSuffix(".md") }
    private static func isImage(_ file: String) -> Bool { isSafe(file) && ["svg", "png", "jpg", "jpeg", "webp"].contains((file as NSString).pathExtension.lowercased()) }
    private static func isWebsite(_ url: String) -> Bool { url.lowercased().contains(/^https?:\/\/[^\s\/]/) && URL(string: url)?.host != nil }
    private static func owner(_ repo: String) -> String { String(repo.prefix { $0 != "/" }) }
    static func baseName(_ file: String) -> String {
        let name = (file as NSString).lastPathComponent
        return name.hasSuffix(".lyn-ui.json") ? String(name.dropLast(12)) : SourceFile.withoutExtension(name)
    }

    /// (a `?` or `#` in a file's name would end the path, and another file would be read than the one shown)
    private static func encoded(_ file: String) -> String {
        file.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")) ?? ""
    }
    private static func rawUrl(_ repo: String, _ commit: String, _ file: String) -> String { "https://raw.githubusercontent.com/\(repo)/\(commit)/\(encoded(file))" }

    /// No redirects: a file and its commit are read from GitHub itself or not at all.
    private static func fetch(_ url: String) throws -> (status: Int, body: Data) {
        var last = (status: 503, body: Data())
        for attempt in 1...3 {
            if attempt > 1 { Thread.sleep(forTimeInterval: 0.15 * Double(attempt - 1)) }
            do {
                let answer = try Outbound.request(method: "GET", url: url, headers: ["User-Agent": "lyn-studio", "Accept": "application/vnd.github+json"], timeout: 8)
                guard answer.body.count <= maxBytes else { throw LynFrameworkError("\(url) is larger than \(maxBytes) bytes") }
                last = (answer.status, answer.body)
                if ![502, 503, 504].contains(answer.status) { return last }
            } catch let e as LynFrameworkError { throw e } catch {
                if attempt == 3 { throw LynFrameworkError("Failed to fetch \(url): \(error.localizedDescription)") }
            }
        }
        return last
    }
}
