import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
import CLynJail
#endif

/// The page of a demo in Studio's Online Explorer: a component and its example, from a repository, as an app of their own.
/// That is somebody else's code, so nothing of it runs in this program or gets into the project:
///
/// - it is compiled and run in a folder of its own, which is removed afterwards. Only the demo's functions are compiled, with
///   the package and the build settings of Lyn: it brings no plugin, no macro and no C module, which would run in the build;
/// - what reaches under Swift's rules is refused before that (`refusal`);
/// - `swift build` gets only what it needs of the environment, and the program nothing: no `.env`, no keys, no tokens;
/// - the program can read its folder and the system's libraries, and print. It can't reach the network, write a file or start
///   a program: macOS's sandbox sees to that, and on Linux Landlock and seccomp. Where there is neither, it isn't run;
/// - both have limits of time, output and memory, and everything that they started ends with them;
/// - one is made at a time.
///
/// It is a layer, not a container. So Studio asks before it runs what isn't of the default repository, and the browser shows
/// the page in a frame with an origin of its own (`headers`).
enum RemoteDemo {
    /// Of whatever a demo answers. `sandbox` gives it an origin of its own, also when its address is opened outside the frame.
    static let headers = [
        ("Cache-Control", "no-store"),
        ("Content-Security-Policy", "sandbox allow-scripts; frame-ancestors 'self'; form-action 'none'; base-uri 'none'"),
        ("Referrer-Policy", "no-referrer"),
        ("X-Content-Type-Options", "nosniff"),
        ("X-Frame-Options", "SAMEORIGIN")
    ]
    static let product = "LynStudioDemo"
    private static let environment = ["PATH", "HOME", "USER", "LANG", "LC_ALL", "TZ", "DEVELOPER_DIR", "SDKROOT", "TOOLCHAINS", "CLANG_MODULE_CACHE_PATH", "SWIFTPM_MODULECACHE_OVERRIDE", "LD_LIBRARY_PATH"]
    private static let maxMemory: UInt64 = 512 * 1_048_576
    /// How many pages stay in the cache folder
    private static let kept = 20

    /// The program that puts limits on a demo before it starts, on Linux: this one, when it is `lyns` or an app that `lyns` made.
    static let launcher = Locked<String?>(nil)
    static let jailFlag = "--run-demo"
    /// Swift reads a program's arguments from /proc on Linux, which a demo can't open: it has none, and this in its environment.
    private static let pageKey = "LYN_DEMO_PAGE"
    static func pageToShow() -> String? { ProcessInfo.processInfo.environment[pageKey] }

    /// The page, made again only when something of it changed.
    static func page(component: String, demo: String, title: String, project: LynProject, scratch: String? = nil, seconds: Double = 10) throws -> String {
        guard let scan = try? FileScan(Src(demo, file: "demo.lyns")), scan.functions.contains(where: { $0.name == "Demo" }) else { throw LynFrameworkError("The demo has no component Demo") }
        let folder = (project.cacheDir as NSString).appendingPathComponent("studio-demos")
        let key = LynCrypto.sha256Hex([CliApplication.version, component, demo, title].map { "\($0.utf8.count):\($0)" }.joined()).prefix(24)
        let file = (folder as NSString).appendingPathComponent("\(key).html")
        if let made = try? String(contentsOfFile: file, encoding: .utf8) { return made }
        return try Files.locked((folder as NSString).appendingPathComponent("lock")) {
            if let made = try? String(contentsOfFile: file, encoding: .utf8) { return made } // (somebody else waited for the same one)
            let html = try make(component, demo, title, scratch ?? (project.cacheDir as NSString).appendingPathComponent("app/.build"), seconds)
            try Files.write(html, to: file, overwrite: true)
            forgetOld(folder)
            return html
        }
    }

    /// What a component and its example have no use for. The sandbox holds without this too: it keeps a demo from getting ready
    /// something that happens before its page, or in place of a function of Swift or C.
    private static let modules: Set<String> = ["Foundation", "FoundationEssentials", "Glibc", "Darwin", "Dispatch", "LynSwift", "Observation", "Synchronization"]
    static func refusal(_ source: String, file: String) -> String? {
        let src = Src(source, file: file)
        guard let toks = try? Lexer.tokens(src, 0..<src.chars.count) else { return nil } // (then it doesn't build either)
        func no(_ what: String, _ t: Tok) -> String { "\(file):\(src.line(t.range.lowerBound)): \(what)" }
        // Attributes and macros are looked for in the whole text, also between tags and in a string's \( ): nobody needs to write them there
        for (pattern, what) in [
            ("@\\s*`?_[A-Za-z]\\w*", "a demo can't use attributes that begin with _"),
            ("@\\s*`?(c|cdecl|section|used|main|implementation)\\b", "a demo can't use this attribute"),
            ("#\\s*externalMacro\\b", "a demo can't have a macro")
        ] {
            guard let r = src.text.range(of: pattern, options: .regularExpression) else { continue }
            return "\(file):\(src.line(src.text.distance(from: src.text.startIndex, to: r.lowerBound))): \(what): \(src.text[r])"
        }
        for (i, t) in toks.enumerated() where t.kind == .ident {
            if t.text == "macro", toks[i + 1].kind == .ident, !toks[i + 1].newline { return no("a demo can't have a macro", t) }
            guard t.text == "import", i == 0 || toks[i - 1].text != "." else { continue }
            var name = toks[i + 1]
            if ["struct", "class", "enum", "protocol", "typealias", "func", "let", "var"].contains(name.text), i + 2 < toks.count { name = toks[i + 2] }
            let module = name.text.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            if !modules.contains(module) { return no("a demo can't import \(module.isEmpty ? "this" : module), only \(modules.sorted().joined(separator: ", "))", t) }
        }
        return nil
    }

    private static func make(_ component: String, _ demo: String, _ title: String, _ scratch: String, _ seconds: Double) throws -> String {
        for (source, file) in [(component, "component.lyns"), (demo, "demo.lyns")] { if let why = refusal(source, file: file) { throw LynFrameworkError("The demo isn't run: \(why)") } }
        var template = Array((FilePermissions.temporaryFolder.current as NSString).appendingPathComponent("lyn-demo-XXXXXX").utf8CString)
        guard let made = mkdtemp(&template), let folder = Files.real(String(cString: made)) else { throw LynFrameworkError("There is no folder for the demo") }
        defer { try? FileManager.default.removeItem(atPath: folder) }
        func path(_ name: String) -> String { (folder as NSString).appendingPathComponent(name) }
        do {
            try Files.write(LynValue.object([("name", .string(title)), ("navigation", "mpa")]).toJSONString(), to: path("app/lyn.json"))
            try Files.write(component, to: path("app/ui/components/component.lyns"))
            try Files.write(demo, to: path("app/ui/components/demo.lyns"))
            try Files.write("@Route(\"/\")\nfunc LynStudioDemoPage() -> LynNode {\n    return (<Demo />)\n}\n", to: path("app/ui/pages/index.lyns"))
            let exe = try build(path("app"), scratch)
            // What it may read is only this
            try Files.makeFolder(path("run"))
            try FileManager.default.copyItem(atPath: exe, toPath: path("run/demo"))
            for files in ["LynSwift_LynSwift.bundle", "LynSwift_LynSwift.resources"] {
                let from = ((exe as NSString).deletingLastPathComponent as NSString).appendingPathComponent(files)
                if FileManager.default.fileExists(atPath: from) { try FileManager.default.copyItem(atPath: Files.real(from) ?? from, toPath: path("run/\(files)")) }
            }
            try Files.write(String(contentsOfFile: path("app/lyn.json"), encoding: .utf8), to: path("run/lyn.json"))
            let html = try run(path("run"), seconds)
            // The runtime comes with the page: its frame has another origin, and nothing of the app to ask
            let linked = "<script src=\"\(BrowserRuntime.defaultPath)?v=\(BrowserRuntime.version)\" data-lyn-runtime></script>"
            // (its code can end the program, with nothing wrong as far as that says)
            guard html.contains(linked) else { throw LynFrameworkError("The demo doesn't work: its program ended before the page was done") }
            let runtime = "<script data-lyn-runtime>\((LynResources.text("runtime/lyn.js") ?? "").replacingOccurrences(of: "</script", with: "<\\/script"))</script>"
            return html.replacingOccurrences(of: linked, with: runtime)
                .replacingOccurrences(of: "<body>", with: "<body style=\"margin:0;padding:16px;background:#f8fafc;font-family:ui-sans-serif,system-ui,sans-serif\">")
        } catch {
            // (what a compiler says names the folder)
            throw LynFrameworkError(error.localizedDescription.replacingOccurrences(of: folder + "/app/", with: "").replacingOccurrences(of: folder, with: ""))
        }
    }

    private static func build(_ dir: String, _ scratch: String) throws -> String {
        var limits = LimitedProcess(folder: dir, seconds: 300, maxBytes: 20_000_000)
        for name in environment { if let v = ProcessInfo.processInfo.environment[name] { limits.environment[name] = v } }
        limits.environment["TMPDIR"] = FilePermissions.temporaryFolder.current
        let builder = AppBuilder(project: LynProject(rootDir: dir, readsEnv: false), scratch: scratch, product: product) { args in
            let r: LimitedProcess.Result
            do { r = try limits.run("/usr/bin/env", args) } catch let e as LimitedProcess.Stopped { throw LynFrameworkError("Building the demo was stopped: it \(e.localizedDescription)") }
            return (r.status, String(decoding: r.out + r.err, as: UTF8.self))
        }
        do { return try builder.build() } catch let e as AppBuilder.Failure { throw LynFrameworkError("The demo doesn't build:\n\(e.localizedDescription)") }
    }

    /// Runs the demo's program in its folder, with nothing but that.
    static func run(_ folder: String, _ seconds: Double) throws -> String {
        let limits = LimitedProcess(environment: [pageKey: "/", "TMPDIR": folder, "HOME": folder, "LYN_ENV": "development", "LANG": "C.UTF-8"], folder: folder, seconds: seconds, maxBytes: 5_000_000, maxMemory: maxMemory)
        let demo = (folder as NSString).appendingPathComponent("demo")
        let r: LimitedProcess.Result
        do {
            #if canImport(Darwin)
            r = try limits.run("/usr/bin/sandbox-exec", ["-p", macProfile(folder), demo])
            #else
            guard let launcher = launcher.current else { throw LynFrameworkError("A demo runs only in an app that `lyns serve` started") }
            r = try limits.run(launcher, [jailFlag, folder, demo])
            #endif
        } catch let e as LimitedProcess.Stopped { throw LynFrameworkError("The demo was stopped: it \(e.localizedDescription)") }
        guard r.status == 0 else {
            let why = String(decoding: r.err.prefix(4000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw LynFrameworkError("The demo doesn't work: \(why.isEmpty ? r.signal == 0 ? "its program ended with code \(r.status)" : "its program ended with signal \(r.signal)" : why)")
        }
        return String(decoding: r.out, as: UTF8.self)
    }

    /// What the program may do, and nothing else.
    static func macProfile(_ folder: String) -> String {
        let own = "\"" + folder.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        return """
        (version 1)
        (deny default)
        (allow process-exec (subpath \(own)))
        (allow file-read* (subpath \(own)) (subpath "/usr/lib") (subpath "/System/Library") (subpath "/System/Volumes/Preboot/Cryptexes") (subpath "/private/var/db/dyld") (subpath "/usr/share/zoneinfo") (subpath "/private/var/db/timezone") (literal "/") (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom"))
        (allow file-read-metadata)
        (allow file-write-data (literal "/dev/null"))
        (allow sysctl-read)
        """
    }

    /// `--run-demo <folder> <program> …`: takes the limits, then becomes the program. Only on Linux.
    static func jail(_ arguments: [String]) -> Int32 {
        #if canImport(Darwin)
        return 1
        #else
        guard arguments.count >= 2 else { return 1 }
        for fd in 3..<Int32(clamping: min(sysconf(Int32(_SC_OPEN_MAX)), 65536)) { close(fd) } // (nothing of the server's)
        guard lyn_jail(arguments[0], 8 * 1_073_741_824) == 0 else {
            Terminal.error("this system can't keep it in its folder (it takes Linux 5.13 or later, with Landlock and seccomp): \(String(cString: strerror(errno)))\n")
            return 1
        }
        let argv = arguments[1...].map { strdup($0) } + [nil]
        execv(arguments[1], argv)
        Terminal.error("it doesn't start: \(String(cString: strerror(errno)))\n")
        return 1
        #endif
    }

    /// Keeps the pages that were made last. Another one is made again when somebody looks at it.
    static func forgetOld(_ folder: String) {
        let fm = FileManager.default
        let pages = ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".html") }.map { name -> (Date, String) in
            let path = (folder as NSString).appendingPathComponent(name)
            return ((try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? .distantPast, path)
        }
        for (_, old) in pages.sorted(by: { $0.0 > $1.0 }).dropFirst(kept) { try? fm.removeItem(atPath: old) }
    }
}
