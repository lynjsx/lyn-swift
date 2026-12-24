import Foundation

// MARK: - Errors while developing (H-02)

/// Who reads what an error tells: its message, its kind, code, paths, SQL and headers. That is the developer, at the computer
/// where the development server runs (the rule of Lyn Studio, `LocalVisitor`). `lyns serve --host=0.0.0.0` and tunnels let
/// others in too: they get what production gives, and the terminal has the rest.
enum ErrorDetails {
    static func isAllowed(_ request: Request? = RequestScope.request) -> Bool {
        // (a call from the app to one of its services comes from this computer for a visitor anywhere)
        !Env.isProduction() && !Mesh.isIsolatedService() && request.map(LocalVisitor.isLocal) == true
    }

    /// An error's message for the developer (secrets masked), or nil for everybody else.
    static func message(_ error: any Error, _ request: Request? = RequestScope.request) -> String? {
        ServerRegistry.isDebug() && isAllowed(request) ? Mask.message(error) : nil
    }

    /// What everybody else gets for an error of a page. While developing it says where the developer finds more.
    static func plain(_ request: Request) -> Response {
        if request.expectsJson { return Response.json(["error": .string("Internal Server Error")], status: 500, headers: [("Cache-Control", "no-store")]) }
        if Env.isProduction() { return Response.html("<!doctype html><html><body><h1>500 Internal Server Error</h1></body></html>", status: 500, headers: [("Cache-Control", "no-store")]) }
        // (the title and the line breaks: a page that is open shows this text over itself, see errorText() in hmr.js)
        return Response.html("""
        <!DOCTYPE html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Lyn error</title></head>
        <body>
        <h1>Something went wrong</h1>
        <p>The details are in the terminal of the development server, and in a browser on the developer's own computer.</p>
        </body>
        </html>

        """, status: 500, headers: [("Cache-Control", "no-store")])
    }
}

/// The page for an error while developing: the source with its line, the SQL and the request's headers.
public enum ErrorPage {
    /// - source: the `.lyns` file of the page or endpoint, for an error that doesn't say where it is from
    public static func render(
        error: Error,
        project: LynProject?,
        request: Request,
        queries: [SqlQueryLog] = [],
        studioPath: String = Studio.prefix,
        source: String? = nil
    ) -> Response {
        guard ErrorDetails.isAllowed(request) else { return ErrorDetails.plain(request) }

        let errType = String(describing: type(of: error))
        let message = Mask.message(error)
        var file = source ?? ""
        var line = 0
        if let ce = error as? CompileError {
            file = ce.file
            line = ce.line
        } else if let at = LynPlace.current {
            (file, line) = at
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
            let hi = min(lines.count, max(1, line) + 8)
            if lo <= hi {
                var rows = ""
                for l in lo...hi {
                    let cls = l == line ? " style=\"background:#3b1d24;color:#fecaca;\"" : ""
                    rows += "<div\(cls)><span style=\"color:#64748b;display:inline-block;width:44px;text-align:right;margin-right:12px;\">\(l)</span>\(Html.escape(lines[l - 1]))</div>"
                }
                snippetHtml = "<section class=\"card\"><h3>Source: \(Html.escape(file))\(line > 0 ? ":\(line)" : "")</h3><pre>\(rows)</pre></section>"
            }
        }

        let sqlRows = queries.map { q in
            "<tr><td><code>\(Html.escape(Mask.message(q.sql)))</code></td><td>\(String(format: "%.2f ms", q.durationMs))</td><td>\(q.rowCount)</td></tr>"
        }.joined()
        let redactor = Redactor()
        let headerRows = request.headers.keys.sorted().map { k in
            let v = redactor.header(k, request.headers[k] ?? "")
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
            scan((project.rootDir as NSString).appendingPathComponent(folder), extensions: Set(SourceFile.extensions + ["swift"]), into: &codeAcc)
        } }
        scan(project.publicDir, extensions: ["css"], into: &cssAcc)

        let codeHash = String(LynCrypto.sha256Hex(codeAcc).prefix(16))
        let cssHash = String(LynCrypto.sha256Hex(cssAcc).prefix(16))
        return (codeHash, cssHash)
    }

    public func response(for request: Request) -> Response {
        let fp = fingerprint()
        let accept = (request.header("accept") ?? "").lowercased()
        let payload = LynValue.object([("code", .string(fp.code)), ("css", .string(fp.css))]).toJSONString()
        if accept.contains("text/event-stream") || request.query["stream"] == "1" {
            return Response.sse("retry: 1000\ndata: \(payload)\n\n")
        }
        return Response.json(["code": .string(fp.code), "css": .string(fp.css)], status: 200, headers: [
            ("Cache-Control", "no-store")
        ])
    }
}
