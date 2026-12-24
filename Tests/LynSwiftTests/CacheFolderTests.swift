import XCTest
@testable import LynSwift

/// `lyns clear`, and what a build empties, with every kind of folder that lyn.json's `cache` can name.
final class CacheFolderTests: LynTestCase {
    private let own = [".env", ".git/HEAD", "app/bootstrap.swift", "app/Sources/App/tax.swift", "bin/run.sh", "data/prices.csv", "database/app.sqlite", "database/migrations/001_a.sql",
                       "public/a.css", "storage/a.pdf", "generated/theirs.swift", "ui/pages/index.lyns"]
    private let fm = FileManager.default

    /// An app in a new folder below the tests' own, with these other files.
    private func app(_ cache: String, _ more: [String] = []) throws -> String {
        let dir = TestFolders.all + "clear-\(UUID().uuidString)/shop"
        for file in own + more { try put(file, dir + "/" + file) }
        try fm.createSymbolicLink(atPath: dir + "/../to-shop", withDestinationPath: "shop")
        try fm.createSymbolicLink(atPath: dir + "/to-public", withDestinationPath: "public")
        try write(cache, dir)
        return dir
    }
    private func write(_ cache: String, _ dir: String) throws { try put(#"{ "bootstrap": "app/bootstrap.swift", "cache": "\#(cache)" }"#, dir + "/lyn.json") }
    private func put(_ text: String, _ path: String) throws {
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    private func there(_ path: String) -> Bool { var info = stat(); return lstat(path, &info) == 0 }

    func testClearRefusesAFolderThatHoldsTheApp() throws {
        var cases = [".": "the app itself", "./": "the app itself", "..": "the app itself", "../to-shop": "the app itself", "ABSOLUTE": "the app itself", "ui": "the app's ui", "./ui/": "the app's ui",
                     "ui/pages": "the app's ui/pages", "public": "the app's public", "to-public": "the app's public", "database": "the app's database/migrations", "app": "the app's app/bootstrap.swift", "storage": "the app's storage", ".git": "the app's .git"]
        if fm.fileExists(atPath: try app(".lyn-cache") + "/UI") { cases["UI"] = "the app's ui" } // (a disk like a Mac's)
        for (cache, holds) in cases {
            let dir = try app("x"), given = cache == "ABSOLUTE" ? dir : cache
            try write(given, dir)
            XCTAssertThrowsError(try LynProject(rootDir: dir).clear(), cache) {
                let said = $0.localizedDescription
                XCTAssertTrue(said.hasPrefix("lyn.json's \"cache\" is ") && said.hasSuffix(", which holds \(holds): nothing was deleted"), said)
            }
            XCTAssertEqual(CliApplication.run(args: ["lyns", "clear", dir]), 1, cache)
            for file in own { XCTAssertEqual(read(dir + "/" + file), file, cache) }
        }
    }

    func testClearLeavesWhatOthersHaveInTheFolder() throws {
        let hex = String(repeating: "0a", count: 32), key = String(hex.prefix(40)), stamp = "1766580000000000-0a1b2c3d"
        let made = ["app/Package.swift", "app/Sources/App/App.swift", "app/.build/out/app", "generated/ui_pages_index.swift", "project.lock", "remote-ui-\(hex).json", "studio-profiler.json", "lsp/file0.swift",
                    "studio-demos/lock", "studio-demos/\(hex.prefix(24)).html", "studio/on.json", "studio/schedule.json", "studio/schedule.lock", "studio/mail/\(stamp).json", "studio/runs/\(stamp)-\(key).run", "studio/runs/\(key).lock"]
        let others = ["mine.txt", "app/notes.txt", "generated/theirs.swift", "lsp/theirs.swift", "studio/mail/letter.json", "studio-demos/index.html", "remote-ui-mine.json", "data/a.csv"]
        for cache in ["tmp/lyn", "../shared", "ABSOLUTE", "to-tmp", ".lyn-cache"] {
            let dir = try app("x", ["outside/letter.txt"]), whole = cache == ".lyn-cache"
            let folder = cache == "ABSOLUTE" ? (dir as NSString).deletingLastPathComponent + "/far" : cache == "to-tmp" ? dir + "/tmp/lyn" : dir + "/" + cache
            try write(cache == "ABSOLUTE" ? folder : cache, dir)
            XCTAssertEqual(CliApplication.run(args: ["lyns", "clear", dir]), 0, "no cache folder yet")
            for file in made + others {
                let text = file == "app/Package.swift" ? CacheFolder.packageHead + "x\n" : file == made[3] ? "import LynSwift; import Foundation\n#sourceLocation(file: \"x\", line: 1)\n" : file
                try put(text, folder + "/" + file)
            }
            if cache == "to-tmp" { try fm.createSymbolicLink(atPath: dir + "/to-tmp", withDestinationPath: "tmp/lyn") }
            try fm.createSymbolicLink(atPath: folder + "/app/.build/link", withDestinationPath: dir + "/outside")
            XCTAssertEqual(CliApplication.run(args: ["lyns", "clear", dir]), 0, cache)
            for file in made { XCTAssertFalse(there(folder + "/" + file), "\(cache) \(file)") }
            for file in others { XCTAssertEqual(there(folder + "/" + file), !whole, "\(cache) \(file)") }
            XCTAssertEqual(there(folder), !whole)
            if cache == "to-tmp" { XCTAssertTrue(there(dir + "/to-tmp")) }
            XCTAssertEqual(read(dir + "/outside/letter.txt"), "outside/letter.txt")
        }
        // Nothing of others in it: the folder goes
        let dir = try app("tmp/lyn", ["tmp/lyn/project.lock"])
        XCTAssertEqual(CliApplication.run(args: ["lyns", "clear", dir]), 0); XCTAssertFalse(there(dir + "/tmp/lyn")); XCTAssertTrue(there(dir + "/tmp"))
    }

    func testClearNamesWhatCantBeDeleted() throws {
        guard getuid() != 0 else { throw XCTSkip("root may delete anything") }
        let dir = try app(".lyn-cache", [".lyn-cache/generated/a.swift"])
        chmod(dir + "/.lyn-cache/generated", 0o500)
        defer { chmod(dir + "/.lyn-cache/generated", 0o700) }
        XCTAssertThrowsError(try LynProject(rootDir: dir).clear()) { XCTAssertTrue($0.localizedDescription.contains("generated/a.swift can't be deleted"), $0.localizedDescription) }
        XCTAssertEqual(CliApplication.run(args: ["lyns", "clear", dir]), 1)
    }

    func testABuildEmptiesNoFolderOfOthers() throws {
        let page = "@Component\nfunc Index() -> LynNode {\n    return (<main>Home</main>)\n}\n"
        let dir = try app("shared", ["shared/app/Sources/App/theirs.swift", "shared/generated/theirs.swift"])
        try put(page, dir + "/ui/pages/index.lyns")
        XCTAssertEqual(CliApplication.run(args: ["lyns", "cache", dir]), 0)
        XCTAssertNotNil(read(dir + "/shared/generated/theirs.swift")); XCTAssertNotNil(read(dir + "/shared/generated/ui_pages_index.swift"))
        XCTAssertThrowsError(try CacheFolder(path: dir + "/shared").claimApp(dir + "/shared/app")) { XCTAssertTrue($0.localizedDescription.contains("has code that lyns didn't make")) }
        XCTAssertNotNil(read(dir + "/shared/app/Sources/App/theirs.swift"))
        // A new folder is claimed, and known by the next build
        let free = CacheFolder(path: dir + "/free")
        try free.claimApp(dir + "/free/app"); try put("x", dir + "/free/app/Sources/App/a.swift"); try free.claimApp(dir + "/free/app")
        // A page that is gone leaves generated/, theirs doesn't
        try fm.moveItem(atPath: dir + "/ui/pages/index.lyns", toPath: dir + "/ui/pages/about.lyns")
        XCTAssertEqual(CliApplication.run(args: ["lyns", "cache", dir]), 0)
        XCTAssertNil(read(dir + "/shared/generated/ui_pages_index.swift")); XCTAssertNotNil(read(dir + "/shared/generated/theirs.swift"))
    }
}
