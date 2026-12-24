import Foundation

/// Wrapper marking explicitly trusted HTML (rendered via `html={...}` with `data-pe-html`).
public struct RawHtml: Sendable, Equatable {
    public let html: String
    public init(_ html: String) { self.html = html }
}

/// Server-rendered virtual node tree produced by Swift `.lyns` components.
public indirect enum LynNode: Sendable {
    case empty
    case text(String)
    case raw(String)
    case fragment([LynNode])
    case element(tag: String, attrs: [(String, LynAttrValue)], children: [LynNode])

    public func renderHtml(selectValues: Set<String>? = nil) -> String {
        switch self {
        case .empty:
            return ""
        case .text(let s):
            return Html.escape(s)
        case .raw(let s):
            return s
        case .fragment(let kids):
            return kids.map { $0.renderHtml(selectValues: selectValues) }.joined()
        case .element(let tag, let rawAttrs, let children):
            // Check permission attribute (SSR guard, never emitted to HTML)
            for (k, v) in rawAttrs where k.lowercased() == "permission" {
                let permKey = v.stringRepresentation
                if !permKey.isEmpty && !Permissions.allowed(permKey) {
                    return ""
                }
            }
            let lowerTag = tag.lowercased()
            var attrOut = ""
            var textareaValue: String?
            var childSelectValues: Set<String>? = selectValues
            var rawInnerHtml: String?

            for (rawName, val) in rawAttrs {
                let name = Html.normalizeAttrName(rawName)
                let lowerName = name.lowercased()
                if lowerName == "key" || lowerName == "permission" { continue }
                if Html.isEventAttr(name) { continue }
                if lowerName == "html" {
                    rawInnerHtml = val.stringRepresentation
                    attrOut += " data-pe-html"
                    continue
                }
                if lowerTag == "textarea" && lowerName == "value" {
                    switch val {
                    case .bool(let b), .value(.bool(let b)): textareaValue = b ? "1" : "" // (as the browser writes it)
                    default: textareaValue = val.stringRepresentation
                    }
                    continue
                }
                if lowerTag == "select" && lowerName == "value" {
                    switch val {
                    case .string(let s): childSelectValues = [s]
                    case .value(let lv):
                        if let arr = lv.arrayValue {
                            childSelectValues = Set(arr.map(\.coercedString))
                        } else if !lv.isNull {
                            childSelectValues = [lv.coercedString]
                        }
                    default: break
                    }
                    continue
                }
                if let rendered = Html.renderAttr(name: name, value: val) {
                    attrOut += " \(rendered)"
                }
            }

            // Mark matching <option> selected when inside <select value={...}>
            if lowerTag == "option", let wanted = selectValues {
                var optVal: String?
                for (k, v) in rawAttrs where k.lowercased() == "value" {
                    optVal = v.stringRepresentation
                }
                if optVal == nil {
                    optVal = children.map { $0.renderHtml() }.joined()
                }
                if let ov = optVal, wanted.contains(ov), !rawAttrs.contains(where: { $0.0.lowercased() == "selected" }) {
                    attrOut += " selected"
                }
            }

            if Html.voidElements.contains(lowerTag) {
                return "<\(tag)\(attrOut)>"
            }
            let inner: String
            if let rawInner = rawInnerHtml {
                inner = rawInner
            } else if let tv = textareaValue {
                // (browsers leave out the first line break after <textarea>)
                inner = (tv.unicodeScalars.first.map { $0 == "\n" || $0 == "\r" } ?? false ? "\n" : "") + Html.escape(tv)
            } else if lowerTag == "style" {
                inner = children.map { $0.renderRawText() }.joined()
                    .replacingOccurrences(of: "</style", with: "<\\/style", options: [.caseInsensitive, .literal])
            } else if lowerTag == "script" {
                inner = children.map { $0.renderRawText() }.joined()
                    .replacingOccurrences(of: "</script", with: "<\\/script", options: [.caseInsensitive, .literal])
            } else {
                inner = children.map { $0.renderHtml(selectValues: childSelectValues) }.joined()
            }
            return "<\(tag)\(attrOut)>\(inner)</\(tag)>"
        }
    }

    private func renderRawText() -> String {
        switch self {
        case .empty: return ""
        case .text(let s), .raw(let s): return s
        case .fragment(let kids): return kids.map { $0.renderRawText() }.joined()
        case .element: return renderHtml()
        }
    }
}

public enum LynAttrValue: Sendable, Equatable {
    case bool(Bool)
    case string(String)
    case value(LynValue)

    public var stringRepresentation: String {
        switch self {
        case .bool(let b): return b ? "true" : "false"
        case .string(let s): return s
        case .value(let v): return v.coercedString
        }
    }
}

/// HTML escaping, attribute formatting, and URL sanitization (H-25, identical to `runtime/lyn.js`).
public enum Html {
    public static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr"
    ]

    public static let booleanAttrs: Set<String> = [
        "disabled", "checked", "selected", "readonly", "required",
        "multiple", "hidden", "open", "autofocus", "novalidate"
    ]

    public static let stringBooleanAttrs: Set<String> = [
        "draggable", "spellcheck", "contenteditable"
    ]

    public static let urlAttrs: Set<String> = [
        "href", "xlink:href", "src", "action", "formaction", "poster", "cite", "srcset", "data"
    ]

    public static let imageUrlAttrs: Set<String> = [
        "src", "poster", "srcset"
    ]

    public static let allowedUrlSchemes: Set<String> = [
        "http", "https", "mailto", "tel", "sms", "blob"
    ]

    /// Text as it can stand in HTML, also in an attribute's quotes. By bytes, not by Swift's characters: a quote with a
    /// combining mark behind it is one Character that isn't `"`, and a browser reads a quote.
    public static func escape(_ s: String) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(s.utf8.count)
        for b in s.utf8 {
            switch b {
            case UInt8(ascii: "&"): out += "&amp;".utf8
            case UInt8(ascii: "<"): out += "&lt;".utf8
            case UInt8(ascii: ">"): out += "&gt;".utf8
            case UInt8(ascii: "\""): out += "&quot;".utf8
            case UInt8(ascii: "'"): out += "&#039;".utf8
            default: out.append(b)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// A text in which to look for signs such as / : . and \. A sign with a mark behind it (U+0301, U+FE0F) is one of Swift's
    /// characters and isn't that sign, while browsers and file systems see the sign. Here all that isn't ASCII is U+FFFD, which
    /// joins nothing.
    static func signs(_ s: String) -> String {
        s.utf8.allSatisfy { $0 < 0x80 } ? s : String(String.UnicodeScalarView(s.unicodeScalars.map { $0.isASCII ? $0 : "\u{FFFD}" }))
    }

    public static func normalizeAttrName(_ name: String) -> String {
        switch name {
        case "className": return "class"
        case "htmlFor": return "for"
        default: return name
        }
    }

    public static func isEventAttr(_ name: String) -> Bool {
        guard name.count >= 3, name.hasPrefix("on") else { return false }
        let third = name[name.index(name.startIndex, offsetBy: 2)]
        return third >= "A" && third <= "Z"
    }

    /// URL attribute sanitization (H-25): exact parity with `phpeir` `Html::safeUrl` & `runtime/lyn.js`.
    public static func safeUrl(_ rawUrl: String, attr: String = "href") -> String {
        let lowerAttr = attr.lowercased()
        if lowerAttr == "srcset" {
            let candidates = signs(rawUrl).split(separator: ",", omittingEmptySubsequences: true)
            for candidate in candidates {
                let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let urlToken = String(trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).first ?? "")
                if !isSafeSingleUrl(urlToken, allowDataImage: true) {
                    return "about:blank"
                }
            }
            return rawUrl
        }
        let allowDataImage = imageUrlAttrs.contains(lowerAttr)
        return isSafeSingleUrl(rawUrl, allowDataImage: allowDataImage) ? rawUrl : "about:blank"
    }

    public static func isSafeSingleUrl(_ rawUrl: String, allowDataImage: Bool) -> Bool {
        // Strip leading bytes <= 0x20 and remove \t, \n, \r anywhere
        var cleanedScalars: [UnicodeScalar] = []
        var skippingLeading = true
        for scalar in signs(rawUrl).unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || v == 0x0D { continue }
            if skippingLeading && v <= 0x20 { continue }
            skippingLeading = false
            cleanedScalars.append(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(cleanedScalars))
        if cleaned.isEmpty { return true }

        // Match scheme: ^[A-Za-z][A-Za-z0-9+.-]*:
        let lower = cleaned.lowercased()
        if let colonIdx = lower.firstIndex(of: ":") {
            let prefix = lower[..<colonIdx]
            if let first = prefix.first, first >= "a" && first <= "z",
               prefix.allSatisfy({ ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "+" || $0 == "." || $0 == "-" }) {
                let scheme = String(prefix)
                if allowedUrlSchemes.contains(scheme) { return true }
                if scheme == "data" && allowDataImage && lower.hasPrefix("data:image/") && !lower.hasPrefix("data:image/svg") {
                    return true
                }
                return false
            }
        }
        return true
    }

    /// Renders a single HTML attribute safely, enforcing H-25 URL checks and `style`/`class` formatting.
    public static func renderAttr(name: String, value: LynAttrValue) -> String? {
        let lower = name.lowercased()
        // Reject invalid attribute names or inline event injection (H-25)
        if lower.hasPrefix("on") || lower == "srcdoc" { return nil }
        if name.unicodeScalars.contains(where: { $0.value <= 0x20 || $0 == "\"" || $0 == "'" || $0 == ">" || $0 == "/" || $0 == "=" }) {
            return nil
        }

        if stringBooleanAttrs.contains(lower) || lower.hasPrefix("aria-") {
            switch value {
            case .bool(let b):
                return "\(name)=\"\(b ? "true" : "false")\""
            case .value(.bool(let b)):
                return "\(name)=\"\(b ? "true" : "false")\""
            case .value(.null):
                return nil
            default:
                return "\(name)=\"\(escape(value.stringRepresentation))\""
            }
        }

        if booleanAttrs.contains(lower) {
            switch value {
            case .bool(let b): return b ? name : nil
            case .value(let v): return v.isTruthy ? name : nil
            case .string(let s): return s.isEmpty ? nil : name
            }
        }

        // Array / dictionary values for `style` and `class`
        if case .value(let lv) = value {
            if lv.isNull { return nil }
            if case .bool(let b) = lv {
                return b ? name : nil
            }
            if lower == "style", case .object(let map) = lv {
                var cssParts: [String] = []
                for (k, v) in map {
                    if v.isNull || v == false { continue }
                    cssParts.append("\(escapeCss(k)):\(escapeCss(v.coercedString));")
                }
                if cssParts.isEmpty { return nil }
                return "style=\"\(escape(cssParts.joined()))\""
            }
            if case .array(let arr) = lv {
                let joined = arr.compactMap { $0.isTruthy ? $0.coercedString : nil }.joined(separator: " ")
                if joined.isEmpty { return nil }
                return "\(name)=\"\(escape(joined))\""
            }
            if case .object(let map) = lv {
                let joined = map.compactMap { $0.1.isTruthy ? $0.0 : nil }.joined(separator: " ")
                if joined.isEmpty { return nil }
                return "\(name)=\"\(escape(joined))\""
            }
        }

        var strVal = value.stringRepresentation
        if urlAttrs.contains(lower) {
            strVal = safeUrl(strVal, attr: lower)
        }
        return "\(name)=\"\(escape(strVal))\""
    }

    /// Puts a backslash before ; { } and before a backslash that ends the text (it would escape the ; after it). Escapes that
    /// are in it already (\201C, \;) stay as they are.
    private static func escapeCss(_ s: String) -> String {
        var out = String.UnicodeScalarView(), isEscape = false // (by code points, as in escape)
        for ch in s.unicodeScalars {
            if isEscape { isEscape = false } else if ch == "\\" { isEscape = true } else if ch == ";" || ch == "{" || ch == "}" { out.append("\\") }
            out.append(ch)
        }
        if isEscape { out.append("\\") }
        return String(out)
    }

    /// Escapes inline JS for safe inclusion inside `<script>...</script>` (H-27).
    public static func safeInlineScript(_ js: String) -> String {
        js.replacingOccurrences(of: "</script", with: "<\\/script", options: [.caseInsensitive, .literal])
            .replacingOccurrences(of: "<!--", with: "<\\!--", options: .literal)
    }
}
