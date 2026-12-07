import Foundation
import TextuelKit

/// Valeur IMAP (RFC 3501) : atome, chaîne (quotée ou littérale), liste, NIL.
public indirect enum IMAPValue: Sendable, Equatable {
    case atom(String)
    case string(Data)
    case list([IMAPValue])
    case nil_

    public var text: String? {
        switch self {
        case .atom(let a): return a
        case .string(let d): return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1)
        default: return nil
        }
    }

    public var data: Data? {
        switch self {
        case .string(let d): return d
        case .atom(let a): return Data(a.utf8)
        default: return nil
        }
    }

    public var list: [IMAPValue]? {
        if case .list(let l) = self { return l }
        return nil
    }
}

/// Réponse IMAP complète (une « ligne logique », littéraux inclus).
public struct IMAPResponse: Sendable {
    public var tokens: [IMAPValue]
    /// Texte de la première ligne (pour les codes de réponse et le statut).
    public var firstLine: String

    public var tag: String? { tokens.first?.text }
    public var isUntagged: Bool { tag == "*" }
    public var isContinuation: Bool { tag == "+" }

    /// Pour une réponse étiquetée : OK / NO / BAD.
    public var status: String? { tokens.count > 1 ? tokens[1].text?.uppercased() : nil }

    /// Code de réponse entre crochets, ex. « UIDVALIDITY 123 ».
    public var responseCode: String? {
        guard let open = firstLine.firstIndex(of: "["), let close = firstLine[open...].firstIndex(of: "]") else { return nil }
        return String(firstLine[firstLine.index(after: open)..<close])
    }

    /// Texte humain après le statut (filtré pour l'affichage).
    public var humanText: String {
        let parts = firstLine.split(separator: " ", maxSplits: 2)
        return parts.count > 2 ? String(parts[2]) : ""
    }
}

/// Segment brut d'une réponse : texte de ligne ou littéral.
enum IMAPSegment {
    case line(Data)
    case literal(Data)
}

public enum IMAPParser {
    /// Analyse lexicale/syntaxique d'une réponse composée de segments.
    static func parse(_ segments: [IMAPSegment]) throws -> [IMAPValue] {
        var tokens: [Tok] = []
        for seg in segments {
            switch seg {
            case .line(let d): tokens += try lex(Array(d))
            case .literal(let d): tokens.append(.literal(d))
            }
        }
        var idx = 0
        var values: [IMAPValue] = []
        while idx < tokens.count {
            values.append(try build(tokens, &idx))
        }
        return values
    }

    enum Tok {
        case atom(String), quoted(Data), literal(Data), open, close
    }

    static func lex(_ b: [UInt8]) throws -> [Tok] {
        var toks: [Tok] = []
        var i = 0
        while i < b.count {
            let c = b[i]
            switch c {
            case 32: i += 1
            case 40: toks.append(.open); i += 1          // (
            case 41: toks.append(.close); i += 1         // )
            case 34:                                      // "
                var out = Data()
                i += 1
                while i < b.count && b[i] != 34 {
                    if b[i] == 92 && i + 1 < b.count { i += 1 }
                    out.append(b[i]); i += 1
                }
                i += 1
                toks.append(.quoted(out))
            case 123:                                     // { n } : marqueur de littéral en fin de ligne
                if let close = b[i...].firstIndex(of: 125), close == b.count - 1 {
                    i = b.count // le littéral suit comme segment séparé
                } else {
                    fallthrough
                }
            default:
                var atom = [UInt8]()
                var bracket = 0
                while i < b.count {
                    let ch = b[i]
                    if ch == 91 { bracket += 1 }
                    if ch == 93 { bracket = max(0, bracket - 1) }
                    if bracket == 0 && (ch == 32 || ch == 40 || ch == 41) { break }
                    if bracket == 0 && ch == 34 { break }
                    atom.append(ch); i += 1
                }
                if atom.isEmpty { i += 1; continue }
                toks.append(.atom(String(decoding: atom, as: UTF8.self)))
            }
        }
        return toks
    }

    static func build(_ t: [Tok], _ i: inout Int) throws -> IMAPValue {
        let tok = t[i]
        i += 1
        switch tok {
        case .atom(let a): return a.uppercased() == "NIL" ? .nil_ : .atom(a)
        case .quoted(let d), .literal(let d): return .string(d)
        case .open:
            var items: [IMAPValue] = []
            while i < t.count {
                if case .close = t[i] { i += 1; return .list(items) }
                items.append(try build(t, &i))
            }
            return .list(items) // liste non fermée : tolérée
        case .close:
            return .atom(")")
        }
    }

    /// Taille d'un littéral annoncé en fin de ligne : « {123} » ou « {123+} ».
    static func literalSize(_ line: Data) -> Int? {
        guard line.last == 125, let open = line.lastIndex(of: 123) else { return nil }
        var digits = line[(open + 1)..<(line.endIndex - 1)]
        if digits.last == 43 { digits = digits.dropLast() }
        return Int(String(decoding: digits, as: UTF8.self))
    }
}

/// Codage UTF-7 modifié des noms de dossiers IMAP (RFC 3501 §5.1.3).
public enum ModifiedUTF7 {
    public static func decode(_ s: String) -> String {
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "&" {
                guard let end = s[i...].firstIndex(of: "-") else { out += String(s[i...]); break }
                let chunk = s[s.index(after: i)..<end]
                if chunk.isEmpty {
                    out += "&"
                } else {
                    var b64 = chunk.replacingOccurrences(of: ",", with: "/")
                    while b64.count % 4 != 0 { b64 += "=" }
                    if let data = Data(base64Encoded: b64), let str = String(data: data, encoding: .utf16BigEndian) {
                        out += str
                    } else {
                        out += "&" + chunk + "-"
                    }
                }
                i = s.index(after: end)
            } else {
                out.append(c)
                i = s.index(after: i)
            }
        }
        return out
    }

    public static func encode(_ s: String) -> String {
        var out = ""
        var pending: [UInt16] = []
        func flush() {
            guard !pending.isEmpty else { return }
            var d = Data()
            for u in pending { d.append(UInt8(u >> 8)); d.append(UInt8(u & 0xFF)) }
            let b64 = d.base64EncodedString().replacingOccurrences(of: "/", with: ",").replacingOccurrences(of: "=", with: "")
            out += "&" + b64 + "-"
            pending.removeAll()
        }
        for scalar in s.unicodeScalars {
            if scalar.value >= 0x20 && scalar.value <= 0x7E {
                flush()
                out += scalar == "&" ? "&-" : String(scalar)
            } else {
                pending += Array(String(scalar).utf16)
            }
        }
        flush()
        return out
    }
}
