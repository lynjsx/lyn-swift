import Foundation

// MARK: - Request & SQL Profiler (80-entry ring buffer, 0600 file, sensitive redaction)

public struct ProfiledRequest: Sendable {
    public let id: String
    public let timestamp: Int64
    public let method: String
    public let path: String
    public let status: Int
    public let durationMs: Double
    public let responseBytes: Int
    public let clientIp: String
    public let routeKind: String
    public let handler: String
    public let user: [String: LynValue]?
    public let impersonating: Bool
    public let contextSnapshot: [String: LynValue]
    public let requestHeaders: [String: String]
    public let responseHeaders: [String: String]
    public let payloadPreview: String
    public let queries: [ProfiledQuery]
    public let error: String?

    public func toLynValue() -> LynValue {
        .object([
            ("id", .string(id)),
            ("timestamp", .int(timestamp)),
            ("method", .string(method)),
            ("path", .string(path)),
            ("uri", .string(path)),
            ("time", .string(Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(date: .omitted, time: .standard))),
            ("ip", .string(clientIp)),
            ("route", ["kind": .string(routeKind), "handler": .string(handler), "pattern": .string(path)]),
            ("queryCount", .int(Int64(queries.count))),
            ("totalSqlMs", .double((queries.reduce(0) { $0 + $1.durationMs } * 100).rounded() / 100)),
            ("params", payloadPreview.isEmpty ? [:] : ["body": .string(payloadPreview)]),
            ("headers", .object(requestHeaders.mapValues { .string($0) })),
            ("response", ["size": .int(Int64(responseBytes)), "headers": .object(responseHeaders.mapValues { .string($0) })]),
            ("status", .int(Int64(status))),
            ("durationMs", .double((durationMs * 100).rounded() / 100)),
            ("responseBytes", .int(Int64(responseBytes))),
            ("clientIp", .string(clientIp)),
            ("routeKind", .string(routeKind)),
            ("handler", .string(handler)),
            ("user", user.map { .object($0) } ?? .null),
            ("impersonating", .bool(impersonating)),
            ("context", ["user": user.map { .object($0) } ?? .null, "values": .object(contextSnapshot), "isImpersonating": .bool(impersonating)]),
            ("requestHeaders", .object(requestHeaders.mapValues { .string($0) })),
            ("responseHeaders", .object(responseHeaders.mapValues { .string($0) })),
            ("payloadPreview", .string(payloadPreview)),
            ("queries", .array(queries.map { $0.toLynValue() })),
            ("sqlCount", .int(Int64(queries.count))),
            ("sqlMs", .double((queries.reduce(0) { $0 + $1.durationMs } * 100).rounded() / 100)),
            ("error", error.map { .string($0) } ?? .null)
        ])
    }
}

public struct ProfiledQuery: Sendable {
    public let sql: String
    public let bindings: [LynValue]
    public let durationMs: Double
    public let rowCount: Int

    public func toLynValue() -> LynValue {
        .object([
            ("sql", .string(sql)),
            ("bindings", .array(bindings)),
            ("durationMs", .double((durationMs * 100).rounded() / 100)),
            ("rows", .int(Int64(rowCount))),
            ("rowCount", .int(Int64(rowCount)))
        ])
    }
}

public final class Profiler: @unchecked Sendable {
    public static let maxEntries = 80
    public static let maxQueriesPerRequest = 50
    public static let maxBodyChars = 4096
    public static let mask = "••••••••"

    private static let redactedHeaders: Set<String> = [
        "cookie", "set-cookie", "authorization", "x-csrf-token", "x-api-key", "proxy-authorization"
    ]
    private static let sensitiveKeys = [
        "password", "password_confirmation", "passwd", "pwd", "passphrase",
        "secret", "token", "access_token", "refresh_token", "api_key", "apikey",
        "private_key", "credit_card", "cvv", "ssn"
    ]

    public let storagePath: String?
    private let entries = Locked<[ProfiledRequest]>([])

    public init(cacheDir: String? = nil) {
        self.storagePath = cacheDir.map { ($0 as NSString).appendingPathComponent("studio-profiler.json") }
    }

    public func record(
        request: Request,
        response: Response,
        durationMs: Double,
        routeKind: String,
        handler: String,
        queries: [SqlQueryLog],
        error: String? = nil
    ) {
        var reqHeaders: [String: String] = [:]
        for (k, v) in request.headers {
            reqHeaders[k] = Self.redactedHeaders.contains(k.lowercased()) ? Self.mask : v
        }
        var resHeaders: [String: String] = [:]
        for (k, v) in response.headers {
            resHeaders[k.lowercased()] = Self.redactedHeaders.contains(k.lowercased()) ? Self.mask : v
        }
        let redactedPayload = Self.redactPayload(request.bodyString)
        let redactedQueries = queries.prefix(Self.maxQueriesPerRequest).map { q in
            ProfiledQuery(
                sql: q.sql,
                bindings: Self.redactSqlBindings(sql: q.sql, bindings: q.bindings),
                durationMs: q.durationMs,
                rowCount: q.rowCount
            )
        }

        let entry = ProfiledRequest(
            id: LynCrypto.randomHex(6),
            timestamp: Int64(Date().timeIntervalSince1970),
            method: request.method,
            path: request.path,
            status: response.status,
            durationMs: durationMs,
            responseBytes: response.body.count,
            clientIp: request.clientIp(),
            routeKind: routeKind,
            handler: handler,
            user: Auth.user(),
            impersonating: Auth.isImpersonating(),
            contextSnapshot: Context.snapshot(),
            requestHeaders: reqHeaders,
            responseHeaders: resHeaders,
            payloadPreview: String(redactedPayload.prefix(Self.maxBodyChars)),
            queries: redactedQueries,
            error: error
        )

        entries.withLock { list in
            list.insert(entry, at: 0)
            if list.count > Self.maxEntries { list.removeLast(list.count - Self.maxEntries) }
        }
        persist()
    }

    public func all() -> [ProfiledRequest] { entries.current }

    public func clear() {
        entries.withLock { $0.removeAll() }
        persist()
    }

    private func persist() {
        guard let path = storagePath else { return }
        let json = LynValue.array(all().map { $0.toLynValue() }).toJSONData()
        try? FilePermissions.writePrivateFile(json, to: path)
    }

    public static func redactPayload(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        if let parsed = try? LynValue.parseJSON(raw) {
            return redactValue(parsed, depth: 0).toJSONString()
        }
        return String(raw.prefix(maxBodyChars))
    }

    private static func redactValue(_ v: LynValue, depth: Int) -> LynValue {
        if depth > 6 { return .string("…") }
        switch v {
        case .object(let map):
            var out = OrderedMap()
            for (k, val) in map {
                let lower = k.lowercased()
                if sensitiveKeys.contains(where: { lower.contains($0) }) {
                    out[k] = .string(mask)
                } else {
                    out[k] = redactValue(val, depth: depth + 1)
                }
            }
            return .object(out)
        case .array(let arr):
            return .array(arr.prefix(100).map { redactValue($0, depth: depth + 1) })
        default:
            return v
        }
    }

    public static func redactSqlBindings(sql: String, bindings: [LynValue]) -> [LynValue] {
        let lowerSql = sql.lowercased()
        let sqlMentionsSecret = sensitiveKeys.contains { lowerSql.contains($0) }
        return bindings.map { b in
            if case .string(let s) = b {
                if s.hasPrefix("pbkdf2_sha256$") || s.hasPrefix("$2") || s.hasPrefix("$argon2") || sqlMentionsSecret {
                    return .string(mask)
                }
            }
            return b
        }
    }
}

// MARK: - Dev Error Page (Ignition-style .lyns source-mapped 500 overlay, dev only H-02)

public enum ErrorPage {
    public static func render(
        error: Error,
        project: LynProject?,
        request: Request,
        queries: [SqlQueryLog] = [],
        studioPath: String = Studio.prefix
    ) -> Response {
        if Env.isProduction() {
            if request.expectsJson {
                return Response.json(["error": .string("Internal Server Error")], status: 500, headers: [("Cache-Control", "no-store")])
            }
            return Response.html("<!doctype html><html><body><h1>500 Internal Server Error</h1></body></html>", status: 500, headers: [("Cache-Control", "no-store")])
        }

        let errType = String(describing: type(of: error))
        let message = error.localizedDescription
        var file = ""
        var line = 0
        if let ce = error as? CompileError {
            file = ce.file
            line = ce.line
        }

        if request.expectsJson {
            return Response.json([
                "error": .string(message),
                "exception": .string(errType),
                "file": .string(file),
                "line": .int(Int64(line))
            ], status: 500, headers: [("Cache-Control", "no-store")])
        }

        var snippetHtml = ""
        if !file.isEmpty, let content = try? String(contentsOfFile: file, encoding: .utf8) {
            let lines = content.components(separatedBy: "\n")
            let lo = max(1, line - 8)
            let hi = min(lines.count, line + 8)
            if lo <= hi {
                var rows = ""
                for l in lo...hi {
                    let cls = l == line ? " style=\"background:#3b1d24;color:#fecaca;\"" : ""
                    rows += "<div\(cls)><span style=\"color:#64748b;display:inline-block;width:44px;text-align:right;margin-right:12px;\">\(l)</span>\(Html.escape(lines[l - 1]))</div>"
                }
                snippetHtml = "<section class=\"card\"><h3>Source: \(Html.escape(file)):\(line)</h3><pre>\(rows)</pre></section>"
            }
        }

        let sqlRows = queries.map { q in
            "<tr><td><code>\(Html.escape(q.sql))</code></td><td>\(String(format: "%.2f ms", q.durationMs))</td><td>\(q.rowCount)</td></tr>"
        }.joined()
        let headerRows = request.headers.keys.sorted().map { k in
            let v = ["cookie", "authorization", "x-csrf-token"].contains(k) ? "••••••••" : (request.headers[k] ?? "")
            return "<tr><td><code>\(Html.escape(k))</code></td><td><code>\(Html.escape(v))</code></td></tr>"
        }.joined()

        let html = """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>\(Html.escape(errType)) — Lyn-Swift Dev Error</title>
        <style>
        body{margin:0;background:#0b1020;color:#e2e8f0;font-family:ui-sans-serif,system-ui,sans-serif;padding:28px;}
        .wrap{max-width:1040px;margin:0 auto;}
        .hero{background:#181f36;border:1px solid #ef4444;border-radius:12px;padding:24px;margin-bottom:20px;}
        .badge{display:inline-block;background:#ef4444;color:#fff;padding:3px 10px;border-radius:999px;font-size:12px;font-weight:700;}
        h1{margin:12px 0 6px;font-size:22px;color:#fff;}
        .card{background:#11182d;border:1px solid #243050;border-radius:10px;padding:18px;margin-bottom:16px;}
        pre{overflow:auto;background:#090d1a;padding:14px;border-radius:8px;font-family:ui-monospace,SFMono-Regular,monospace;font-size:13px;line-height:1.5;}
        table{width:100%;border-collapse:collapse;font-size:13px;}
        td,th{text-align:left;padding:7px 10px;border-bottom:1px solid #1e293b;}
        a{color:#38bdf8;text-decoration:none;}
        </style>
        </head>
        <body><div class="wrap">
          <div class="hero">
            <span class="badge">\(Html.escape(errType))</span>
            <h1>\(Html.escape(message))</h1>
            <p style="color:#94a3b8;margin:6px 0 0;">\(Html.escape(request.method)) \(Html.escape(request.path)) · <a href="\(Html.escape(studioPath))">Open Lyn Studio ↗</a></p>
          </div>
          \(snippetHtml)
          <section class="card"><h3>SQL Queries (\(queries.count))</h3><table><thead><tr><th>SQL</th><th>Duration</th><th>Rows</th></tr></thead><tbody>\(sqlRows.isEmpty ? "<tr><td colspan=\"3\" style=\"color:#64748b\">No queries executed</td></tr>" : sqlRows)</tbody></table></section>
          <section class="card"><h3>Request Headers</h3><table><tbody>\(headerRows)</tbody></table></section>
        </div></body></html>
        """
        return Response.html(html, status: 500, headers: [("Cache-Control", "no-store")])
    }
}

// MARK: - Hot Module Reloading (`/_lyn/hmr` JSON poll + SSE push)

public final class Hmr: @unchecked Sendable {
    public static let path = "/_lyn/hmr"
    /// Says whose server this is, for `lyns serve --reuse`
    static let projectHeader = "X-Lyn-Project"
    /// A project's folder, as a number that doesn't say where it is
    static func projectId(_ dir: String) -> String {
        let real = realpath(dir, nil)
        defer { free(real) }
        return String(LynCrypto.sha256Hex("lyn:" + (real.map { String(cString: $0) } ?? dir)).prefix(16))
    }
    public let project: LynProject

    private let buildStatus: String?

    /// buildStatus: where `lyns serve` writes about the app's builds, for a compiled app: it changes when a build ends,
    /// not when a file does.
    public init(project: LynProject, buildStatus: String? = nil) {
        self.project = project
        self.buildStatus = buildStatus
    }

    public func fingerprint() -> (code: String, css: String) {
        let fm = FileManager.default
        var codeAcc = ""
        var cssAcc = ""
        let skipDirs: Set<String> = [".git", ".build", "node_modules", "vendor", "storage", ".lyn-cache"]

        func scan(_ dir: String, extensions: Set<String>, into acc: inout String) {
            guard fm.fileExists(atPath: dir), let en = fm.enumerator(atPath: dir) else { return }
            var count = 0
            while let rel = en.nextObject() as? String {
                if count >= 5000 { break }
                let firstSeg = String(rel.split(separator: "/").first ?? "")
                if skipDirs.contains(firstSeg) || firstSeg.hasPrefix(".") {
                    en.skipDescendants()
                    continue
                }
                let ext = (rel as NSString).pathExtension.lowercased()
                guard extensions.contains(ext) else { continue }
                count += 1
                let full = (dir as NSString).appendingPathComponent(rel)
                if let attrs = try? fm.attributesOfItem(atPath: full) {
                    let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                    let sz = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    acc += "\(rel):\(Int64(mtime * 1000)):\(sz)\n"
                }
            }
        }

        if let buildStatus {
            codeAcc = (try? String(contentsOfFile: buildStatus, encoding: .utf8)) ?? ""
        } else { for folder in project.config.sources.keys.sorted() {
            scan((project.rootDir as NSString).appendingPathComponent(folder), extensions: ["lyns", "swift"], into: &codeAcc)
        } }
        scan(project.publicDir, extensions: ["css"], into: &cssAcc)

        let codeHash = String(LynCrypto.sha256Hex(codeAcc).prefix(16))
        let cssHash = String(LynCrypto.sha256Hex(cssAcc).prefix(16))
        return (codeHash, cssHash)
    }

    public func response(for request: Request) -> Response {
        let fp = fingerprint()
        let project = Self.projectId(self.project.rootDir)
        let accept = (request.header("accept") ?? "").lowercased()
        let payload = LynValue.object([("code", .string(fp.code)), ("css", .string(fp.css))]).toJSONString()
        if accept.contains("text/event-stream") || request.query["stream"] == "1" {
            return Response.sse("retry: 1000\ndata: \(payload)\n\n").withHeader(Self.projectHeader, project)
        }
        return Response.json(["code": .string(fp.code), "css": .string(fp.css)], status: 200, headers: [
            ("Cache-Control", "no-store"), (Self.projectHeader, project)
        ])
    }
}
