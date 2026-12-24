import Foundation

/// Commands that the terminal shows: they work when they are copied.
enum Shell {
    /// A word as the shell reads it: names with spaces and the like in quotes.
    static func quote(_ word: String) -> String {
        word.wholeMatch(of: /[A-Za-z0-9_@%+=:,.\/-]+/) != nil ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// How this program is called from any folder: `lyns` when that name on the PATH is this program, otherwise its whole path.
    static var lyns: String { command(environment: ProcessInfo.processInfo.environment, program: Bundle.main.executablePath ?? CommandLine.arguments[0]) }

    /// - program: the program that runs. `bin/lyns`, which starts it, says in LYNS_COMMAND where it is itself
    static func command(environment: [String: String], program: String) -> String {
        let given = environment["LYNS_COMMAND"].flatMap { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
        let mine = Set([given, program].compactMap { $0 }.compactMap(Files.real))
        // (a folder like `./bin` on the PATH is another one after `cd`)
        for folder in (environment["PATH"] ?? "").split(separator: ":") where folder.hasPrefix("/") {
            let found = (String(folder) as NSString).appendingPathComponent("lyns")
            guard FileManager.default.isExecutableFile(atPath: found) else { continue }
            if let real = Files.real(found), mine.contains(real) { return "lyns" }
            break // (the shell would run this one)
        }
        return quote(given ?? URL(fileURLWithPath: program).standardizedFileURL.path)
    }
}

/// The options that each command has: another one is refused before anything is done.
enum CommandOptions {
    /// Those with a value end in `=`.
    static let known: [String: [String]] = [
        "new": ["--minimal", "--api", "--saas", "--default", "--preset=", "--ext="],
        "check": ["--format="], "list": ["--json"],
        "serve": ["--host=", "--port=", "--admin", "--service=", "--no-hot", "--split", "--replicas="],
        "build": ["--out="], "compile": ["--out-swift=", "--out-js="], "cache": [], "clear": [],
        "make:component": ["--island", "--force"], "make:page": ["--force"], "make:model": ["-m", "--migration", "--force"],
        "make:crud": ["--fields=", "--virtual", "--public", "--auth", "--force"], "make:migration": ["--force"],
        "migrate": ["--path="], "migrate:rollback": ["--path=", "--steps="], "migrate:status": ["--path="],
        "queue:work": ["--queue=", "--max-jobs=", "--stop-when-empty"], "queue:status": [], "queue:failed": ["--json"], "queue:retry": [],
        "schedule:list": [], "schedule:run": [], "schedule:work": ["--once"],
        "split:plan": ["--host=", "--port=", "--replicas="], "service:keygen": [],
        "ui:list": [], "ui:add": ["--all", "--force"], "ui:export": ["--name=", "--version=", "--out="], "ui:install": ["--force"], "hmr": [], "version": []
    ]
    /// What a command was called first, and still is
    static let aliases = ["make": "make:component", "dev": "serve", "-v": "version", "--version": "version"]

    /// Throws for an option that the command doesn't have, and for one without its value.
    static func check(_ command: String, _ args: [String]) throws {
        let name = aliases[command] ?? command
        guard let options = known[name] else { return }
        let all = options + (name == "new" || name == "version" ? [] : ["--dir="])
        var i = 0
        while i < args.count {
            let arg = args[i]
            i += 1
            guard arg.hasPrefix("-"), arg != "-" else { continue }
            let option = arg.prefix { $0 != "=" }
            if all.contains(option + "=") {
                if arg.contains("=") { continue }
                guard i < args.count, !args[i].hasPrefix("--") else { throw LynFrameworkError("\(option) needs a value: \(option)=…") }
                i += 1
            } else if !all.contains(arg) {
                let has = all.filter { $0 != "--dir=" }.map { $0.hasSuffix("=") ? $0 + "…" : $0 }
                throw LynFrameworkError("Unknown option \(option) for lyns \(command). \(has.isEmpty ? "It has none" : "There \(has.count == 1 ? "is" : "are") \(has.joined(separator: ", "))") (see lyns help \(command))")
            }
        }
    }
}

/// The folder that a command works in.
enum AppFolder {
    /// The app in this folder, or the one that this folder is in: where lyn.json is. A folder with sources and no lyn.json is an app too.
    static func find(_ dir: String) throws -> String {
        let whole = URL(fileURLWithPath: dir).standardizedFileURL.path
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: whole, isDirectory: &isFolder), isFolder.boolValue else { throw LynFrameworkError("No such folder: \(dir)") }
        func has(_ folder: String, _ file: String) -> Bool { FileManager.default.fileExists(atPath: (folder as NSString).appendingPathComponent(file)) }
        if has(whole, "lyn.json") || has(whole, "ui") { return dir }
        var above = whole
        while above != "/" {
            above = (above as NSString).deletingLastPathComponent
            if has(above, "lyn.json") { return above }
        }
        throw LynFrameworkError("There is no lyn.json in \(whole) or above: \(Shell.lyns) new my-app makes an app")
    }
}
