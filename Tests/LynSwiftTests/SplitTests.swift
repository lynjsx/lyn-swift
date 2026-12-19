import XCTest
import Foundation
@testable import LynSwift

/// `lyns serve --split`: the app and each of its services as a program of their own.
final class SplitTests: ServerTestCase {
    func testEachServiceRunsOnItsOwn() throws {
        let dir = try folder([
            "lyn.json": "{}",
            "ui/pages/index.lyns": """
            @Service("stats")
            func inStats(n: Int) throws -> [String: LynValue] {
                if n < 0 { throw RpcError("Not below 0", status: 422) }
                return ["pid": .int(Int64(ProcessInfo.processInfo.processIdentifier)), "n": .int(Int64(n)), "key": .bool((env("INTERNAL_SERVICE_KEY") ?? "").count == 64)]
            }
            func here() -> Int { Int(ProcessInfo.processInfo.processIdentifier) }

            func Index() -> LynNode {
                var a = state(0)
                return (<button onClick={() => { let r = try inStats(n: a); a = try here() }}>{a}</button>)
            }
            """
        ])
        let port = try AppBuilder.freePorts(1)[0]
        let ended = expectation(description: "everything ended")
        let builder = AppBuilder(project: LynProject(rootDir: dir), scratch: RunningApp.repo + "/.build/test-apps")
        let code = Locked<Int32>(-1)
        nonisolated(unsafe) let b = builder
        Thread.detachNewThread {
            code.current = (try? b.serve(["--port", "\(port)", "--no-hot"], replicas: 2)) ?? -2
            ended.fulfill()
        }
        let t = AppTester(origin: "http://127.0.0.1:\(port)")
        for _ in 0..<1200 where t.get("/").status == 0 { Thread.sleep(forTimeInterval: 0.1) }
        let app = try XCTUnwrap(try t.rpc("here").assertRpcOk().rpcResult().intValue)
        var pids = Set<Int>()
        for i in 0..<4 {
            let r = try t.rpc("inStats", args: [.int(Int64(i))]).assertRpcOk().rpcResult()
            XCTAssertEqual(r["n"]?.intValue, i)
            XCTAssertEqual(r["key"], true)
            pids.insert(try XCTUnwrap(r["pid"]?.intValue))
        }
        XCTAssertEqual(pids.count, 2, "two replicas take turns")
        XCTAssertFalse(pids.contains(app), "and neither is the app")
        try t.rpc("inStats", args: [-1]).assertStatus(422).assertRpcError("Not below 0")

        kill(pid_t(app), SIGTERM)
        wait(for: [ended], timeout: 20)
        for pid in pids { XCTAssertEqual(kill(pid_t(pid), 0), -1, "the services end with the app") }
    }
}
