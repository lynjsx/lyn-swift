import Foundation

/// The folder that lyn.json's `cache` names: what of it is Lyn's, and `lyns clear`. The setting can name a folder that holds
/// other things too, or by mistake the app's own: nothing is deleted there but what Lyn has made.
struct CacheFolder {
    let path: String
    /// Whether nobody else has files here: this name is Lyn's.
    var isOwn: Bool { (path as NSString).lastPathComponent == ".lyn-cache" }

    // MARK: What Lyn makes

    /// The package that lyns builds the app from begins with this.
    static let packageHead = "// swift-tools-version: 6.0\n// Written by lyns: "

    /// A file in `generated/`, which lyns can only tell by its text.
    static func isGenerated(_ file: String) -> Bool { begins(file, with: "import LynSwift; import Foundation\n#sourceLocation(file: ") }

    /// The name of a file in `studio/mail` or `studio/runs`.
    static func isActivity(_ name: String) -> Bool { name.wholeMatch(of: /[0-9]{16}-[0-9a-f]{8}(-[0-9a-f]{40})?\.(json|run)(\.[0-9a-f]{16}\.tmp)?/) != nil }

    /// The name of a page in `studio-demos`.
    static func isDemo(_ name: String) -> Bool { name.wholeMatch(of: /[0-9a-f]{24}\.html/) != nil }

    /// Whether lyns may write its package into this folder, where it deletes the sources it doesn't know: they are its own.
    /// It says so first, so that a build that was stopped is known as well.
    func claimApp(_ dir: String) throws {
        let package = dir + "/Package.swift", sources = dir + "/Sources"
        if Self.begins(package, with: Self.packageHead) || isOwn { return }
        if Self.kind(package) != nil || Self.kind(sources) != nil {
            throw LynFrameworkError("\(dir) has code that lyns didn't make: name another folder as \"cache\" in lyn.json")
        }
        try Files.makeFolder(dir)
        try Files.write(Self.packageHead + "\n", to: package)
    }

    /// A file with this path in the cache folder is Lyn's. (`app`, `lsp` and `generated` are names that others use too.)
    private func isOurs(_ rel: String) -> Bool {
        let name = (rel as NSString).lastPathComponent
        switch (rel as NSString).deletingLastPathComponent {
        case "": return rel.wholeMatch(of: /project\.lock|studio-profiler\.json(\.[0-9a-f]{16}\.tmp)?|remote-ui-[0-9a-f]{64}\.json(\.[0-9a-f]{16}\.tmp)?/) != nil
        case "generated": return name.hasSuffix(".swift") && Self.isGenerated(path + "/" + rel)
        case "lsp": return name.wholeMatch(of: /file[0-9]+\.swift/) != nil
        case "studio-demos": return name == "lock" || Self.isDemo(name)
        case "studio": return name.wholeMatch(of: /(on|schedule)\.json(\.[0-9a-f]{16}\.tmp)?|schedule\.lock/) != nil
        case "studio/mail": return Self.isActivity(name)
        case "studio/runs": return Self.isActivity(name) || name.wholeMatch(of: /[0-9a-f]{40}\.lock/) != nil
        default: return false
        }
    }

    private static let folders: Set<String> = ["generated", "lsp", "studio-demos", "studio", "studio/mail", "studio/runs"]

    // MARK: What the app has

    /// What of the app is in this folder, or is this folder: "the app itself", "the app's ui". Nil for nothing.
    func holds(_ config: LynProjectConfig) -> String? {
        guard let here = Self.identity(path) else { return nil }
        func isIn(_ item: String) -> Bool {
            guard let real = realpath(item, nil) else { return false }
            defer { free(real) }
            var at = String(cString: real)
            while true {
                if Self.identity(at) == here { return true }
                if at == "/" || at.isEmpty { return false }
                at = (at as NSString).deletingLastPathComponent
            }
        }
        if isIn(config.rootDir) { return "the app itself" }
        let own = config.sourceFolders + [config.pagesDir, config.componentsDir].compactMap { $0 } + [config.publicDir, config.migrationsDir, config.database]
            + [config.bootstrap].compactMap { $0 } + ["app", "storage", "tests", "lyn.json", ".env", ".git"]
        for item in own {
            let whole = LynProjectConfig.resolve(item, in: config.rootDir)
            // Each folder on the way there, too: `public` can be a link to elsewhere, and what is behind it is the app's as well
            var at = whole
            while at.count > 1, at != config.rootDir {
                if isIn(at) { return "the app's \(whole.hasPrefix(config.rootDir + "/") ? String(whole.dropFirst(config.rootDir.count + 1)) : whole)" }
                at = (at as NSString).deletingLastPathComponent
            }
        }
        return nil
    }

    // MARK: Clear

    /// Deletes what Lyn has made here; all of it when the folder is `.lyn-cache`. Links are deleted, never followed.
    func clear() throws {
        guard let kind = Self.kind(path) else { return }
        if kind != S_IFLNK, isOwn { return try delete(path) }
        // Of a folder with another name only what Lyn made goes, and of a link only what is behind it
        try sweep("")
        if kind != S_IFLNK { rmdir(path) } // (only when it is empty)
    }

    private func sweep(_ rel: String) throws {
        let app = path + "/app"
        for name in try Self.names(path + "/" + rel) {
            let inside = rel.isEmpty ? name : rel + "/" + name, at = path + "/" + inside
            if Self.kind(at) != S_IFDIR {
                if isOurs(inside) { try delete(at) }
            } else if Self.folders.contains(inside) {
                try sweep(inside)
                rmdir(at)
            } else if inside == "app" {
                if Self.begins(app + "/Package.swift", with: Self.packageHead) {
                    for ours in ["Sources/App", ".build", "Package.resolved", ".swiftpm", "Package.swift"] where Self.kind(app + "/" + ours) != nil { try delete(app + "/" + ours) }
                    rmdir(app + "/Sources")
                } else if try Self.names(app) == [".build"] { try delete(app + "/.build") } // (of Studio's demos, without a build of the app)
                rmdir(app)
            }
        }
    }

    private func delete(_ item: String) throws {
        if Self.kind(item) == S_IFDIR {
            for name in try Self.names(item) { try delete(item + "/" + name) }
            if rmdir(item) != 0, errno != ENOENT { throw LynFrameworkError("\(item) can't be deleted: \(Files.problem())") }
        } else if unlink(item) != 0, errno != ENOENT { throw LynFrameworkError("\(item) can't be deleted: \(Files.problem())") }
    }

    // MARK: Files

    private static func names(_ dir: String) throws -> [String] {
        do { return try FileManager.default.contentsOfDirectory(atPath: dir) } catch {
            if kind(dir) == nil { return [] }
            throw LynFrameworkError("\(dir) can't be deleted: it can't be read")
        }
    }

    /// What is at this path itself; nil for nothing.
    private static func kind(_ path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    private struct Identity: Equatable { let device: UInt64, inode: UInt64 }
    /// The same for two spellings of one folder, and for a link to it.
    private static func identity(_ path: String) -> Identity? {
        var info = stat()
        return stat(path, &info) == 0 ? Identity(device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(truncatingIfNeeded: info.st_ino)) : nil
    }

    private static func begins(_ file: String, with text: String) -> Bool {
        guard kind(file) == S_IFREG, let h = FileHandle(forReadingAtPath: file) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: text.utf8.count)) == Data(text.utf8)
    }
}
