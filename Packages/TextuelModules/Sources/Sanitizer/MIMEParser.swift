import Foundation
import TextuelKit

/// En-tête MIME décodé.
public struct MIMEHeader: Sendable, Hashable {
    public var name: String
    public var value: String
}

/// Type de contenu avec paramètres.
public struct ContentType: Sendable, Hashable {
    public var type: String       // ex. "text"
    public var subtype: String    // ex. "plain"
    public var parameters: [String: String]

    public var mimeType: String { "\(type)/\(subtype)" }
    public var charset: String? { parameters["charset"] }
    public var boundary: String? { parameters["boundary"] }

    public static let defaultPlain = ContentType(type: "text", subtype: "plain", parameters: ["charset": "us-ascii"])

    public static func parse(_ raw: String?) -> ContentType {
        guard let raw, !raw.isEmpty else { return .defaultPlain }
        let (main, params) = HeaderParameters.split(raw)
        let pieces = main.lowercased().split(separator: "/", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard pieces.count == 2, !pieces[0].isEmpty, !pieces[1].isEmpty else {
            // RFC 2045 : type invalide → text/plain par défaut.
            return .defaultPlain
        }
        return ContentType(type: pieces[0], subtype: pieces[1], parameters: params)
    }
}

/// Analyse des paramètres d'en-tête (`; nom=valeur`), avec RFC 2231 simplifiée.
enum HeaderParameters {
    static func split(_ raw: String) -> (String, [String: String]) {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in raw {
            if escaped { current.append(ch); escaped = false; continue }
            if ch == "\\" && inQuotes { escaped = true; continue }
            if ch == "\"" { inQuotes.toggle(); continue }
            if ch == ";" && !inQuotes { parts.append(current); current = ""; continue }
            current.append(ch)
        }
        parts.append(current)
        let main = parts.first?.trimmingCharacters(in: .whitespaces) ?? ""
        var params: [String: String] = [:]
        var continuations: [String: [(Int, String, Bool)]] = [:]
        for p in parts.dropFirst() {
            guard let eq = p.firstIndex(of: "=") else { continue }
            var name = p[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = p[p.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            // RFC 2231 : name*0*=, name*1= ; name*=charset''valeur
            var extended = false
            if name.hasSuffix("*") { extended = true; name.removeLast() }
            if let star = name.firstIndex(of: "*"), let idx = Int(name[name.index(after: star)...]) {
                let base = String(name[..<star])
                continuations[base, default: []].append((idx, value, extended))
                continue
            }
            params[name] = extended ? decode2231(value, first: true) : value
        }
        for (base, segs) in continuations {
            let sorted = segs.sorted { $0.0 < $1.0 }
            var joined = ""
            var charsetPrefixHandled = false
            for (i, seg) in sorted.enumerated() {
                if seg.2 {
                    joined += decode2231(seg.1, first: i == 0 && !charsetPrefixHandled)
                    charsetPrefixHandled = true
                } else {
                    joined += seg.1
                }
            }
            params[base] = joined
        }
        return (main, params)
    }

    static func decode2231(_ value: String, first: Bool) -> String {
        var v = value
        var encoding: String.Encoding = .utf8
        if first {
            let comps = v.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
            if comps.count == 3 {
                encoding = Charset.encoding(for: String(comps[0])) ?? .utf8
                v = String(comps[2])
            }
        }
        guard let bytes = percentDecode(v) else { return v }
        return String(data: bytes, encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)
    }

    static func percentDecode(_ s: String) -> Data? {
        var out = Data()
        var it = Array(s.utf8)[...]
        while let b = it.popFirst() {
            if b == UInt8(ascii: "%"), it.count >= 2,
               let v = UInt8(String(decoding: it.prefix(2), as: UTF8.self), radix: 16) {
                out.append(v); it = it.dropFirst(2)
            } else {
                out.append(b)
            }
        }
        return out
    }
}

/// Partie MIME analysée.
public struct MIMEPart: Sendable {
    public var headers: [MIMEHeader]
    public var contentType: ContentType
    /// Corps encore encodé (transfer-encoding non appliqué) pour une feuille ; vide pour un multipart.
    public var rawBody: Data
    public var children: [MIMEPart]
    public var depth: Int

    public func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public func headers(named name: String) -> [String] {
        headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }

    public var isMultipart: Bool { contentType.type == "multipart" }

    public var transferEncoding: String {
        (header("Content-Transfer-Encoding") ?? "7bit").trimmingCharacters(in: .whitespaces).lowercased()
    }

    public var dispositionType: String? {
        header("Content-Disposition").map { HeaderParameters.split($0).0.lowercased() }
    }

    public var filename: String? {
        if let d = header("Content-Disposition"), let f = HeaderParameters.split(d).1["filename"] {
            return EncodedWords.decode(f)
        }
        if let n = contentType.parameters["name"] { return EncodedWords.decode(n) }
        return nil
    }

    /// Corps décodé (base64 / quoted-printable).
    public var decodedBody: Data {
        switch transferEncoding {
        case "base64": return TransferDecoding.base64(rawBody)
        case "quoted-printable": return TransferDecoding.quotedPrintable(rawBody)
        default: return rawBody
        }
    }

    /// Texte décodé selon le charset déclaré, sans jamais échouer.
    public var decodedText: String {
        Charset.decode(decodedBody, charset: contentType.charset)
    }
}

/// Limites anti-injection MIME / anti-déni de service.
public struct MIMELimits: Sendable {
    public var maxDepth = 16
    public var maxParts = 512
    public var maxHeaderBytes = 256 * 1024
    public var maxHeaders = 1000
    public init() {}
}

public enum MIMEParser {
    /// Analyse un message RFC 5322. Ne lève jamais : un message malformé est traité au mieux,
    /// avec des avertissements.
    public static func parse(_ data: Data, limits: MIMELimits = MIMELimits()) -> (MIMEPart, [String]) {
        var warnings: [String] = []
        var partCount = 0
        let part = parsePart(data[...], depth: 0, limits: limits, partCount: &partCount, warnings: &warnings, defaultType: .defaultPlain)
        return (part, warnings)
    }

    static func parsePart(_ data: Data.SubSequence, depth: Int, limits: MIMELimits, partCount: inout Int,
                          warnings: inout [String], defaultType: ContentType) -> MIMEPart {
        partCount += 1
        let (headerData, body) = splitHeaderBody(data)
        var headers = parseHeaders(headerData, limits: limits, warnings: &warnings)
        if headers.count > limits.maxHeaders {
            headers = Array(headers.prefix(limits.maxHeaders))
            warnings.append("Nombre d’en-têtes excessif : tronqué")
        }
        let ctRaw = headers.first { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }?.value
        let ct = ctRaw == nil ? defaultType : ContentType.parse(ctRaw)
        var part = MIMEPart(headers: headers, contentType: ct, rawBody: Data(body), children: [], depth: depth)

        guard ct.type == "multipart" else { return part }
        guard depth < limits.maxDepth else {
            warnings.append("Imbrication MIME excessive : partie ignorée")
            part.rawBody = Data()
            part.contentType = ContentType(type: "application", subtype: "octet-stream", parameters: [:])
            return part
        }
        guard let boundary = ct.boundary, !boundary.isEmpty, boundary.utf8.count <= 200 else {
            warnings.append("Multipart sans délimiteur valide : traité comme texte")
            part.contentType = .defaultPlain
            return part
        }
        let childDefault: ContentType = ct.subtype == "digest"
            ? ContentType(type: "message", subtype: "rfc822", parameters: [:]) : .defaultPlain
        for chunk in splitMultipart(body, boundary: boundary, warnings: &warnings) {
            if partCount >= limits.maxParts {
                warnings.append("Nombre de parties MIME excessif : parties ignorées")
                break
            }
            part.children.append(parsePart(chunk, depth: depth + 1, limits: limits, partCount: &partCount,
                                           warnings: &warnings, defaultType: childDefault))
        }
        part.rawBody = Data()
        return part
    }

    /// Sépare en-têtes et corps à la première ligne vide (CRLF CRLF ou LF LF).
    static func splitHeaderBody(_ data: Data.SubSequence) -> (Data.SubSequence, Data.SubSequence) {
        let bytes = data
        var i = bytes.startIndex
        // Corps sans en-têtes : commence par une ligne vide.
        if bytes.starts(with: [13, 10]) { return (bytes[i..<i], bytes[(i + 2)...]) }
        if bytes.starts(with: [10]) { return (bytes[i..<i], bytes[(i + 1)...]) }
        while i < bytes.endIndex {
            if bytes[i] == 10 {
                let next = bytes.index(after: i)
                if next < bytes.endIndex && bytes[next] == 10 { return (bytes[..<i], bytes[(next + 1)...]) }
                if next + 1 < bytes.endIndex && bytes[next] == 13 && bytes[next + 1] == 10 {
                    return (bytes[..<i], bytes[(next + 2)...])
                }
            }
            i = bytes.index(after: i)
        }
        return (bytes, bytes[bytes.endIndex...])
    }

    static func parseHeaders(_ data: Data.SubSequence, limits: MIMELimits, warnings: inout [String]) -> [MIMEHeader] {
        var slice = data
        if slice.count > limits.maxHeaderBytes {
            slice = slice.prefix(limits.maxHeaderBytes)
            warnings.append("En-têtes trop volumineux : tronqués")
        }
        // Les en-têtes sont normalement ASCII ; UTF-8 toléré (RFC 6532), sinon Latin-1.
        let text = String(data: Data(slice), encoding: .utf8) ?? String(data: Data(slice), encoding: .isoLatin1) ?? ""
        var headers: [MIMEHeader] = []
        var currentName: String?
        var currentValue = ""
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            var line = String(rawLine)
            if line.hasSuffix("\r") { line.removeLast() }
            if let first = line.first, first == " " || first == "\t" {
                // Repli (folding)
                if currentName != nil { currentValue += " " + line.trimmingCharacters(in: .whitespaces) }
                continue
            }
            if let name = currentName {
                headers.append(MIMEHeader(name: name, value: currentValue.trimmingCharacters(in: .whitespaces)))
            }
            currentName = nil
            currentValue = ""
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            // Nom d'en-tête : caractères imprimables sans espace.
            guard !name.isEmpty, name.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }) else { continue }
            currentName = name
            currentValue = String(line[line.index(after: colon)...])
        }
        if let name = currentName {
            headers.append(MIMEHeader(name: name, value: currentValue.trimmingCharacters(in: .whitespaces)))
        }
        return headers
    }

    static func splitMultipart(_ body: Data.SubSequence, boundary: String, warnings: inout [String]) -> [Data.SubSequence] {
        let delimiter = Array(("--" + boundary).utf8)
        var parts: [Data.SubSequence] = []
        var lineStart = body.startIndex
        var currentStart: Data.Index?
        var closed = false
        let bytes = body
        var i = body.startIndex
        while i <= bytes.endIndex {
            let atEnd = i == bytes.endIndex
            if atEnd || bytes[i] == 10 {
                // Ligne [lineStart, i)
                var lineEnd = i
                if lineEnd > lineStart && bytes[lineEnd - 1] == 13 { lineEnd -= 1 }
                let line = bytes[lineStart..<lineEnd]
                if line.starts(with: delimiter) {
                    let rest = line.dropFirst(delimiter.count)
                    let isClose = rest.starts(with: [45, 45]) // "--"
                    let restTrim = (isClose ? rest.dropFirst(2) : rest).allSatisfy { $0 == 32 || $0 == 9 }
                    if restTrim {
                        if let start = currentStart {
                            // La CRLF précédant le délimiteur appartient au délimiteur.
                            var end = lineStart
                            if end > start && bytes[end - 1] == 10 { end -= 1 }
                            if end > start && bytes[end - 1] == 13 { end -= 1 }
                            parts.append(bytes[start..<max(start, end)])
                        }
                        if isClose { closed = true; break }
                        currentStart = atEnd ? bytes.endIndex : bytes.index(after: i)
                    }
                }
                if atEnd { break }
                lineStart = bytes.index(after: i)
            }
            i = bytes.index(after: i)
        }
        if !closed {
            if let start = currentStart, start < bytes.endIndex { parts.append(bytes[start...]) }
            warnings.append("Multipart non terminé (délimiteur de fin absent)")
        }
        return parts
    }
}

// MARK: - Décodages de transfert

public enum TransferDecoding {
    public static func base64(_ data: Data) -> Data {
        // Ignore tout caractère hors alphabet (espaces, retours, bruit).
        let filtered = data.filter { b in
            (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 43 || b == 47
        }
        var s = Data(filtered)
        let rem = s.count % 4
        if rem == 1 { s.removeLast() } else if rem > 0 { s.append(contentsOf: Array(repeating: 61, count: 4 - rem)) }
        return Data(base64Encoded: s) ?? Data()
    }

    public static func quotedPrintable(_ data: Data) -> Data {
        var out = Data()
        out.reserveCapacity(data.count)
        let b = Array(data)
        var i = 0
        func hex(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        while i < b.count {
            let c = b[i]
            if c == 61 { // '='
                if i + 1 < b.count && b[i + 1] == 10 { i += 2; continue }
                if i + 2 < b.count && b[i + 1] == 13 && b[i + 2] == 10 { i += 3; continue }
                if i + 2 < b.count, let h = hex(b[i + 1]), let l = hex(b[i + 2]) {
                    out.append(h << 4 | l); i += 3; continue
                }
                // Fin de ligne avec espaces après '=' : soft break toléré
                var j = i + 1
                while j < b.count && (b[j] == 32 || b[j] == 9) { j += 1 }
                if j < b.count && (b[j] == 10 || b[j] == 13) {
                    i = j + (b[j] == 13 && j + 1 < b.count && b[j + 1] == 10 ? 2 : 1)
                    continue
                }
                out.append(c); i += 1
            } else {
                out.append(c); i += 1
            }
        }
        return out
    }
}

// MARK: - Jeux de caractères

public enum Charset {
    public static func encoding(for name: String?) -> String.Encoding? {
        guard let name = name?.trimmingCharacters(in: .whitespaces).lowercased(), !name.isEmpty else { return nil }
        switch name {
        case "utf-8", "utf8": return .utf8
        case "us-ascii", "ascii": return .ascii
        case "iso-8859-1", "latin1", "iso8859-1": return .isoLatin1
        case "windows-1252", "cp1252": return .windowsCP1252
        default:
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard cf != kCFStringEncodingInvalidId else { return nil }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        }
    }

    /// Décode toujours : charset déclaré, puis UTF-8, puis Windows-1252 (sans perte de structure).
    public static func decode(_ data: Data, charset: String?) -> String {
        if let enc = encoding(for: charset) {
            // us-ascii déclaré mais octets 8 bits : on tente UTF-8 d'abord.
            if enc == .ascii, let s = String(data: data, encoding: .utf8) { return s }
            if let s = String(data: data, encoding: enc) { return s }
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Mots encodés RFC 2047

public enum EncodedWords {
    private static let regex = try! NSRegularExpression(pattern: #"=\?([^?\s]+)\?([BbQq])\?([^?\s]*)\?="#)

    public static func decode(_ input: String) -> String {
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var out = ""
        var last = 0
        var previousWasEncoded = false
        for m in matches {
            let between = ns.substring(with: NSRange(location: last, length: m.range.location - last))
            // Les espaces entre deux mots encodés adjacents sont ignorés (RFC 2047 §6.2).
            if !(previousWasEncoded && between.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                out += between
            }
            let charset = ns.substring(with: m.range(at: 1)).split(separator: "*").first.map(String.init)
            let enc = ns.substring(with: m.range(at: 2)).uppercased()
            let text = ns.substring(with: m.range(at: 3))
            let bytes: Data
            if enc == "B" {
                bytes = TransferDecoding.base64(Data(text.utf8))
            } else {
                bytes = TransferDecoding.quotedPrintable(Data(text.replacingOccurrences(of: "_", with: " ").utf8))
            }
            out += Charset.decode(bytes, charset: charset)
            last = m.range.location + m.range.length
            previousWasEncoded = true
        }
        out += ns.substring(from: last)
        return out
    }

    /// Encode un en-tête non ASCII en mots encodés UTF-8 base64 (pour l'envoi).
    public static func encodeIfNeeded(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0.value > 126 || $0.value < 32 }) else { return s }
        var words: [String] = []
        var chunk = ""
        for ch in s {
            if Data((chunk + String(ch)).utf8).count > 45 {
                words.append(chunk); chunk = ""
            }
            chunk.append(ch)
        }
        if !chunk.isEmpty { words.append(chunk) }
        return words.map { "=?UTF-8?B?\(Data($0.utf8).base64EncodedString())?=" }.joined(separator: "\r\n ")
    }
}
