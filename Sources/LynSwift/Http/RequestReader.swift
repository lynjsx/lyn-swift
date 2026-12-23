import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Reads one HTTP/1.1 request from a connection. A request that doesn't arrive whole is an error: half an amount or half a
/// file must not reach the app as if it were all of it.
struct RequestReader {
    /// Why there is no request, and what the visitor is told.
    enum Failure: Error, Equatable {
        /// Nobody is there any more, or nothing was sent: no answer
        case gone
        case refused(status: Int, message: String)
    }

    struct Head {
        let method: String
        let uri: String
        let headers: [String: String]
        let sent: [(name: String, value: String)]
    }

    private static let longestHead = 65_536
    /// The line with a chunk's size and its extensions; and all the headers after the last chunk
    private static let longestChunkLine = 1024, longestTrailer = 8192

    /// The next bytes (at most as many as asked for), or none when the connection has ended or nothing comes any more
    private let receive: (Int) -> [UInt8]
    private var buffer: [UInt8] = []
    private var at = 0

    init(receive: @escaping (Int) -> [UInt8]) { self.receive = receive }

    init(fd: Int32) {
        self.init { count in
            var bytes = [UInt8](repeating: 0, count: count)
            while true {
                let n = recv(fd, &bytes, count, 0)
                if n < 0 && errno == EINTR { continue }
                return n > 0 ? Array(bytes[..<n]) : []
            }
        }
    }

    private mutating func fill() -> Bool {
        let more = receive(16_384)
        if more.isEmpty { return false }
        if at == buffer.count { buffer.removeAll(keepingCapacity: true); at = 0 }
        buffer += more
        return true
    }

    // MARK: The head

    mutating func head() throws -> Head {
        var from = 0, end: Int?
        while end == nil {
            guard fill() else { throw Failure.gone }
            while from + 3 < buffer.count {
                if buffer[from] == 13, buffer[from + 1] == 10, buffer[from + 2] == 13, buffer[from + 3] == 10 { end = from; break }
                from += 1
            }
            if end ?? buffer.count > Self.longestHead { throw Failure.refused(status: 431, message: "Request Header Fields Too Large") }
        }
        let lines = String(decoding: buffer[..<end!], as: UTF8.self).components(separatedBy: "\r\n")
        at = end! + 4
        let parts = lines[0].split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, let (headers, sent) = HttpServer.headers(lines.dropFirst()) else { throw Self.bad() }
        return Head(method: parts[0].uppercased(), uri: String(parts[1]), headers: headers, sent: sent)
    }

    private static func bad(_ why: String = "Bad Request") -> Failure { .refused(status: 400, message: why) }
    private static let tooLarge = Failure.refused(status: 413, message: "Payload Too Large")
    private static let cutOff = bad("The request ended before all of it had arrived")

    // MARK: The body

    /// The whole body, or an error: it is longer than `limit`, the connection ended before it did, or its length can't be told.
    mutating func body(_ headers: [String: String], limit: Int) throws -> Data {
        if let coding = headers["transfer-encoding"] {
            // With both, two servers can disagree where the request ends
            guard headers["content-length"] == nil else { throw Self.bad() }
            guard coding.lowercased() == "chunked" else { throw Failure.refused(status: 501, message: "This Transfer-Encoding isn't supported: send the body as it is, or chunked") }
            return try chunks(limit: limit)
        }
        let given = headers["content-length"] ?? "0"
        guard !given.isEmpty, given.utf8.allSatisfy({ (48...57).contains($0) }) else { throw Self.bad() }
        guard let length = Int(given), length <= limit else { throw Self.tooLarge }
        var body = Data()
        try take(length, into: &body)
        return body
    }

    private mutating func take(_ count: Int, into body: inout Data) throws {
        var missing = count
        while missing > 0 {
            if at == buffer.count, !fill() { throw Self.cutOff }
            let n = min(missing, buffer.count - at)
            body.append(contentsOf: buffer[at..<(at + n)])
            at += n
            missing -= n
        }
    }

    private mutating func chunks(limit: Int) throws -> Data {
        var body = Data()
        while true {
            let digits = try line(Self.longestChunkLine).prefix { $0 != 0x3B } // (; and what an extension says)
            let size = String(decoding: digits, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard !size.isEmpty, size.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { throw Self.bad() }
            guard let length = Int(size, radix: 16), length <= limit - body.count else { throw Self.tooLarge }
            if length == 0 { break }
            try take(length, into: &body)
            guard try line(0).isEmpty else { throw Self.bad() }
        }
        // Headers may follow. Nobody asked for them
        var left = Self.longestTrailer
        while true {
            let trailer = try line(left)
            if trailer.isEmpty { return body }
            left -= trailer.count + 2
            if left < 0 { throw Self.bad() }
        }
    }

    /// The bytes up to the next line break (CR LF), which is taken too.
    private mutating func line(_ longest: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        while true {
            if at == buffer.count, !fill() { throw Self.cutOff }
            let c = buffer[at]
            at += 1
            if c == 10 {
                guard out.last == 13 else { throw Self.bad() }
                return out.dropLast()
            }
            guard out.last != 13, out.count <= longest else { throw Self.bad() }
            out.append(c)
        }
    }
}
