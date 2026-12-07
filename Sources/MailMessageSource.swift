import CoreFoundation
import Foundation
import libxml2

enum MailMessageSource {
    static func body(from source: String) -> String {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return decodePart(normalized[...], depth: 0) ?? ""
    }

    private static func decodePart(_ part: Substring, depth: Int) -> String? {
        guard depth < 24, let separator = part.range(of: "\n\n") else { return nil }
        let headers = headers(in: part[..<separator.lowerBound])
        let body = part[separator.upperBound...]
        let content = Field(headers["content-type"] ?? "text/plain")
        let disposition = Field(headers["content-disposition"] ?? "")
        guard disposition.value != "attachment",
              disposition.parameters["filename"] == nil, content.parameters["name"] == nil else { return nil }

        if content.value.hasPrefix("multipart/") {
            guard let boundary = content.parameters["boundary"], !boundary.isEmpty else { return nil }
            var parts = subparts(in: body, boundary: boundary)
            if content.value == "multipart/alternative" {
                parts.reverse()
            }
            if content.value == "multipart/related", let start = content.parameters["start"] {
                if let root = parts.first(where: { candidate in
                    guard let end = candidate.range(of: "\n\n") else { return false }
                    return Self.headers(in: candidate[..<end.lowerBound])["content-id"] == start
                }) {
                    return decodePart(root, depth: depth + 1)
                }
            }
            return parts.lazy.compactMap { decodePart($0, depth: depth + 1) }.first
        }

        guard content.value == "text/plain" || content.value == "text/html",
              let decoded = text(body, transfer: headers["content-transfer-encoding"],
                                 charset: content.parameters["charset"]) else { return nil }
        let readable = content.value == "text/html"
            ? restoreJapaneseByteProjection(htmlText(decoded), charset: nil)
            : decoded
        let trimmed = readable.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private struct Field {
        let value: String
        var parameters: [String: String] = [:]

        init(_ field: String) {
            let pieces = field.split(separator: ";", omittingEmptySubsequences: false)
            value = pieces.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            for piece in pieces.dropFirst() {
                guard let equals = piece.firstIndex(of: "=") else { continue }
                let key = piece[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
                parameters[key] = piece[piece.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
    }

    private static func headers(in block: Substring) -> [String: String] {
        var fields: [String: String] = [:]
        var key: String?
        for line in block.split(separator: "\n") {
            if line.first == " " || line.first == "\t" {
                if let key { fields[key, default: ""] += " " + line.trimmingCharacters(in: .whitespaces) }
            } else if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].lowercased()
                key = name
                fields[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            } else {
                key = nil
            }
        }
        return fields
    }

    private static func subparts(in body: Substring, boundary: String) -> [Substring] {
        let marker = "--" + boundary
        var parts: [Substring] = []
        var start: String.Index?
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) where line.hasPrefix(marker) {
            let suffix = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            guard suffix.isEmpty || suffix == "--" else { continue }
            if let start { parts.append(body[start..<line.startIndex]) }
            if suffix == "--" { return parts }
            start = line.endIndex < body.endIndex ? body.index(after: line.endIndex) : nil
        }
        if let start { parts.append(body[start...]) }
        return parts
    }

    private static func text(_ body: Substring, transfer: String?, charset: String?) -> String? {
        let data: Data
        switch transfer?.lowercased() {
        case "base64":
            guard let decoded = Data(base64Encoded: String(body), options: .ignoreUnknownCharacters) else { return nil }
            data = decoded
        case "quoted-printable":
            data = decodeQuotedPrintable(body)
        default:
            return decodeUnencodedText(String(body), charset: charset)
        }

        return decodeBytes(data, charset: charset).map { restoreJapaneseByteProjection($0, charset: nil) }
    }

    private static func decodeUnencodedText(_ text: String, charset: String?) -> String {
        let escape = "\u{001b}"
        let hasEscape = text.contains(escape + "$B") || text.contains(escape + "$@")
        let declared = charset?.lowercased().hasPrefix("iso-2022-jp") == true
        let decoded = hasEscape || declared ? decodeISO2022JP(text, hasEscape: hasEscape) : text
        return restoreJapaneseByteProjection(decoded, charset: charset)
    }

    private static func restoreJapaneseByteProjection(_ text: String, charset: String?) -> String {
        // Apple Mail can project the original 8-bit bytes into Unicode as Latin-1.
        // Recover those bytes only when they decode cleanly to Japanese.
        let scalars = text.unicodeScalars
        let bytes = scalars.allSatisfy { $0.value <= 0xff }
            ? Data(scalars.map { UInt8($0.value) })
            : text.data(using: .windowsCP1252)
        guard let bytes, bytes.contains(where: { $0 >= 0x80 }),
              let decoded = decodeBytes(bytes, charset: charset, allowLossy: false),
              decoded.containsKanaOrKanji, decoded != text else { return text }
        mailTranslateLog.notice("Restored Japanese text from Mail's byte-projected source.")
        return decoded
    }

    private static func decodeBytes(_ data: Data, charset: String?, allowLossy: Bool = true) -> String? {
        let declared = charset.flatMap { name -> String? in
            let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard encoding != kCFStringEncodingInvalidId else { return nil }
            return String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
        }
        if let declared, declared.containsKanaOrKanji { return declared }
        let utf8 = String(data: data, encoding: .utf8)
        if let utf8, utf8.containsKanaOrKanji { return utf8 }
        return declared ?? utf8 ?? (allowLossy ? String(decoding: data, as: UTF8.self) : nil)
    }

    private static func decodeISO2022JP(_ text: String, hasEscape: Bool) -> String {
        let escape = "\u{001b}"
        if hasEscape, let decoded = String(data: Data(text.utf8), encoding: .iso2022JP) {
            mailTranslateLog.notice("Decoded ISO-2022-JP message text.")
            return decoded
        }

        // An Apple event text conversion can omit ESC bytes. Restore them only in balanced JIS runs.
        let pattern = #"\x{001B}?(\$[B@])((?:[!-~]{2}){1,499}?)\x{001B}?(\([BJ])"#
        guard let decoder = try? NSRegularExpression(pattern: pattern) else { return text }
        var decoded = text
        for match in decoder.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: decoded),
                  let leading = Range(match.range(at: 1), in: decoded),
                  let payload = Range(match.range(at: 2), in: decoded),
                  let trailing = Range(match.range(at: 3), in: decoded) else { continue }
            let jis = escape + decoded[leading] + decoded[payload] + escape + decoded[trailing]
            if let run = String(data: Data(jis.utf8), encoding: .iso2022JP) {
                decoded.replaceSubrange(range, with: run)
            }
        }
        if decoded != text { mailTranslateLog.notice("Recovered ISO-2022-JP message text.") }
        return decoded
    }

    private static func decodeQuotedPrintable(_ text: Substring) -> Data {
        let bytes = Array(text.utf8)
        var result = Data()
        var offset = 0
        while offset < bytes.count {
            if bytes[offset] == 61, offset + 1 < bytes.count {
                if bytes[offset + 1] == 10 {
                    offset += 2
                    continue
                }
                if offset + 2 < bytes.count,
                   let high = hex(bytes[offset + 1]), let low = hex(bytes[offset + 2]) {
                    result.append(high * 16 + low)
                    offset += 3
                    continue
                }
            }
            result.append(bytes[offset])
            offset += 1
        }
        return result
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
    }

    private static let omittedTags: Set<String> = [
        "head", "script", "style", "template", "svg", "iframe", "object", "noscript"
    ]
    private static let blockTags: Set<String> = [
        "article", "blockquote", "div", "footer", "h1", "h2", "h3", "h4", "h5", "h6",
        "header", "hr", "li", "ol", "p", "pre", "section", "table", "tr", "ul"
    ]

    private static func htmlText(_ html: String) -> String {
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue
            | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_NODEFDTD.rawValue
        guard let length = Int32(exactly: html.utf8.count),
              let document = html.withCString({ htmlReadMemory($0, length, nil, "UTF-8", Int32(options)) }) else { return "" }
        defer { xmlFreeDoc(document) }

        var text = ""
        appendText(xmlDocGetRootElement(document), to: &text)
        return text.replacingOccurrences(of: #"\n[\t \x{00A0}]+"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    private static func appendText(_ first: xmlNodePtr?, to text: inout String) {
        var node = first
        while let current = node {
            node = current.pointee.next
            if current.pointee.type == XML_TEXT_NODE, let content = current.pointee.content {
                var followsWhitespace = text.last?.isWhitespace ?? true
                for character in String(cString: content) {
                    if character.isWhitespace {
                        if !followsWhitespace { text.append(" ") }
                        followsWhitespace = true
                    } else {
                        text.append(character)
                        followsWhitespace = false
                    }
                }
            } else if current.pointee.type == XML_ELEMENT_NODE, let name = current.pointee.name {
                let tag = String(cString: name)
                if omittedTags.contains(tag) { continue }
                if (tag == "br" || blockTags.contains(tag)) && !text.hasSuffix("\n") { text += "\n" }
                appendText(current.pointee.children, to: &text)
                if blockTags.contains(tag) && !text.hasSuffix("\n") { text += "\n" }
                if tag == "td" || tag == "th" { text += "  " }
            }
        }
    }
}
