import Foundation

/// What `swiftc` says is wrong in a `.lyns` file: names that aren't declared, types that don't fit, Swift that doesn't
/// parse. For `lyns lsp`, which shows it with Lyn's own errors.
///
/// The project's files are compiled as `lyns serve` compiles them, with the editor's text of the file, and the Swift
/// is type-checked (`swiftc -typecheck`, which builds nothing) against the LynSwift module that this `lyns` was built
/// with. The generated Swift keeps the lines of the `.lyns` file (`#sourceLocation`), so an error is at its line there.
public enum SwiftCheck {
    /// `swiftc` can't check: it isn't there, or the LynSwift module isn't. Nothing about the app.
    public struct Unavailable: Error, CustomStringConvertible {
        public let description: String
    }

    /// The errors in the file at `path` with the text `text`. Nothing while Lyn finds errors of its own in the project:
    /// those are shown, and the Swift isn't what the app would be.
    public static func errors(project: LynProject, path: String, text: String, timeout: TimeInterval = 120) throws -> [CompileError] {
        let path = standard(path)
        var (symbols, problems) = project.declarations(replacing: (path, text))
        if !problems.isEmpty { return [] }
        symbols.complete = true
        var paths = project.discoverSourceFiles().map(standard)
        if !paths.contains(path) { paths.append(path) }
        var files: [String] = []
        for p in paths.sorted() {
            guard let source = p == path ? text : try? String(contentsOfFile: p, encoding: .utf8),
                  let compiled = try? FileCompiler.compile(source: source, filePath: p, moduleName: project.moduleName(for: p), symbols: symbols)
            else { return [] }
            files.append(compiled.swiftCode)
        }
        for p in project.swiftFiles() {
            guard let t = try? String(contentsOfFile: p, encoding: .utf8) else { continue }
            files.append("#sourceLocation(file: \(swiftLiteral(p)), line: 1)\n" + t)
        }

        guard let modules = modulesDir() else {
            throw Unavailable(description: "the LynSwift module this lyns was built with isn't there (set LYN_SWIFT_ROOT to a built checkout of lyn-swift)")
        }
        let dir = (project.cacheDir as NSString).appendingPathComponent("lsp")
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var names: [String] = []
        for (i, t) in files.enumerated() {
            let n = (dir as NSString).appendingPathComponent("file\(i).swift")
            if (try? String(contentsOfFile: n, encoding: .utf8)) != t { try? t.write(toFile: n, atomically: true, encoding: .utf8) }
            names.append(n)
        }
        for old in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where old.wholeMatch(of: /file[0-9]+\.swift/) != nil && !names.contains((dir as NSString).appendingPathComponent(old)) {
            try? fm.removeItem(atPath: (dir as NSString).appendingPathComponent(old))
        }

        var args = ["swiftc", "-typecheck", "-parse-as-library", "-suppress-warnings", "-diagnostic-style", "llvm", "-module-name", "App", "-I", modules]
        // (Linux: the C libraries that LynSwift imports)
        if let root = AppBuilder.frameworkRoot() {
            let src = (root as NSString).appendingPathComponent("Sources")
            for d in (try? fm.contentsOfDirectory(atPath: src)) ?? [] where fm.fileExists(atPath: "\(src)/\(d)/module.modulemap") { args += ["-I", "\(src)/\(d)"] }
        }
        let (status, output) = try run(args + names, timeout: timeout)
        if status == 0 { return [] }
        return try mine(parse(output), output: output, path: path, ours: Set(paths + project.swiftFiles().map(standard)), generated: dir)
    }

    /// Of what `swiftc` found, the errors in the file at `path`. Errors in none of the project's files (`ours`) are the
    /// module's or the toolchain's, and then `swiftc` can't check; or they are in Swift that Lyn wrote (in `generated`),
    /// and say nothing about the file.
    static func mine(_ found: [CompileError], output: String, path: String, ours: Set<String>, generated: String) throws -> [CompileError] {
        if !found.contains(where: { ours.contains($0.file) }) {
            if found.isEmpty || found.allSatisfy({ !$0.file.hasPrefix(generated) }) {
                throw Unavailable(description: output.split(separator: "\n").prefix(3).joined(separator: " "))
            }
            return []
        }
        return found.filter { $0.file == path }
    }

    /// `swiftc`'s errors: `file:line:column: error: message`.
    static func parse(_ output: String) -> [CompileError] {
        var out: [CompileError] = []
        for l in output.split(separator: "\n") {
            guard let m = l.firstMatch(of: /^(.+?):(\d+):(\d+): error: (.+)$/), let line = Int(m.2), let column = Int(m.3) else { continue }
            let e = CompileError(String(m.4), file: standard(String(m.1)), line: line, column: column)
            if !out.contains(e) { out.append(e) }
        }
        return out
    }

    /// The folder with LynSwift.swiftmodule: beside this program, or in the build of the framework's checkout.
    static func modulesDir() -> String? {
        var dirs: [String] = []
        if let exe = Bundle.main.executablePath {
            let d = URL(fileURLWithPath: exe).resolvingSymlinksInPath().deletingLastPathComponent().path
            dirs += [d, d + "/Modules"]
        }
        if let root = AppBuilder.frameworkRoot() {
            for c in ["debug", "release"] { dirs += ["\(root)/.build/\(c)", "\(root)/.build/\(c)/Modules"] }
        }
        return dirs.first { FileManager.default.fileExists(atPath: ($0 as NSString).appendingPathComponent("LynSwift.swiftmodule")) }
    }

    /// A path as the project has it.
    static func standard(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Runs a command, for at most `timeout` seconds: its status and what it wrote.
    static func run(_ args: [String], timeout: TimeInterval) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { throw Unavailable(description: "could not run \(args[0]): \(error.localizedDescription)") }
        let all = Locked(Data())
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global().async {
            let d = pipe.fileHandleForReading.readDataToEndOfFile()
            all.withLock { $0 = d }
            reading.leave()
        }
        if reading.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            _ = reading.wait(timeout: .now() + 5)
            throw Unavailable(description: "\(args[0]) took more than \(Int(timeout)) s")
        }
        p.waitUntilExit()
        if p.terminationStatus == 127 || p.terminationStatus == 126 { throw Unavailable(description: "there is no \(args[0])") }
        return (p.terminationStatus, String(decoding: all.current, as: UTF8.self))
    }
}
