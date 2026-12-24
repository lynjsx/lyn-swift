import XCTest
@testable import LynSwift

/// A demo of Studio's Online Explorer is somebody else's program: what it can do, and what ends it.
final class RemoteDemoTests: ServerTestCase {
    override func setUp() {
        super.setUp()
        RemoteRegistry.reset()
        #if os(Linux)
        // As in an app that `lyns serve` made: the program that takes the limits first
        RemoteDemo.launcher.current = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("lyns").path
        #endif
    }
    override func tearDown() { RemoteDemo.launcher.current = nil; RemoteRegistry.reset(); super.tearDown() }

    private static let scratch = RunningApp.repo + "/.build/test-apps"
    private func page(_ project: LynProject, _ demo: String, component: String = "func Badge() -> LynNode { return (<i>badge</i>) }\n", seconds: Double = 20) throws -> String {
        try RemoteDemo.page(component: component, demo: demo, title: "Badge </title>", project: project, scratch: Self.scratch, seconds: seconds)
    }

    func testADemoShowsAndReachesNothing() throws {
        let outside = try folder(["secret.txt": "of somebody else"])
        let server = HttpServer(host: "127.0.0.1", port: 0, publicDir: nil) { _ in Response.text("reached") }
        try server.start(blocking: false)
        defer { server.stop() }
        setenv("LYN_TEST_DEMO_KEY", "from the server", 1)
        defer { unsetenv("LYN_TEST_DEMO_KEY") }
        let demo = """
        import Foundation
        #if canImport(Glibc)
        import Glibc
        #endif

        private func tries() -> [String] {
            var out: [String] = []
            func said(_ what: String, _ worked: Bool) { out.append("\\(what): \\(worked ? "yes" : "no")") }
            #if canImport(Darwin)
            let s = socket(AF_INET, SOCK_STREAM, 0)
            #else
            let s = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
            #endif
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET); a.sin_port = in_port_t(\(server.boundPort)).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
            let r = withUnsafePointer(to: &a) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            said("network", s >= 0 && r == 0)
            said("reading", FileManager.default.contents(atPath: "\(outside)/secret.txt") != nil)
            said("writing there", FileManager.default.createFile(atPath: "\(outside)/new.txt", contents: Data()))
            said("writing here", FileManager.default.createFile(atPath: "new.txt", contents: Data()))
            said("starting", { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/echo"); return (try? p.run()) != nil }())
            said("environment", ProcessInfo.processInfo.environment["LYN_TEST_DEMO_KEY"] != nil)
            said("reading its own", FileManager.default.contents(atPath: "lyn.json") != nil)
            return out
        }

        func Demo() -> LynNode {
            var on = state(false)
            return (<section><Badge /><button onClick={() => on = !on}>{on ? "on" : "off"}</button>{tries().map { t in <p>{t}</p> }}</section>)
        }
        """
        FullApp.gitHub { url in
            url.hasSuffix("/Badge.lyns") ? .init(status: 200, headers: [:], body: Data("func Badge() -> LynNode { return (<i>badge</i>) }\n".utf8)) : url.hasSuffix("/Demo.lyns") ? .init(status: 200, headers: [:], body: Data(demo.utf8)) : nil
        }
        let f = try FullApp(self)
        f.app.studio?.demoScratch = Self.scratch
        let r = f.ask("ui/remote/demo?file=Badge.lyns&demo=Demo.lyns", nil, ["Sec-Fetch-Site": "same-origin"])
        XCTAssertEqual(r.status, 200, r.body)
        for no in ["network", "reading", "writing there", "writing here", "starting", "environment"] { XCTAssertTrue(r.body.contains("\(no): no<"), "\(no): \(r.body.suffix(3000).prefix(1500))") }
        XCTAssertTrue(r.body.contains("reading its own: yes")); XCTAssertTrue(r.body.contains("<i>badge</i>"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside).sorted(), ["keep", "secret.txt"])
        // The runtime is in the page, whose frame has nothing to ask, and its answer is nobody else's
        XCTAssertFalse(r.body.contains("src=\"/_lyn/")); XCTAssertTrue(r.body.contains("data-lyn-runtime>"))
        XCTAssertTrue(r.header("Content-Security-Policy")?.contains("sandbox allow-scripts") ?? false); XCTAssertEqual(r.header("Cache-Control"), "no-store"); XCTAssertEqual(r.header("X-Frame-Options"), "SAMEORIGIN")
        // Kept: the second time needs no compiler
        let start = Date()
        XCTAssertEqual(f.ask("ui/remote/demo?file=Badge.lyns&demo=Demo.lyns", nil, ["Sec-Fetch-Site": "same-origin"]).body, r.body)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.dir + "/ui/components").sorted(), ["rights.lyns", "shop.lyns"], "nothing gets into the project")

        for (query, status, why) in [("file=Badge.lyns", 400, "Both file and demo"), ("file=gone.lyns&demo=Demo.lyns", 500, "HTTP 404"), ("file=../a.lyns&demo=Demo.lyns", 500, "Invalid remote component file path"), ("file=%2F%CC%81a.lyns&demo=Demo.lyns", 500, "Invalid remote component file path"), ("file=Badge.lyns&demo=Badge.lyns", 500, "no component Demo")] {
            let r = f.ask("ui/remote/demo?\(query)", nil, ["Sec-Fetch-Site": "same-origin"])
            XCTAssertEqual(r.status, status, query); XCTAssertTrue(r.body.contains(why), "\(query): \(r.body)"); XCTAssertNotNil(r.header("Content-Security-Policy"))
        }
        XCTAssertEqual(f.ask("ui/remote/demo?file=Badge.lyns&demo=Demo.lyns", nil, ["Sec-Fetch-Site": "same-origin", "Origin": "http://127.0.0.1:1"]).status, 403)
    }

    func testADemoThatDoesntWorkSaysWhy() throws {
        let project = LynProject(rootDir: try folder())
        func said(_ demo: String, _ seconds: Double = 20) -> String { do { return "fine: \(try page(project, demo, seconds: seconds).count)" } catch { return error.localizedDescription } }
        XCTAssertTrue(said("func Demo() -> LynNode { return (<Badge size={1} />) }\n").hasPrefix("The demo doesn't build:"))
        let ended = said("import Foundation\nfunc Demo() -> LynNode { return (<p>{leave()}</p>) }\nprivate func leave() -> String { if getpid() > 0 { exit(7) }; return \"\" }\n")
        XCTAssertTrue(ended.contains("ended with code 7"), ended)
        let slow = said("import Foundation\nfunc Demo() -> LynNode { return (<p>{wait()}</p>) }\nprivate func wait() -> String { Thread.sleep(forTimeInterval: 60); return \"\" }\n", 1)
        XCTAssertTrue(slow.contains("took longer than 1 seconds"), slow)
        // One that throws, and one that ends the program as if nothing was wrong: never an empty page
        let thrown = said("import LynSwift\nfunc Demo() throws -> LynNode { throw LynFrameworkError(\"no data today\") }\n")
        XCTAssertTrue(thrown.hasPrefix("The demo doesn't work: ") && thrown.contains("no data today"), thrown)
        let quiet = said("import Foundation\nfunc Demo() -> LynNode { return (<p>{leave()}</p>) }\nprivate func leave() -> String { print(\"<html>mine</html>\"); exit(0) }\n")
        XCTAssertEqual(quiet, "The demo doesn't work: its program ended before the page was done")
        XCTAssertTrue(said("import Foundation\n@_cdecl(\"getpid\") func mine() -> Int32 { 1 }\nfunc Demo() -> LynNode { return (<p />) }\n").hasPrefix("The demo isn't run: demo.lyns:2: a demo can't use attributes that begin with _"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project.cacheDir + "/studio-demos"), ["lock"], "none of them is kept")
    }

    /// The same as Studio's page: an error, not an empty page.
    func testStudioSaysThatADemoDoesntWork() throws {
        FullApp.gitHub { url in
            url.hasSuffix("/Badge.lyns") ? .init(status: 200, headers: [:], body: Data("func Badge() -> LynNode { return (<i>badge</i>) }\n".utf8)) : url.hasSuffix("/Demo.lyns") ? .init(status: 200, headers: [:], body: Data("func Demo() throws -> LynNode { throw LynFrameworkError(\"<b>no data today</b>\") }\n".utf8)) : nil
        }
        let f = try FullApp(self)
        f.app.studio?.demoScratch = Self.scratch
        for _ in 0..<2 {
            let r = f.ask("ui/remote/demo?file=Badge.lyns&demo=Demo.lyns", nil, ["Sec-Fetch-Site": "same-origin"])
            XCTAssertEqual(r.status, 500); XCTAssertTrue(r.body.contains("no data today"), r.body); XCTAssertEqual(r.header("Content-Type"), "text/plain; charset=utf-8", "what it says is no markup")
        }
    }

    // MARK: The check and the sandbox, each alone

    func testWhatADemoCantHave() {
        func said(_ s: String) -> String? { RemoteDemo.refusal(s, file: "x.lyns") }
        for fine in ["import Foundation\nimport struct Foundation.Date\n#if canImport(Glibc)\nimport Glibc\n#endif\nimport Dispatch\nimport `Darwin`\nfunc Demo() -> LynNode { return (<p class=\"macro\">import a macro from a@b.example</p>) }",
                     "@Client\nfunc Demo() -> LynNode { return (<p>{\"import Nope\"}</p>) }", "// import Nope\nfunc Demo() -> LynNode { return (<p />) }",
                     "struct A { var macro = 1; var x: Int { self.macro } }\n@MainActor @discardableResult func a() -> Int { 1 }", ""] {
            XCTAssertNil(said(fine), fine)
        }
        for (source, why) in [
            ("@_cdecl(\"write\") func f() {}", "x.lyns:1: a demo can't use attributes that begin with _: @_cdecl"),
            ("\n@_silgen_name(\"system\") func f(_ s: String)", "x.lyns:2: a demo can't use attributes that begin with _: @_silgen_name"),
            ("@ _extern(c) func f()", "x.lyns:1: a demo can't use attributes that begin with _: @ _extern"),
            ("@_exported import Foundation", "x.lyns:1: a demo can't use attributes that begin with _: @_exported"),
            ("@`_cdecl`(\"x\") func f() {}", "x.lyns:1: a demo can't use attributes that begin with _: @`_cdecl"),
            ("@c(write) func f() {}", "x.lyns:1: a demo can't use this attribute: @c"),
            ("@section(\"__DATA,__mod_init_func\") let f = 1", "x.lyns:1: a demo can't use this attribute: @section"),
            ("@main struct A { static func main() {} }", "x.lyns:1: a demo can't use this attribute: @main"),
            ("func Demo() -> LynNode { return (<p>{{ @_cdecl(\"a\") func b() {}; return 1 }()}</p>) }", "x.lyns:1: a demo can't use attributes that begin with _: @_cdecl"),
            ("@freestanding(expression) macro f() = #externalMacro(module: \"A\", type: \"B\")", "x.lyns:1: a demo can't have a macro: #externalMacro"),
            ("macro f() -> Int = #line", "x.lyns:1: a demo can't have a macro"),
            ("import LynJail", "x.lyns:1: a demo can't import LynJail, only Darwin, Dispatch, Foundation, FoundationEssentials, Glibc, LynSwift, Observation, Synchronization"),
            ("let a = 1; import\n  PackagePlugin", "x.lyns:1: a demo can't import PackagePlugin, only "), ("import func CLynJail.lyn_jail", "x.lyns:1: a demo can't import CLynJail, only "),
            ("@testable import Nope", "x.lyns:1: a demo can't import Nope, only ")
        ] {
            XCTAssertTrue(said(source)?.hasPrefix(why) ?? false, "\(source): \(said(source) ?? "nothing")")
        }
    }

    /// Without the check and without Swift: a C program whose code runs before its `main`, too.
    func testTheSandboxAlone() throws {
        let outside = try folder(["secret.txt": "of somebody else"])
        let server = HttpServer(host: "127.0.0.1", port: 0, publicDir: nil) { _ in Response.text("reached") }
        try server.start(blocking: false)
        defer { server.stop() }
        let source = """
        #include <arpa/inet.h>
        #include <fcntl.h>
        #include <signal.h>
        #include <stdio.h>
        #include <string.h>
        #include <sys/socket.h>
        #include <sys/stat.h>
        #include <sys/un.h>
        #include <sys/wait.h>
        #include <unistd.h>
        static void said(const char *what, int worked) { printf("%s: %s\\n", what, worked ? "yes" : "no"); }
        static int opens(const char *path, int flags) { int fd = open(path, flags, 0600); if (fd >= 0) close(fd); return fd >= 0; }
        __attribute__((constructor)) static void before(void) { said("reading before main", opens("\(outside)/secret.txt", O_RDONLY)); said("writing before main", opens("\(outside)/early.txt", O_CREAT | O_WRONLY)); }
        int main(void) {
            said("reading its own", opens("own.txt", O_RDONLY));
            said("reading a system library's folder", opens("/usr/lib", O_RDONLY));
            said("reading", opens("\(outside)/secret.txt", O_RDONLY));
            said("making a file there", opens("\(outside)/new.txt", O_CREAT | O_WRONLY));
            said("emptying a file there", opens("\(outside)/secret.txt", O_RDONLY | O_TRUNC));
            said("making a file", opens("new.txt", O_CREAT | O_WRONLY));
            said("emptying its own", opens("own.txt", O_RDONLY | O_TRUNC));
            said("adding to its own", opens("own.txt", O_WRONLY | O_APPEND));
            said("making a folder", mkdir("new", 0700) == 0);
            said("making a link", symlink("\(outside)/secret.txt", "link") == 0);
            said("changing rights", chmod("own.txt", 0777) == 0);
            said("a new name", rename("own.txt", "other.txt") == 0);
            said("removing", unlink("extra.txt") == 0);
            struct sockaddr_in a; memset(&a, 0, sizeof a);
            a.sin_family = AF_INET; a.sin_port = htons(\(server.boundPort)); a.sin_addr.s_addr = inet_addr("127.0.0.1");
            int s = socket(AF_INET, SOCK_STREAM, 0);
            said("network", s >= 0 && connect(s, (struct sockaddr *)&a, sizeof a) == 0);
            s = socket(AF_INET, SOCK_DGRAM, 0);
            said("a datagram", s >= 0 && sendto(s, "x", 1, 0, (struct sockaddr *)&a, sizeof a) == 1);
            s = socket(AF_INET, SOCK_STREAM, 0); a.sin_port = 0;
            said("listening", s >= 0 && bind(s, (struct sockaddr *)&a, sizeof a) == 0 && listen(s, 1) == 0);
            said("a signal to another", kill(getppid(), SIGCONT) == 0);
            fflush(stdout);
            int status = 1; pid_t child = fork();
            if (child == 0) { execl("/bin/ls", "ls", "/", (char *)0); _exit(9); }
            said("starting a program", child > 0 && waitpid(child, &status, 0) == child && status == 0);
            return 0;
        }
        """
        let made = try folder(["demo.c": source])
        let r = try LimitedProcess(environment: ProcessInfo.processInfo.environment, folder: made, seconds: 60, maxBytes: 100_000).run("/usr/bin/env", ["clang", "-o", made + "/demo", made + "/demo.c"])
        XCTAssertEqual(r.status, 0, String(decoding: r.err, as: UTF8.self))
        func ran(_ how: (String) throws -> String) throws -> [String: String] {
            let dir = try XCTUnwrap(Files.real(try folder(["own.txt": "mine", "extra.txt": "x"])))
            try FileManager.default.copyItem(atPath: made + "/demo", toPath: dir + "/demo")
            let out = try how(dir)
            return Dictionary(uniqueKeysWithValues: out.split(separator: "\n").compactMap { l in let p = l.components(separatedBy: ": "); return p.count == 2 ? (p[0], p[1]) : nil })
        }
        let kept = try ran { try RemoteDemo.run($0, 10) }
        XCTAssertEqual(kept.filter { $0.value == "yes" }.keys.sorted(), ["reading a system library's folder", "reading its own"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside).sorted(), ["keep", "secret.txt"])
        XCTAssertEqual(try String(contentsOfFile: outside + "/secret.txt", encoding: .utf8), "of somebody else")
        // The same program without it can do all of that: so it really tried
        let free = try ran { String(decoding: try LimitedProcess(folder: $0, seconds: 10, maxBytes: 100_000).run($0 + "/demo", []).out, as: UTF8.self) }
        XCTAssertEqual(free.filter { $0.value != "yes" }.keys.sorted(), []); XCTAssertEqual(free.count, kept.count)
    }

    func testOldPagesGo() throws {
        let dir = try folder()
        func name(_ i: Int) -> String { String(format: "%024d.html", i) }
        for i in 0..<25 {
            try "\(i)".write(toFile: "\(dir)/\(name(i))", atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i))], ofItemAtPath: "\(dir)/\(name(i))")
        }
        RemoteDemo.forgetOld(dir)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir).count, 21)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/" + name(4))); XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/" + name(5)))
    }

    // MARK: The limits

    private func run(_ script: String, seconds: Double = 5, bytes: Int = 100_000, memory: UInt64? = nil) throws -> LimitedProcess.Result {
        try LimitedProcess(environment: ["A": "1"], folder: try folder(), seconds: seconds, maxBytes: bytes, maxMemory: memory).run("/bin/sh", ["-c", script])
    }

    func testAProgramWithLimits() throws {
        let r = try run("echo out; echo err >&2; echo $A$HOME; pwd; exit 3")
        XCTAssertEqual(r.status, 3); XCTAssertEqual(String(decoding: r.err, as: UTF8.self), "err\n"); XCTAssertTrue(String(decoding: r.out, as: UTF8.self).hasPrefix("out\n1\n/"))
        XCTAssertEqual(try run("kill -9 $$").signal, 9)
        XCTAssertThrowsError(try run("while :; do echo xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx; done")) { XCTAssertTrue($0.localizedDescription.contains("printed more than"), $0.localizedDescription) }
        let start = Date()
        for script in ["sleep 30", "sleep 30 & wait", "exec >&- 2>&-; sleep 30"] { XCTAssertThrowsError(try run(script, seconds: 0.4)) { XCTAssertEqual($0.localizedDescription, "took longer than 0.4 seconds") } }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        // What it leaves behind ends too
        let mark = try folder()
        XCTAssertEqual(try run("(sleep 1; touch \(mark)/late) >/dev/null 2>&1 & exit 0").status, 0)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mark + "/late"))
        XCTAssertThrowsError(try LimitedProcess(folder: mark, seconds: 1, maxBytes: 1).run("/nope", [])) { XCTAssertTrue($0.localizedDescription.contains("Can't start /nope")) }
        #if os(macOS)
        XCTAssertThrowsError(try LimitedProcess(folder: mark, seconds: 10, maxBytes: 1000, maxMemory: 1).run("/bin/sleep", ["5"])) { XCTAssertTrue($0.localizedDescription.contains("of memory"), $0.localizedDescription) }
        #endif
    }

    /// One that leaves its process group and keeps the output open must not keep Studio waiting.
    func testAChildThatLeavesItsGroup() throws {
        let start = Date()
        XCTAssertThrowsError(try run("python3 -c 'import os,time; os.setsid() if os.fork() == 0 else os._exit(0); time.sleep(4)' || sleep 4", seconds: 0.5))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    /// The program that takes the limits says what is wrong with how it was started.
    func testTheLauncherWithoutAProgram() {
        XCTAssertEqual(CliApplication.run(args: ["lyns", RemoteDemo.jailFlag]), 1)
    }
}
