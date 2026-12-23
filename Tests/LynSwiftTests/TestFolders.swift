import XCTest
@testable import LynSwift

/// One folder for all that the tests write, also for what the library puts among the system's temporary files (mail, locks,
/// demos). It is gone when they end; what a run that was killed left goes when the next begins.
final class TestFolders: NSObject, XCTestObservation, @unchecked Sendable {
    static let all: String = {
        let system = NSTemporaryDirectory() as NSString, start = "lyn-swift-tests-"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: system as String)) ?? [] where name.hasPrefix(start) {
            if let pid = Int32(name.dropFirst(start.count)), kill(pid, 0) != 0, errno == ESRCH { try? FileManager.default.removeItem(atPath: system.appendingPathComponent(name)) }
        }
        let dir = system.appendingPathComponent("\(start)\(getpid())") + "/"
        try? FilePermissions.ensurePrivateDirectory(dir)
        FilePermissions.temporaryFolder.current = dir
        XCTestObservationCenter.shared.addTestObserver(end)
        return dir
    }()
    private static let end = TestFolders()

    func testBundleDidFinish(_ testBundle: Bundle) { try? FileManager.default.removeItem(atPath: Self.all) }
}

/// A test that leaves nothing behind.
class LynTestCase: XCTestCase {
    override class func setUp() { super.setUp(); _ = TestFolders.all }
}
