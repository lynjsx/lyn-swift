import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Whether a request comes from this computer, for what only the developer may use: Lyn Studio, the Admin Console without
/// a sign-in, its quick sign-in, hot reloading and source maps. They all ask here, so there is one rule.
///
/// A connection from 127.0.0.1 isn't enough: a tunnel (ngrok, cloudflared) or a proxy runs on this computer too, and
/// connects from there for a visitor anywhere. Most say in a header for whom, so every address in such a header has to be
/// this computer's as well. Headers can only make a visitor less local: one who connects from elsewhere stays remote.
///
/// What passes on nothing can't be told from a browser here: raw TCP (`ssh -R`, `ngrok tcp`), and a proxy that isn't set
/// to send X-Forwarded-For, such as nginx with only `proxy_pass`.
public enum LocalVisitor {
    /// The ends of the names of the headers that hold a visitor's address: X-Forwarded-For, X-Original-Forwarded-For,
    /// X-Real-IP, CF-Connecting-IP, True-Client-IP, X-Client-IP, X-Cluster-Client-IP, Fly-Client-IP …
    private static let addressHeaders = ["forwarded-for", "real-ip", "connecting-ip", "client-ip"]

    /// Whether the developer at this computer made the request, at any name.
    ///
    /// It starts from the address that connected, never from the one that `Request.trustProxies` takes from a header.
    public static func isLocal(_ request: Request) -> Bool {
        isLoopback(request.remoteAddr) && elsewhere(request) == nil
    }

    /// Whether the request was made to a name of this computer (or to none, which no browser and no tunnel does).
    public static func asksForThisComputer(_ request: Request) -> Bool {
        guard let host = request.header("host").map(trim), !host.isEmpty else { return true }
        return isLocalHost(host)
    }

    /// For a refusal: what says that the visitor is elsewhere. Nothing when it is only the address that connected.
    public static func reason(_ request: Request) -> String {
        guard let header = elsewhere(request) else { return "" }
        return ". This request is from another computer, or came through a proxy or tunnel (\(header)): open it at localhost, on the port `lyns serve` shows"
    }

    /// The first header that says the request was made for someone elsewhere, as "Name: value", or nil.
    static func elsewhere(_ request: Request) -> String? {
        let host = request.header("host").flatMap(hostName)
        var passedOn: String?
        var addressGiven = false
        // (as they were sent, each of them: one that a visitor sent doesn't hide the one a tunnel added)
        for (name, sent) in request.sentHeaders {
            let value = trim(sent)
            if value.isEmpty { continue }
            // X_Forwarded_For and X.Forwarded.For are X-Forwarded-For to many servers
            let key = headerName(name)
            var hops: [Substring] = [], names: [Substring] = [], broken = false
            if key == "forwarded" {
                for pair in value.split(whereSeparator: { $0 == "," || $0 == ";" }) where !trim(pair).isEmpty {
                    // name=value and nothing else: what is more could be what a visitor sent to hide what the proxy added
                    let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    let part = trim(parts[0]).lowercased(), said = parts.count == 2 ? trim(parts[1]) : ""
                    guard !part.isEmpty, !part.contains(where: { $0.isWhitespace || $0 == "\"" }), let plain = unquoted(said), !trim(plain).isEmpty, said.hasPrefix("\"") || !said.contains(where: \.isWhitespace) else { broken = true; continue }
                    if part == "for" { hops.append(parts[1]) } else if part == "host" { names.append(parts[1]) }
                }
            } else if addressHeaders.contains(where: key.hasSuffix) {
                hops = value.split(separator: ",")
            } else if key == "x-forwarded-host" {
                // A tunnel that asks for localhost says here which name the visitor used
                names = value.split(separator: ",")
            } else if key != "via" && !key.hasPrefix("x-forwarded-") {
                continue
            }
            let shown = "\(key.split(separator: "-").map(\.capitalized).joined(separator: "-")): \(value.prefix(100))"
            if passedOn == nil { passedOn = shown }
            for hop in hops where !trim(hop).isEmpty {
                guard isLoopbackHop(trim(hop)) else { return shown }
                addressGiven = true
            }
            for name in names where !trim(name).isEmpty {
                guard let given = unquoted(trim(name)), isLocalHost(given) || (host != nil && hostName(given) == host) else { return shown }
            }
            if broken { return shown }
        }
        if let passedOn, !addressGiven { return "\(passedOn), without the visitor's address" }
        return nil
    }

    /// Whether an address is this computer's: 127.0.0.0/8 or ::1, also as ::ffff:127.0.0.1. Only a whole address is one:
    /// not 127.1, 0177.0.0.1, 127.0.0.1.example.com or ::1%lo0.
    public static func isLoopback(_ address: String) -> Bool {
        let text = trim(address).lowercased()
        if text == "localhost" { return true }
        switch ipBytes(text) {
        case let b? where b.count == 4: return b[0] == 127
        case let b?: return b[..<10].allSatisfy { $0 == 0 } && (b[10] == 0xff && b[11] == 0xff && b[12] == 127 || b[10...] == [0, 0, 0, 0, 0, 1])
        case nil: return false
        }
    }

    /// Whether a Host header names this computer: localhost, *.localhost, 127.0.0.1 or [::1], with any port.
    public static func isLocalHost(_ host: String) -> Bool {
        guard let name = hostName(host) else { return false }
        return name == "localhost" || name.hasSuffix(".localhost") || isLoopback(name)
    }

    /// The name in a Host header, in small letters, without its port or IPv6 brackets: `[::1]:8080` is `::1`. Nil when it
    /// isn't a name with maybe a port and nothing else: `localhost:80@evil.test` and `[::1].evil.test` name nothing.
    public static func hostName(_ host: String) -> String? {
        let text = trim(host).lowercased()
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]"), isPort(text[text.index(after: close)...]) else { return nil }
            let address = String(text[text.index(after: text.startIndex)..<close])
            return isIPv6(address) ? address : nil
        }
        if text.utf8.lazy.filter({ $0 == 0x3A }).count > 1 { return isIPv6(text) ? text : nil }
        let colon = text.firstIndex(of: ":") ?? text.endIndex
        guard isPort(text[colon...]), let first = text.utf8.first, first != 0x2E, colon != text.startIndex,
              text[..<colon].utf8.allSatisfy({ c in
                  (0x61...0x7A).contains(c) || (0x30...0x39).contains(c) || c == 0x2D || c == 0x2E || c == 0x5F || c >= 0x80
              }) else { return nil }
        return String(text[..<colon])
    }

    /// Whether it is an IP address, in full.
    static func isAddress(_ text: String) -> Bool { ipBytes(text) != nil }

    /// A header's name with every character other than letters and digits as `-`.
    static func headerName(_ name: String) -> String {
        String(String.UnicodeScalarView(name.lowercased().unicodeScalars.map { s in
            ("a"..."z").contains(s) || ("0"..."9").contains(s) ? s : "-"
        }))
    }

    /// (spaces and tabs only: a NUL or a line break stays, and is no part of any address or name)
    private static func trim(_ text: some StringProtocol) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    }

    /// "" or `:` with digits
    private static func isPort(_ text: Substring) -> Bool {
        text.isEmpty || (text.utf8.first == 0x3A && text.utf8.dropFirst().allSatisfy { (0x30...0x39).contains($0) })
    }

    private static func isIPv6(_ text: String) -> Bool { ipBytes(text)?.count == 16 }

    /// Quotes are taken away only in pairs: one that a visitor left open can swallow what the proxy wrote after it.
    private static func unquoted(_ text: String) -> String? {
        guard text.contains("\"") else { return text }
        guard text.utf8.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") else { return nil }
        let inner = String(text.dropFirst().dropLast())
        return inner.contains("\"") ? nil : inner
    }

    /// One address with maybe a port: 127.0.0.1, 127.0.0.1:4711, ::1, [::1]:4711. Anything more ("unknown", "_hidden", text
    /// after it) isn't this computer's.
    private static func isLoopbackHop(_ text: String) -> Bool {
        guard let hop = unquoted(text).map(trim), !hop.isEmpty else { return false }
        return hostName(hop).map(isLoopback) ?? false
    }

    /// The 4 or 16 bytes of an address that is written in full: decimal, without leading zeros and without a zone.
    private static func ipBytes(_ text: String) -> [UInt8]? {
        guard text.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) || (0x41...0x46).contains($0) || $0 == 0x3A || $0 == 0x2E }) else { return nil }
        if text.contains(".") { // (010 is 8 to some programs and 10 to others)
            let last = text.split(separator: ":").last ?? ""
            let parts = last.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4, parts.allSatisfy({ $0.count == 1 || $0.first != "0" }) else { return nil }
        }
        if text.contains(":") {
            var address = in6_addr()
            return inet_pton(AF_INET6, text, &address) == 1 ? withUnsafeBytes(of: &address) { Array($0) } : nil
        }
        var address = in_addr()
        return inet_pton(AF_INET, text, &address) == 1 ? withUnsafeBytes(of: &address) { Array($0) } : nil
    }
}

extension Request {
    /// The host name this request asks for, when a tool doesn't answer to it, or nil. DNS rebinding: a page on
    /// attacker.example points its own name at 127.0.0.1, so its requests come from this computer and count as
    /// same-origin. Only Host gives it away.
    /// - local: names of this computer and IP addresses, which nobody can point elsewhere, are fine without being allowed
    func unknownHost(allowed: Set<String>, local: Bool) -> String? {
        guard let raw = header("host")?.trimmingCharacters(in: CharacterSet(charactersIn: " \t")), !raw.isEmpty else { return nil } // (every browser sends it)
        let name = LocalVisitor.hostName(raw)
        if let name, allowed.contains(name) || local && (name == "localhost" || name.hasSuffix(".localhost") || LocalVisitor.isAddress(name)) { return nil }
        return name ?? String(raw.prefix(200))
    }

    /// Host names from an app's settings and from the environment (.env or the process), for `unknownHost`.
    static func hostNames(_ given: [String], env key: String) -> Set<String> {
        let more = [Env.get(key), ProcessInfo.processInfo.environment[key]].compactMap { $0 }.flatMap { $0.split(separator: ",").map(String.init) }
        return Set((given + more).compactMap { LocalVisitor.hostName($0.trimmingCharacters(in: .whitespaces)) })
    }

    /// Whether an Origin is another host. (`null` is what a sandboxed frame or a privacy setting sends: it says nothing.)
    var hasForeignOrigin: Bool {
        guard let origin = header("origin")?.trimmingCharacters(in: .whitespaces), !origin.isEmpty, origin.lowercased() != "null" else { return false }
        let port = origin.lowercased().hasPrefix("https:") ? 443 : 80
        guard let from = Self.normalizedOriginHostPort(origin), let to = Self.normalizedHostHeader(host, defaultPort: port) else { return true }
        return from != to
    }

    /// Why this isn't a call that the tool's own page makes, or nil: that has the header, which another site can't add
    /// without asking first.
    func foreignCall(header name: String, to tool: String) -> String? {
        guard header(name) == "1" else { return "Missing \(name) header" }
        if let site = header("sec-fetch-site")?.trimmingCharacters(in: .whitespaces).lowercased(), site != "same-origin" && site != "none" {
            return "Cross-site requests to \(tool) are not allowed"
        }
        return hasForeignOrigin ? "Cross-origin requests to \(tool) are not allowed" : nil
    }
}
