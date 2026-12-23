import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Concurrent POSIX socket HTTP/1.1 + SSE server for `lyns serve` and standalone Swift apps.
/// Enforces streaming body size limits (returns 413 before buffering oversized bodies, H-06),
/// preserves raw peer socket IP (H-01/H-12), and serves static files with traversal/symlink/dotfile protection (H-10).
public final class HttpServer: @unchecked Sendable {
    public let host: String
    public let requestedPort: UInt16
    public private(set) var boundPort: UInt16 = 0
    public let maxBodyBytes: Int
    public let publicDir: String?
    private let handler: @Sendable (Request) -> Response
    private let running = Locked(false)
    private let listenFdBox = Locked<Int32>(-1)

    public init(
        host: String = "127.0.0.1",
        port: UInt16 = 8080,
        maxBodyBytes: Int = Request.defaultMaxUploadBytes,
        publicDir: String? = nil,
        handler: @escaping @Sendable (Request) -> Response
    ) {
        self.host = host
        self.requestedPort = port
        self.maxBodyBytes = maxBodyBytes
        self.publicDir = publicDir
        self.handler = handler
    }

    public func start(blocking: Bool = true) throws {
        let fd = Sockets.make(AF_INET, Sockets.stream, 0)
        guard fd >= 0 else {
            throw LynFrameworkError("Failed to create listening socket (errno \(errno))")
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = requestedPort.bigEndian
        let bindHost = (host == "localhost" || host.isEmpty) ? "127.0.0.1" : host
        if bindHost == "0.0.0.0" {
            addr.sin_addr.s_addr = INADDR_ANY
        } else {
            inet_pton(AF_INET, bindHost, &addr.sin_addr)
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            let code = errno
            _ = close(fd)
            if code == EADDRINUSE { throw LynFrameworkError("Port \(requestedPort) is in use: another program listens there. Stop it, or take another port with --port") }
            throw LynFrameworkError("Can't listen on \(bindHost):\(requestedPort): \(String(cString: strerror(code)))")
        }

        // Read actual bound port (supports port 0 ephemeral binding in tests!)
        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &boundLen)
            }
        }
        boundPort = UInt16(bigEndian: boundAddr.sin_port)

        guard listen(fd, 128) == 0 else {
            _ = close(fd)
            throw LynFrameworkError("Failed to listen on \(bindHost):\(boundPort) (errno \(errno))")
        }

        listenFdBox.current = fd
        running.current = true

        let acceptLoop: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            let workers = HttpWorkers()
            while self.running.current {
                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Sockets.accept(fd, sockPtr, &clientLen)
                    }
                }
                if clientFd < 0 {
                    if !self.running.current { break }
                    continue
                }
                var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var addrCopy = clientAddr.sin_addr
                inet_ntop(AF_INET, &addrCopy, &ipBuf, socklen_t(INET_ADDRSTRLEN))
                let peerIp = String(decoding: ipBuf.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                workers.run {
                    self.handleClient(fd: clientFd, peerIp: peerIp)
                }
            }
        }

        if blocking {
            acceptLoop()
        } else {
            DispatchQueue.global(qos: .userInitiated).async(execute: acceptLoop)
        }
    }

    public func stop() {
        running.current = false
        let fd = listenFdBox.withLock { f -> Int32 in
            let prev = f
            f = -1
            return prev
        }
        if fd >= 0 {
            _ = shutdown(fd, Int32(SHUT_RDWR))
            _ = close(fd)
        }
    }

    /// The headers by their name in small letters, and each as it was sent. Nil when a line isn't a header: what a proxy in
    /// front made of it isn't known, so nothing is guessed (a line that goes on with the one before it, a bare line break).
    static func headers(_ lines: some Sequence<String>) -> ([String: String], [(name: String, value: String)])? {
        var byName: [String: String] = [:]
        var sent: [(name: String, value: String)] = []
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex, !line.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) else { return nil }
            let name = String(line[..<colon])
            guard !name.contains(where: \.isWhitespace) else { return nil }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            sent.append((name: name, value: value))
            let key = name.lowercased()
            if let before = byName[key] {
                if key == "host" || key == "content-length" { return nil }
                byName[key] = before + (key == "cookie" ? "; " : ", ") + value
            } else {
                byName[key] = value
            }
        }
        return (byName, sent)
    }

    private func handleClient(fd: Int32, peerIp: String) {
        var streams = false
        defer { if !streams { _ = close(fd) } }
        var tv = timeval(tv_sec: 15, tv_usec: 0)
        Sockets.noSigpipe(fd)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        // Read headers (cap at 64 KiB)
        var raw = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        let headerSep = Data("\r\n\r\n".utf8)
        var sepRange: Range<Data.Index>?

        while sepRange == nil {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { return }
            raw.append(contentsOf: buf[0..<n])
            sepRange = raw.range(of: headerSep)
            if raw.count > 65_536 && sepRange == nil {
                sendResponse(fd: fd, response: Response.text("Request Header Fields Too Large", status: 431))
                return
            }
        }

        guard let sep = sepRange else { return }
        let headerStr = String(decoding: raw[raw.startIndex..<sep.lowerBound], as: UTF8.self)
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            sendResponse(fd: fd, response: Response.text("Bad Request", status: 400))
            return
        }
        let method = String(parts[0]).uppercased()
        let rawUri = String(parts[1])

        guard let (headers, sent) = Self.headers(lines.dropFirst()) else {
            sendResponse(fd: fd, response: Response.text("Bad Request", status: 400))
            return
        }

        // H-06: Enforce body limit BEFORE buffering the entire body
        let isMultipart = (headers["content-type"] ?? "").lowercased().contains("multipart/form-data")
        let effectiveMax = isMultipart ? maxBodyBytes : min(maxBodyBytes, Request.defaultMaxBodyBytes)
        let length = headers["content-length"] ?? "0"
        guard !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }) else {
            sendResponse(fd: fd, response: Response.text("Bad Request", status: 400))
            return
        }
        let contentLength = Int(length) ?? .max
        if contentLength > effectiveMax {
            sendResponse(fd: fd, response: Response.json(["ok": .bool(false), "error": .string("Payload Too Large")], status: 413))
            return
        }

        var body = Data(raw[sep.upperBound..<raw.endIndex])
        while body.count < contentLength {
            let remaining = contentLength - body.count
            let toRead = min(buf.count, remaining)
            let n = recv(fd, &buf, toRead, 0)
            if n <= 0 { break }
            body.append(contentsOf: buf[0..<n])
            if body.count > effectiveMax {
                sendResponse(fd: fd, response: Response.json(["ok": .bool(false), "error": .string("Payload Too Large")], status: 413))
                return
            }
        }
        if body.count > contentLength && contentLength > 0 {
            body = body.prefix(contentLength)
        }

        let req = Request(method: method, uri: rawUri, headers: headers, body: body, remoteAddr: peerIp, scheme: "http", sentHeaders: sent)

        // Serve static files from publicDir if present (H-10 safe)
        if (method == "GET" || method == "HEAD"), let pub = publicDir,
           let staticRes = Self.serveStaticFile(path: req.path, publicDir: pub, headOnly: method == "HEAD") {
            sendResponse(fd: fd, response: staticRes)
            return
        }

        var res = handler(req)
        if method == "HEAD" { res.body = Data(); res.stream = nil }
        guard let stream = res.stream else { return sendResponse(fd: fd, response: res) }
        streams = true
        let head = Self.head(res, length: nil)
        // (its own thread: there are only so many workers, and this may take minutes)
        Thread.detachNewThread {
            defer { _ = close(fd) }
            guard (try? Sockets.write(fd, head)) != nil else { return }
            stream { (try? Sockets.write(fd, Data($0.utf8))) != nil }
        }
    }

    /// The status and the headers. length: nil when the end of the connection is the end of the answer.
    private static func head(_ response: Response, length: Int?) -> Data {
        var head = "HTTP/1.1 \(response.status) \(Response.statusPhrase(response.status))\r\n"
        var hasLength = length == nil
        var hasConnection = false
        for (k, v) in response.headers {
            let lower = k.lowercased()
            if lower == "content-length" { if length == nil { continue }; hasLength = true }
            if lower == "connection" { hasConnection = true }
            if lower == "x-powered-by" { continue }
            head += "\(k): \(Response.sanitizeHeaderValue(v))\r\n"
        }
        if !hasLength, let length { head += "Content-Length: \(length)\r\n" }
        if !hasConnection { head += "Connection: close\r\n" }
        return Data((head + "\r\n").utf8)
    }

    private func sendResponse(fd: Int32, response: Response) {
        try? Sockets.write(fd, Self.head(response, length: response.body.count) + response.body)
    }

    /// Hardened static file server (H-10):
    /// - Blocks traversal (`..`, `%2e%2e`, backslashes, double-decoding)
    /// - Blocks dotfiles (except `.well-known/`)
    /// - Verifies `realpath` stays strictly inside `publicDir` (blocks escaping symlinks)
    public static func serveStaticFile(path rawPath: String, publicDir: String, headOnly: Bool = false) -> Response? {
        guard !rawPath.isEmpty, rawPath != "/" else { return nil }
        // Decode up to twice to catch double-encoding traversal attempts
        let once = rawPath.removingPercentEncoding ?? rawPath
        let decoded = once.removingPercentEncoding ?? once
        if decoded.contains("\0") || decoded.contains("\\") { return nil }
        let normalized = decoded.replacingOccurrences(of: "\\", with: "/")
        let segments = normalized.split(separator: "/", omittingEmptySubsequences: true)
        guard !segments.isEmpty else { return nil }
        for (idx, seg) in segments.enumerated() {
            if seg == "." || seg == ".." { return nil }
            if seg.hasPrefix(".") {
                // Allow only top-level `.well-known/`
                if !(idx == 0 && seg == ".well-known") {
                    return nil
                }
            }
        }

        let fm = FileManager.default
        let rootReal = URL(fileURLWithPath: publicDir).standardizedFileURL.resolvingSymlinksInPath().path
        let candidate = (rootReal as NSString).appendingPathComponent(segments.joined(separator: "/"))
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        let fileReal = URL(fileURLWithPath: candidate).standardizedFileURL.resolvingSymlinksInPath().path
        guard fileReal.hasPrefix(rootReal + "/") else {
            return nil
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: fileReal)) else {
            return nil
        }
        let mime = mimeType(for: (fileReal as NSString).pathExtension.lowercased())
        var res = Response(status: 200, headers: [
            ("Content-Type", mime),
            ("X-Content-Type-Options", "nosniff"),
            ("Cache-Control", "public, max-age=300")
        ], body: headOnly ? Data() : data)
        if headOnly {
            res.setHeader("Content-Length", String(data.count))
        }
        return res
    }

    public static func mimeType(for ext: String) -> String {
        switch ext {
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "html", "htm": return "text/html; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "ico": return "image/x-icon"
        case "woff2": return "font/woff2"
        case "txt": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}
