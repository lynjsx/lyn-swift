import Foundation
import XCTest
@testable import LynSwift

/// test/fake-servers.js, running: a Redis and mail servers, with and without TLS. `ca` signed their certificate, which
/// is for localhost only.
final class FakeServers: @unchecked Sendable {
    let ports: [String: LynValue]
    let dir: String
    var ca: String { dir + "/ca.pem" }
    private let process = Process()

    init() throws {
        dir = NSTemporaryDirectory() + "lyn-tls-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try "basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\n".write(toFile: dir + "/ca.ext", atomically: true, encoding: .utf8)
        try "subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n".write(toFile: dir + "/host.ext", atomically: true, encoding: .utf8)
        for args in [
            ["req", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.csr", "-subj", "/CN=Lyn test CA"],
            ["x509", "-req", "-in", "ca.csr", "-signkey", "ca.key", "-days", "30", "-sha256", "-extfile", "ca.ext", "-out", "ca.pem"],
            ["req", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "host.csr", "-subj", "/CN=localhost"],
            ["x509", "-req", "-in", "host.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial", "-days", "30", "-sha256", "-extfile", "host.ext", "-out", "cert.pem"]
        ] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            p.arguments = args
            p.currentDirectoryURL = URL(fileURLWithPath: dir)
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw LynFrameworkError("openssl \(args[0]) failed") }
        }
        let out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", RunningApp.repo + "/test/fake-servers.js", dir]
        process.standardOutput = out
        process.standardInput = Pipe()
        try process.run()
        ports = try LynValue.parseJSON(out.fileHandleForReading.availableData).dictionaryValue ?? [:]
    }

    deinit {
        process.terminate()
        try? FileManager.default.removeItem(atPath: dir)
    }

    func port(_ name: String) -> UInt16 { UInt16(ports[name]?.intValue ?? 0) }
    func redis() -> RedisResp2Client { RedisResp2Client(port: port("redis"), password: "secret") }
    /// What the mail servers were told since the last time.
    func heard() throws -> [String] { try redis().command(["HEARD"]).arrayValue?.compactMap(\.stringValue) ?? [] }
}
