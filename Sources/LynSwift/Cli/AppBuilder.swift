import Foundation

/// Makes a project's app: its `.lyns` files as Swift, its own `.swift` files and a main, as a package in
/// `.lyn-cache/app` that `swift build` compiles with the framework.
public final class AppBuilder {
    public let project: LynProject
    public let release: Bool
    /// For `lyns build`: the program is for production, unless its environment says otherwise
    var isBuild = false
    /// Where `swift build` keeps what it made: apps that share one compile the framework once (the tests do)
    private let scratch: String?
    /// The package's and the program's name. Two in one scratch folder need names of their own
    private let product: String
    private let runner: ([String]) throws -> (Int32, String)
    private let fm = FileManager.default

    public convenience init(project: LynProject, release: Bool = false, scratch: String? = nil) {
        self.init(project: project, release: release, scratch: scratch, product: "App", runner: Self.run)
    }

    init(project: LynProject, release: Bool = false, scratch: String?, product: String, runner: @escaping ([String]) throws -> (Int32, String)) {
        self.project = project
        self.release = release
        self.scratch = scratch
        self.product = product
        self.runner = runner
    }

    public struct Failure: Error, LocalizedError {
        public let errors: [CompileError]
        public let output: String
        public var errorDescription: String? { errors.isEmpty ? output : errors.map { $0.errorDescription ?? $0.message }.joined(separator: "\n") }
    }

    var dir: String { (project.cacheDir as NSString).appendingPathComponent("app") }
    var statusPath: String { (dir as NSString).appendingPathComponent("build.txt") }

    /// The Lyn-Swift package this CLI was built from, which the app is compiled with.
    static func frameworkRoot() -> String? {
        func isRoot(_ p: String) -> Bool {
            ((try? String(contentsOfFile: (p as NSString).appendingPathComponent("Package.swift"), encoding: .utf8)) ?? "").contains("name: \"LynSwift\"")
        }
        if let set = ProcessInfo.processInfo.environment["LYN_SWIFT_ROOT"], isRoot(set) { return set }
        var p = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().path
        while p.count > 1 {
            if isRoot(p) { return p }
            p = (p as NSString).deletingLastPathComponent
        }
        let built = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
        return isRoot(built) ? built : nil
    }

    /// Writes the package; a file that is the same stays as it is, so only what changed is compiled again.
    public func write() throws {
        guard let root = Self.frameworkRoot() else {
            throw LynFrameworkError("The app is compiled with Lyn-Swift, and its package isn't where this `lyns` is. Set LYN_SWIFT_ROOT to a checkout of lyn-swift")
        }
        // (`lyns serve` and `lyns build` can run at the same time)
        try project.whileChanging { try write(root) }
    }

    /// The package's file, and the line in it that says whose it is.
    private var manifest: String { (dir as NSString).appendingPathComponent("Package.swift") }
    private var about: String { "// Written by lyns: the app of \(project.rootDir.replacingOccurrences(of: "\n", with: " "))\n" }

    /// An app that was moved or copied: what the compiler kept there names the files where they were, and it can't go on from that.
    private func forgetOtherFolder(_ root: String) throws {
        let own = (dir as NSString).appendingPathComponent(".build")
        guard fm.fileExists(atPath: own), let was = try? String(contentsOfFile: manifest, encoding: .utf8), !was.contains(about) || !was.contains("path: \(swiftLiteral(root)))") else { return }
        print("[lyns] the app or Lyn-Swift is in another folder now: all of it is compiled again")
        try fm.removeItem(atPath: own)
    }

    private func write(_ root: String) throws {
        try forgetOtherFolder(root)
        project.reloadConfig()
        project.announce()
        let errors = project.codeProblems()
        if !errors.isEmpty { throw Failure(errors: errors, output: "") }
        try project.refresh(force: true)

        try CacheFolder(path: project.cacheDir).claimApp(dir)
        let sources = (dir as NSString).appendingPathComponent("Sources/App")
        try fm.createDirectory(atPath: sources, withIntermediateDirectories: true)
        var files: [String: String] = [:]
        let compiled = project.compiledFiles
        let exposed = Set(compiled.flatMap(\.calledServerFunctions))
        let hot = !release && !Env.isProduction()
        for f in compiled {
            let marker = "\nfunc \(FileCompiler.registerName(f.filePath))("
            let body = f.swiftCode.range(of: marker).map { String(f.swiftCode[..<$0.lowerBound]) } ?? f.swiftCode
            files[name(f.filePath)] = body + FileCompiler.registration(f.filePath, f.functions, exposed: exposed) { fn in
                hot && !fn.minifiedJs.isEmpty ? fn.minifiedJs + SourceMapGenerator.inlineComment(sourceFile: "\(project.relativePath(f.filePath))#\(fn.name)", sourceMapJson: f.sourceMapJson) : nil
            }
        }
        for path in project.swiftFiles() {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw LynFrameworkError("Can't read \(path)") }
            files[name(path)] = "#sourceLocation(file: \(swiftLiteral(path)), line: 1)\n" + text
        }
        files["App.swift"] = mainFile(compiled)
        if release { files["Resources.swift"] = resources() }

        for old in (try? fm.contentsOfDirectory(atPath: sources)) ?? [] where files[old] == nil { try? fm.removeItem(atPath: (sources as NSString).appendingPathComponent(old)) }
        for (n, text) in files { try put(text, (sources as NSString).appendingPathComponent(n)) }
        try put("""
        // swift-tools-version: 6.0
        \(about)import PackageDescription

        let package = Package(
            name: "\(product)",
            platforms: [.macOS(.v14)],
            dependencies: [.package(name: "lyn-swift", path: \(swiftLiteral(root)))],
            targets: [
                .executableTarget(
                    name: "\(product)",
                    dependencies: [.product(name: "LynSwift", package: "lyn-swift")],
                    path: "Sources/App",
                    swiftSettings: [.unsafeFlags(["-suppress-warnings"])]
                )
            ]
        )

        """, manifest)
    }

    private func put(_ text: String, _ path: String) throws {
        if (try? String(contentsOfFile: path, encoding: .utf8)) == text { return }
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func name(_ path: String) -> String {
        let isLyn = SourceFile.isSource(path), rel = (project.relativePath(path) as NSString).deletingPathExtension
        return rel.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "_" }.joined() + "_" + LynCrypto.sha256Hex(path).prefix(6) + (isLyn ? "_lyns" : "") + ".swift"
    }

    private func mainFile(_ files: [CompiledFile]) -> String {
        let plan = project.routePlan()
        func specs(_ ps: [RpcParamSpec]) -> String { Registration.specs(ps) }
        var body = files.map { "        \(FileCompiler.registerName($0.filePath))(routes)\n" }.joined()
        if let l = plan.rootLayout { body += "        routes.setRootLayout(\(swiftLiteral(l)))\n" }
        if let n = plan.notFound { body += "        routes.setNotFound(\(swiftLiteral(n)))\n" }
        for p in plan.pages {
            body += """
                    routes.addPage(PageRoute(
                        pattern: \(swiftLiteral(p.pattern)), componentName: \(swiftLiteral(p.component.name)), layouts: [\(p.layouts.map(swiftLiteral).joined(separator: ", "))],
                        attributes: \(Registration.attributes(p.component.attributes)), sourceFile: \(swiftLiteral(p.file)),
                        queryParams: \(specs(p.component.params.filter { $0.name != "children" })), paramTypes: [\(p.component.params.isEmpty ? ":" : p.component.params.map { "\(swiftLiteral($0.name)): .\($0.type.rawValue)" }.joined(separator: ", "))]
                    ))

            """
        }
        let boot = project.config.bootstrap != nil
        return """
        import Foundation
        import LynSwift

        @main struct LynAppMain {
            static let permissions: [(key: String, kind: String, file: String, line: Int)] = [\(project.discoverPermissions().map { "(\(swiftLiteral($0.key)), \(swiftLiteral($0.kind)), \(swiftLiteral(project.relativePath($0.file))), \($0.line))" }.joined(separator: ", "))]

            static func register(_ routes: RouteTable) {
        \(body)    }

            static func main() {
                \(release ? "LynResources.embed(lynEmbeddedResources)" : "")
                exit(CompiledApp.main(name: \(swiftLiteral(project.appName)), isBuilt: \(isBuild), permissions: permissions, register: register\(boot ? ", bootstrap: bootstrap" : "")))
            }
        }

        """
    }

    private func resources() -> String {
        var out = "// The framework's browser files, so the app is one file\nlet lynEmbeddedResources: [String: String] = [\n"
        for n in LynResources.names {
            guard let text = LynResources.text(n) else { continue }
            out += "    \(swiftLiteral(n)): \(swiftLiteral(text)),\n"
        }
        return out + "]\n"
    }

    /// Compiles the app; returns its program.
    public func build() throws -> String {
        try write()
        let scratch = scratch ?? (dir as NSString).appendingPathComponent(".build")
        var how = ["--package-path", dir, "--scratch-path", scratch]
        if release {
            how += ["-c", "release"]
            #if os(Linux)
            how.append("--static-swift-stdlib") // (macOS has Swift's libraries, a Linux server doesn't)
            #endif
        }
        let (status, output) = try runner(["swift", "build"] + how + ["--product", product])
        if status == 127 { throw Failure(errors: [], output: "The Swift compiler isn't here: `swift` isn't on the PATH. \(Self.swiftSource)") }
        if status != 0 { throw Failure(errors: Self.errors(output), output: "swift build failed:\n" + output.split(separator: "\n").suffix(40).joined(separator: "\n")) }
        let (_, bin) = try runner(["swift", "build"] + how + ["--show-bin-path"])
        let path = (bin.split(separator: "\n").last.map(String.init) ?? "")
        return (path as NSString).appendingPathComponent(product)
    }

    #if os(Linux)
    static let swiftSource = "Install it as https://www.swift.org/install/linux/ says, and open a new terminal"
    #else
    static let swiftSource = "Install it with: xcode-select --install"
    #endif

    /// swiftc's errors, which point at the project's files. (Their columns are those of the generated Swift: left out.)
    static func errors(_ output: String) -> [CompileError] {
        let plain = output.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
        var out: [CompileError] = []
        for l in plain.split(separator: "\n") {
            // `file:5:1: error: text` or, from newer tools, `error: file:5:1 text`
            let (file, at, text): (Substring, Substring, Substring)
            if let m = l.firstMatch(of: /^(.+?):(\d+):(\d+): error: (.+)$/) { (file, at, text) = (m.1, m.2, m.4) }
            else if let m = l.firstMatch(of: /^error: (\/.+?):(\d+):(\d+):? (.+)$/), !m.4.contains("FixIt(") || m.4.contains(": FixIt(") { (file, at, text) = (m.1, m.2, m.4.firstRange(of: ": FixIt(").map { m.4[..<$0.lowerBound] } ?? m.4) }
            else { continue }
            guard let line = Int(at) else { continue }
            let message = String(text).replacingOccurrences(of: "\u{1B}.*", with: "", options: .regularExpression)
            let e = CompileError(message, file: String(file), line: line, column: 1)
            if !out.contains(where: { $0.file == e.file && $0.line == e.line && $0.message == e.message }) { out.append(e) }
        }
        return out
    }

    static func run(_ args: [String]) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    // MARK: Serving

    /// What the app is built from, as it is now.
    private func fingerprint() -> String {
        var out = ""
        for path in project.discoverSourceFiles() + project.swiftFiles() + ["lyn.json", ".env"].map({ (project.rootDir as NSString).appendingPathComponent($0) }) {
            let a = try? fm.attributesOfItem(atPath: path)
            out += "\(path):\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0):\((a?[.size] as? NSNumber)?.intValue ?? -1)\n"
        }
        return String(LynCrypto.sha256Hex(out).prefix(16))
    }

    /// Ports of this computer that nobody uses, all different.
    static func freePorts(_ count: Int) throws -> [UInt16] {
        let probes = try (0..<count).map { _ in
            let s = HttpServer(port: 0) { _ in Response.noContent() }
            try s.start(blocking: false)
            return s
        }
        defer { probes.forEach { $0.stop() } }
        return probes.map(\.boundPort)
    }

    private func status(_ text: String) {
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? text.write(toFile: statusPath, atomically: true, encoding: .utf8)
    }

    /// Builds and runs the app. In development it is built again when a file changes; while that fails, the last build
    /// keeps running and its pages show the errors.
    /// replicas: start each `@Service` as a program of its own too (`--split`), this many times; nil starts only the app.
    public func serve(_ args: [String], replicas: Int? = nil) throws -> Int32 {
        Terminal.showLinesAtOnce()
        let production = Env.isProduction()
        var child: Process?
        var services: [(name: String, process: Process)] = []
        let key = LynCrypto.randomHex(32)
        func stop() {
            for p in services.map(\.process) + [child].compactMap({ $0 }) { p.terminate(); p.waitUntilExit() }
            child = nil
            services = []
        }
        /// Runs the app's program. It ends when this one does: the other end of its stdin is here.
        func launch(_ exe: String, _ more: [String], _ environment: [String: String]) throws -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.currentDirectoryURL = URL(fileURLWithPath: project.rootDir)
            p.arguments = more + ["--dir", project.rootDir, "--supervised"]
            p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            p.standardInput = Pipe()
            try p.run()
            return p
        }
        /// Starts the services, and waits until they answer. Returns what the app has to know about them.
        func startServices(_ exe: String, _ replicas: Int) throws -> [String: String] {
            let names = project.serviceFunctions().keys.sorted()
            if names.isEmpty { print("[lyns] --split: there is no @Service function, so the app runs alone"); return [:] }
            // The key is made for this run, unless there is one. It goes by the environment: others can read arguments
            var environment: [String: String] = [:]
            if (Env.get("INTERNAL_SERVICE_KEY") ?? "").isEmpty { environment["INTERNAL_SERVICE_KEY"] = key }
            var urls = OrderedMap()
            var ports = try Self.freePorts(names.count * replicas)
            for name in names {
                var list: [LynValue] = []
                for _ in 0..<replicas {
                    let port = ports.removeFirst()
                    let p = try launch(exe, ["--host", "127.0.0.1", "--port", "\(port)", "--service", name, "--no-hot"], environment)
                    services.append((name, p))
                    for _ in 0..<500 where p.isRunning { // (10 seconds)
                        if let fd = try? Sockets.connect("127.0.0.1", port, timeoutSeconds: 1) { close(fd); break }
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                    guard p.isRunning else { throw LynFrameworkError("[lyns] the service \(name) didn't start") }
                    list.append(.string("http://127.0.0.1:\(port)\(ServerRegistry.defaultPath)"))
                }
                urls[name] = .array(list)
            }
            environment["LYN_SPLIT_SERVICES"] = LynValue.object(urls).toJSONString()
            return environment
        }
        var last = ""
        while true {
            let now = fingerprint()
            if now != last {
                let first = last.isEmpty
                last = now
                print("[lyns] building\(first && !fm.fileExists(atPath: (dir as NSString).appendingPathComponent(".build")) ? " (the first build compiles Lyn-Swift too)" : "")")
                let start = Date()
                do {
                    let exe = try build()
                    stop()
                    status("ok \(now)\n")
                    let environment = try replicas.map { try startServices(exe, $0) } ?? [:]
                    child = try launch(exe, args + ["--status", statusPath], environment)
                    print(String(format: "[lyns] built in %.1f s", Date().timeIntervalSince(start)))
                } catch let e as Failure {
                    print(e.localizedDescription)
                    let list = e.errors.isEmpty ? [CompileError(e.output)] : e.errors
                    status("error \(now)\n" + LynValue.array(list.map { .object([("file", .string($0.file)), ("line", .int(Int64($0.line))), ("column", .int(Int64($0.column))), ("message", .string($0.message))]) }).toJSONString())
                    if production { return 1 }
                    print(child == nil ? "[lyns] nothing to serve until this is fixed (a change builds it again)" : "[lyns] not built: the last build keeps running, and its pages show this")
                }
            }
            if production || args.contains("--no-hot") {
                guard let c = child else { return 1 }
                c.waitUntilExit()
                let code = c.terminationStatus
                stop()
                return code
            }
            for (i, s) in services.enumerated().reversed() where !s.process.isRunning {
                print("[lyns] the service \(s.name) stopped (\(s.process.terminationStatus)): it starts again when a file changes")
                services.remove(at: i)
            }
            if let c = child, !c.isRunning {
                print("[lyns] the app stopped (\(c.terminationStatus)): it starts again when a file changes")
                child = nil
                if c.terminationReason == .exit && c.terminationStatus == 1 { stop(); return 1 }
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }
}
