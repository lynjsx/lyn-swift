import Foundation

/// Uploaded file from multipart/form-data with server-side magic-byte MIME sniffing,
/// sanitized filenames, and safe storage extension mapping (H-29).
public struct UploadedFile: Sendable, Equatable {
    public let fieldName: String
    public let name: String
    public let clientMime: String
    public let sniffedMime: String
    public let data: Data
    public var size: Int { data.count }

    public static let dangerousExtensions: Set<String> = [
        "php", "php3", "php4", "php5", "php7", "php8", "phtml", "pht", "phar",
        "html", "htm", "xhtml", "shtml", "svg", "svgz", "js", "mjs", "cjs",
        "jsx", "ts", "tsx", "exe", "dll", "bat", "cmd", "sh", "bash", "zsh",
        "ps1", "cgi", "pl", "py", "rb", "jsp", "asp", "aspx", "htaccess", "htpasswd"
    ]

    public static let mimeToExtension: [String: String] = [
        "image/png": "png",
        "image/jpeg": "jpg",
        "image/gif": "gif",
        "image/webp": "webp",
        "image/bmp": "bmp",
        "application/pdf": "pdf",
        "text/plain": "txt",
        "text/csv": "csv",
        "application/json": "json",
        "application/zip": "zip",
        "application/gzip": "gz",
        "audio/mpeg": "mp3",
        "video/mp4": "mp4",
        "application/octet-stream": "bin"
    ]

    public init(fieldName: String = "file", originalName: String, clientMime: String = "application/octet-stream", data: Data) {
        self.fieldName = fieldName
        self.name = Self.safeName(originalName)
        self.clientMime = clientMime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.data = data
        self.sniffedMime = Self.sniffMime(data, fallbackName: self.name)
    }

    /// Sanitizes client filenames: strips directories (`/` and `\`), control chars, leading dots/spaces,
    /// caps at 200 UTF-8 bytes, defaults to `upload.bin` (H-29).
    public static func safeName(_ raw: String) -> String {
        // (by code points: a slash with a combining mark behind it is one of Swift's characters and no slash, but one to the file system)
        var name = raw.unicodeScalars[...]
        if let slash = name.lastIndex(where: { $0 == "/" || $0 == "\\" }) { name = name[name.index(after: slash)...] }
        // Strip control characters (0x00..0x1F, 0x7F), then leading dots and spaces
        var s = String(String.UnicodeScalarView(name.filter { $0.value >= 0x20 && $0.value != 0x7F }.drop { $0 == "." || $0 == " " }))
        s = s.trimmingCharacters(in: .whitespaces)
        // Truncate safely to 200 UTF-8 bytes
        if s.utf8.count > 200 {
            var trimmed = ""
            for ch in s {
                if trimmed.utf8.count + String(ch).utf8.count > 200 { break }
                trimmed.append(ch)
            }
            s = trimmed
        }
        return s.isEmpty ? "upload.bin" : s
    }

    /// Server-side magic-byte MIME detection (never trusts client Content-Type header alone, H-29).
    public static func sniffMime(_ data: Data, fallbackName: String = "") -> String {
        let b = [UInt8](data.prefix(64))
        if b.count >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 &&
           b[4] == 0x0D && b[5] == 0x0A && b[6] == 0x1A && b[7] == 0x0A {
            return "image/png"
        }
        if b.count >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF {
            return "image/jpeg"
        }
        if b.count >= 6 && (Array(b[0..<6]) == Array("GIF87a".utf8) || Array(b[0..<6]) == Array("GIF89a".utf8)) {
            return "image/gif"
        }
        if b.count >= 12 && Array(b[0..<4]) == Array("RIFF".utf8) && Array(b[8..<12]) == Array("WEBP".utf8) {
            return "image/webp"
        }
        if b.count >= 2 && b[0] == 0x42 && b[1] == 0x4D {
            return "image/bmp"
        }
        if b.count >= 4 && Array(b[0..<4]) == Array("%PDF".utf8) {
            return "application/pdf"
        }
        if b.count >= 4 && b[0] == 0x50 && b[1] == 0x4B && (b[2] == 0x03 || b[2] == 0x05 || b[2] == 0x07) {
            return "application/zip"
        }
        if b.count >= 2 && b[0] == 0x1F && b[1] == 0x8B {
            return "application/gzip"
        }
        if b.count >= 8 && Array(b[4..<8]) == Array("ftyp".utf8) {
            return "video/mp4"
        }
        if b.count >= 3 && (Array(b[0..<3]) == Array("ID3".utf8) || (b[0] == 0xFF && (b[1] & 0xE0) == 0xE0)) {
            return "audio/mpeg"
        }
        // Check UTF-8 text formats (SVG, HTML, JSON, CSV, plain text)
        if !b.contains(0x00), let text = String(data: data.prefix(2048), encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.hasPrefix("<svg") || (trimmed.hasPrefix("<?xml") && trimmed.contains("<svg")) {
                return "image/svg+xml"
            }
            if trimmed.hasPrefix("<!doctype html") || trimmed.hasPrefix("<html") || trimmed.hasPrefix("<script") {
                return "text/html"
            }
            if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")), (try? LynValue.parseJSON(data)) != nil {
                return "application/json"
            }
            if fallbackName.lowercased().hasSuffix(".csv") {
                return "text/csv"
            }
            return "text/plain"
        }
        return "application/octet-stream"
    }

    /// Safe stored extension derived strictly from sniffed MIME (never trusts client name or dangerous types, H-29).
    public func safeExtension() -> String {
        if let mapped = Self.mimeToExtension[sniffedMime], !Self.dangerousExtensions.contains(mapped) {
            return mapped
        }
        return "bin"
    }

    public func sha256Hex() -> String {
        LynCrypto.sha256Hex(data)
    }

    /// Validates upload size, MIME allowlist (`image/*` explicitly excludes `image/svg+xml`), and extension allowlist.
    /// Throws HTTP 422 `RpcError` matching `ValidationError`.
    public func validate(
        maxBytes: Int = 10_485_760,
        allowedMimes: [String] = [],
        allowedExtensions: [String] = [],
        field: String = "file"
    ) throws {
        var errors: [String] = []
        if size > maxBytes {
            errors.append("File exceeds maximum allowed size of \(maxBytes) bytes.")
        }
        if !allowedMimes.isEmpty {
            let ok = allowedMimes.contains { rule in
                let r = rule.lowercased().trimmingCharacters(in: .whitespaces)
                if r == sniffedMime { return true }
                if r == "image/*" {
                    // H-29: image/* explicitly excludes image/svg+xml (XSS vector)
                    return sniffedMime.hasPrefix("image/") && sniffedMime != "image/svg+xml"
                }
                if r.hasSuffix("/*") {
                    let prefix = String(r.dropLast())
                    return sniffedMime.hasPrefix(prefix)
                }
                return false
            }
            if !ok {
                errors.append("File type '\(sniffedMime)' is not allowed.")
            }
        }
        if !allowedExtensions.isEmpty {
            let ext = safeExtension().lowercased()
            let allowed = Set(allowedExtensions.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
            if !allowed.contains(ext) {
                errors.append("File extension '.\(ext)' is not allowed.")
            }
        }
        if !errors.isEmpty {
            let map: [String: LynValue] = [field: .array(errors.map { .string($0) })]
            throw RpcError(errors[0], status: 422, data: ["errors": .object(map)])
        }
    }

    /// Generates a random non-guessable filename with the sniffed safe extension.
    public func safeStoredName(prefix: String = "") -> String {
        let cleanPrefix = prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let filename = "\(LynCrypto.randomHex(12)).\(safeExtension())"
        return cleanPrefix.isEmpty ? filename : "\(cleanPrefix)/\(filename)"
    }
}
