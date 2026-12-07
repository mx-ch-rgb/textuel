import Foundation

/// Extraction de texte depuis du HTML, SANS rendu, SANS WebKit, SANS NSAttributedString(html:).
/// Analyseur lexical maison : rien n'est exécuté, rien n'est chargé.
public struct HTMLExtraction: Sendable {
    public var text: String
    public var scriptsRemoved = 0
    public var stylesRemoved = 0
    public var framesRemoved = 0
    public var embeddedObjectsRemoved = 0
    public var eventHandlersRemoved = 0
    public var remoteResourcesBlocked = 0
    /// Ancres : (texte affiché, href).
    public var anchors: [(text: String, href: String)] = []
}

public enum HTMLTextExtractor {
    /// Éléments dont le contenu est entièrement supprimé.
    private static let skipContent: Set<String> = [
        "script", "style", "title", "iframe", "frame", "frameset", "noframes", "noscript",
        "object", "embed", "applet", "svg", "math", "template", "video", "audio", "canvas",
        "select", "button", "map", "xml", "noembed",
    ]
    private static let voidElements: Set<String> = ["embed", "frame", "img", "br", "hr", "link", "meta", "input", "source", "track", "param", "area", "base", "col", "wbr"]
    private static let blockElements: Set<String> = [
        "p", "div", "section", "article", "header", "footer", "nav", "aside", "main", "table",
        "tbody", "thead", "tfoot", "ul", "ol", "dl", "dt", "dd", "form", "fieldset", "address",
        "center", "figure", "figcaption", "blockquote",
    ]
    private static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let resourceAttributes: Set<String> = ["src", "srcset", "background", "poster", "data", "lowsrc", "dynsrc", "longdesc"]

    public static func extract(_ html: String) -> HTMLExtraction {
        var result = HTMLExtraction(text: "")
        let s = Array(html.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        var preDepth = 0
        var lastWasSpace = true
        var currentAnchor: (href: String, start: Int)?
        var listStack: [(ordered: Bool, counter: Int)] = []

        func emit(_ str: String) {
            for u in str.unicodeScalars { out.append(u) }
            lastWasSpace = str.last.map { $0 == " " || $0 == "\n" } ?? lastWasSpace
        }
        func newline(_ count: Int = 1) {
            // Retire les espaces de fin puis ajoute jusqu'à `count` retours à la ligne.
            while let l = out.last, l == " " || l == "\t" { out.removeLast() }
            var existing = 0
            var idx = out.endIndex
            while idx > out.startIndex {
                let p = out.index(before: idx)
                if out[p] == "\n" { existing += 1; idx = p } else { break }
            }
            if out.isEmpty { lastWasSpace = true; return }
            for _ in existing..<max(existing, count) { out.append("\n") }
            lastWasSpace = true
        }

        while i < s.count {
            let c = s[i]
            if c == "<" {
                // Commentaire
                if matches(s, i, "<!--") {
                    if let end = find(s, from: i + 4, "-->") { i = end + 3 } else { i = s.count }
                    continue
                }
                // Déclaration / instruction de traitement / CDATA
                if i + 1 < s.count && (s[i + 1] == "!" || s[i + 1] == "?") {
                    if let end = find(s, from: i + 2, ">") { i = end + 1 } else { i = s.count }
                    continue
                }
                guard let tag = parseTag(s, i) else {
                    emitText("<", into: &out, pre: preDepth > 0, lastWasSpace: &lastWasSpace)
                    i += 1
                    continue
                }
                i = tag.end
                let name = tag.name

                // Attributs dangereux
                for (attr, value) in tag.attributes {
                    if attr.hasPrefix("on") { result.eventHandlersRemoved += 1 }
                    if attr == "style" {
                        result.stylesRemoved += 1
                        if value.lowercased().contains("url(") { result.remoteResourcesBlocked += 1 }
                    }
                    if resourceAttributes.contains(attr) && isRemote(value) { result.remoteResourcesBlocked += 1 }
                    if (attr == "href" || attr == "src" || attr == "action" || attr == "formaction")
                        && value.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("javascript:") {
                        result.scriptsRemoved += 1
                    }
                }

                if tag.isEnd {
                    switch name {
                    case "a":
                        if let a = currentAnchor {
                            let anchorText = String(String.UnicodeScalarView(out[out.index(out.startIndex, offsetBy: min(a.start, out.count))...]))
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            result.anchors.append((anchorText, a.href))
                            if !anchorText.contains(a.href) {
                                emit(" ⟨\(a.href)⟩")
                            }
                            currentAnchor = nil
                        }
                    case "pre": preDepth = max(0, preDepth - 1); newline(1)
                    case "ul", "ol": if !listStack.isEmpty { listStack.removeLast() }; newline(2)
                    case "tr", "li": newline(1)
                    case "td", "th": emit("\t")
                    default:
                        if headings.contains(name) || name == "p" { newline(2) }
                        else if blockElements.contains(name) { newline(1) }
                    }
                    continue
                }

                // Balise ouvrante
                if skipContent.contains(name) {
                    switch name {
                    case "script", "noscript": result.scriptsRemoved += 1
                    case "style": result.stylesRemoved += 1
                    case "iframe", "frame", "frameset", "noframes": result.framesRemoved += 1
                    case "title", "select", "button", "map", "xml", "template": break
                    default: result.embeddedObjectsRemoved += 1
                    }
                    // Éléments vides (sans balise fermante) : seule la balise est ignorée.
                    if !tag.selfClosing && !voidElements.contains(name) {
                        let end: Int
                        if let close = findCloseTag(s, from: i, name: name) {
                            end = close
                        } else {
                            // Script ou style non fermé : tout le reste est ignoré (choix prudent).
                            end = (name == "script" || name == "style") ? s.count : i
                        }
                        if name != "script" { result.scriptsRemoved += countOccurrences(s, from: i, to: end, "<script") }
                        i = end
                    }
                    continue
                }
                switch name {
                case "br": newline(1)
                case "hr": newline(1); emit("————————————————"); newline(1)
                case "p": newline(2)
                case "pre": preDepth += 1; newline(1)
                case "ul": listStack.append((false, 0)); newline(1)
                case "ol": listStack.append((true, 0)); newline(1)
                case "li":
                    newline(1)
                    let indent = String(repeating: "  ", count: max(0, listStack.count - 1))
                    if var top = listStack.popLast() {
                        top.counter += 1
                        emit(indent + (top.ordered ? "\(top.counter). " : "• "))
                        listStack.append(top)
                    } else {
                        emit("• ")
                    }
                case "tr": newline(1)
                case "img":
                    let alt = tag.attributes.first { $0.0 == "alt" }?.1.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !alt.isEmpty { emit("[Image : \(decodeEntities(alt))]") }
                case "link":
                    // <link rel=stylesheet href=…> : ressource distante
                    if let href = tag.attributes.first(where: { $0.0 == "href" })?.1, isRemote(href) {
                        result.remoteResourcesBlocked += 1
                    }
                    result.stylesRemoved += 1
                case "a":
                    if let href = tag.attributes.first(where: { $0.0 == "href" })?.1 {
                        let h = decodeEntities(href).trimmingCharacters(in: .whitespacesAndNewlines)
                        let lower = h.lowercased()
                        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") || lower.hasPrefix("www.") {
                            currentAnchor = (h, out.count)
                        }
                    }
                default:
                    if headings.contains(name) { newline(2) }
                    else if blockElements.contains(name) { newline(1) }
                }
                continue
            }

            // Texte
            if c == "&" {
                let (decoded, next) = decodeEntity(s, i)
                emitText(decoded, into: &out, pre: preDepth > 0, lastWasSpace: &lastWasSpace)
                i = next
                continue
            }
            emitText(String(c), into: &out, pre: preDepth > 0, lastWasSpace: &lastWasSpace)
            i += 1
        }

        result.text = normalize(String(out))
        return result
    }

    // MARK: - Utilitaires

    private static func emitText(_ text: String, into out: inout String.UnicodeScalarView, pre: Bool, lastWasSpace: inout Bool) {
        for u in text.unicodeScalars {
            if pre {
                out.append(u)
                lastWasSpace = u == " " || u == "\n"
                continue
            }
            if u == " " || u == "\n" || u == "\r" || u == "\t" || u == "\u{0C}" {
                if !lastWasSpace { out.append(" "); lastWasSpace = true }
            } else if u == "\u{00A0}" {
                out.append(" "); lastWasSpace = false
            } else {
                out.append(u); lastWasSpace = false
            }
        }
    }

    static func isRemote(_ value: String) -> Bool {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return v.hasPrefix("http:") || v.hasPrefix("https:") || v.hasPrefix("//") || v.hasPrefix("ftp:")
            || v.contains(" http") || v.contains(",http")
    }

    private static func matches(_ s: [Unicode.Scalar], _ i: Int, _ pattern: String) -> Bool {
        let p = Array(pattern.unicodeScalars)
        guard i + p.count <= s.count else { return false }
        for k in 0..<p.count where lower(s[i + k]) != p[k] { return false }
        return true
    }

    private static func find(_ s: [Unicode.Scalar], from: Int, _ pattern: String) -> Int? {
        var i = from
        while i < s.count {
            if matches(s, i, pattern) { return i }
            i += 1
        }
        return nil
    }

    private static func countOccurrences(_ s: [Unicode.Scalar], from: Int, to: Int, _ pattern: String) -> Int {
        var n = 0
        var i = from
        while i < to, let j = find(s, from: i, pattern), j < to { n += 1; i = j + 1 }
        return n
    }

    /// Trouve la fin de `</name …>` à partir de `from` ; renvoie l'index après `>`.
    private static func findCloseTag(_ s: [Unicode.Scalar], from: Int, name: String) -> Int? {
        var i = from
        while let lt = find(s, from: i, "</" + name) {
            let after = lt + 2 + name.unicodeScalars.count
            if after >= s.count { return s.count }
            let ch = s[after]
            if ch == ">" || ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "/" {
                if let gt = find(s, from: after, ">") { return gt + 1 }
                return s.count
            }
            i = after
        }
        return nil
    }

    private static func lower(_ u: Unicode.Scalar) -> Unicode.Scalar {
        if u.value >= 65 && u.value <= 90 { return Unicode.Scalar(u.value + 32)! }
        return u
    }

    struct Tag {
        var name: String
        var isEnd: Bool
        var selfClosing: Bool
        var attributes: [(String, String)]
        var end: Int
    }

    /// Analyse une balise à partir de `<`. Renvoie nil si ce n'est pas une balise.
    static func parseTag(_ s: [Unicode.Scalar], _ start: Int) -> Tag? {
        var i = start + 1
        var isEnd = false
        if i < s.count && s[i] == "/" { isEnd = true; i += 1 }
        guard i < s.count, s[i].properties.isAlphabetic else { return nil }
        var name = ""
        while i < s.count, s[i].properties.isAlphabetic || (s[i].value >= 48 && s[i].value <= 57) || s[i] == "-" || s[i] == ":" {
            name.unicodeScalars.append(lower(s[i])); i += 1
        }
        var attrs: [(String, String)] = []
        var selfClosing = false
        while i < s.count {
            let c = s[i]
            if c == ">" { i += 1; return Tag(name: name, isEnd: isEnd, selfClosing: selfClosing, attributes: attrs, end: i) }
            if c == "/" { selfClosing = true; i += 1; continue }
            if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}" { i += 1; continue }
            selfClosing = false
            // Nom d'attribut
            var attr = ""
            while i < s.count, !(s[i] == "=" || s[i] == ">" || s[i] == " " || s[i] == "\t" || s[i] == "\n" || s[i] == "\r" || s[i] == "/") {
                attr.unicodeScalars.append(lower(s[i])); i += 1
            }
            while i < s.count, s[i] == " " || s[i] == "\t" || s[i] == "\n" || s[i] == "\r" { i += 1 }
            var value = ""
            if i < s.count && s[i] == "=" {
                i += 1
                while i < s.count, s[i] == " " || s[i] == "\t" || s[i] == "\n" || s[i] == "\r" { i += 1 }
                if i < s.count && (s[i] == "\"" || s[i] == "'") {
                    let q = s[i]; i += 1
                    while i < s.count && s[i] != q { value.unicodeScalars.append(s[i]); i += 1 }
                    i += 1
                } else {
                    while i < s.count, !(s[i] == ">" || s[i] == " " || s[i] == "\t" || s[i] == "\n" || s[i] == "\r") {
                        value.unicodeScalars.append(s[i]); i += 1
                    }
                }
            }
            if !attr.isEmpty { attrs.append((attr, value)) }
            if attr.isEmpty && i < s.count && s[i] != ">" { i += 1 }
        }
        // Balise non terminée : on consomme jusqu'à la fin.
        return Tag(name: name, isEnd: isEnd, selfClosing: selfClosing, attributes: attrs, end: s.count)
    }

    // MARK: - Entités

    static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "eacute": "é", "Eacute": "É", "egrave": "è", "Egrave": "È", "ecirc": "ê", "Ecirc": "Ê", "euml": "ë",
        "agrave": "à", "Agrave": "À", "acirc": "â", "Acirc": "Â", "auml": "ä", "aacute": "á",
        "ccedil": "ç", "Ccedil": "Ç", "ugrave": "ù", "ucirc": "û", "uuml": "ü", "uacute": "ú",
        "ocirc": "ô", "Ocirc": "Ô", "ouml": "ö", "oacute": "ó", "icirc": "î", "iuml": "ï", "iacute": "í",
        "oelig": "œ", "OElig": "Œ", "aelig": "æ", "AElig": "Æ", "ntilde": "ñ", "szlig": "ß", "yuml": "ÿ",
        "laquo": "«", "raquo": "»", "hellip": "…", "mdash": "—", "ndash": "–", "rsquo": "’", "lsquo": "‘",
        "rdquo": "”", "ldquo": "“", "sbquo": "‚", "bdquo": "„", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢",
        "copy": "©", "reg": "®", "trade": "™", "deg": "°", "middot": "·", "bull": "•", "times": "×",
        "divide": "÷", "plusmn": "±", "sect": "§", "para": "¶", "shy": "", "zwnj": "\u{200C}", "zwj": "\u{200D}",
        "thinsp": " ", "ensp": " ", "emsp": " ", "rarr": "→", "larr": "←", "uarr": "↑", "darr": "↓",
        "check": "✓", "frac12": "½", "frac14": "¼", "frac34": "¾", "sup2": "²", "sup3": "³", "iexcl": "¡", "iquest": "¿",
    ]

    /// Décode une entité à partir de `&`. Renvoie le texte et l'index suivant.
    static func decodeEntity(_ s: [Unicode.Scalar], _ start: Int) -> (String, Int) {
        var i = start + 1
        var name = ""
        while i < s.count, i - start <= 32, s[i] != ";", s[i] != "&", s[i] != "<",
              !(s[i] == " " || s[i] == "\n" || s[i] == "\t") {
            name.unicodeScalars.append(s[i]); i += 1
        }
        let hasSemicolon = i < s.count && s[i] == ";"
        let next = hasSemicolon ? i + 1 : i
        if name.hasPrefix("#") {
            let body = name.dropFirst()
            let value: UInt32? = (body.first == "x" || body.first == "X")
                ? UInt32(body.dropFirst(), radix: 16) : UInt32(body, radix: 10)
            if let v = value, let u = Unicode.Scalar(v), v != 0 { return (String(u), next) }
            return ("\u{FFFD}", next)
        }
        if let v = named[name] { return (v, next) }
        return ("&", start + 1)
    }

    static func decodeEntities(_ text: String) -> String {
        let s = Array(text.unicodeScalars)
        var out = ""
        var i = 0
        while i < s.count {
            if s[i] == "&" {
                let (d, n) = decodeEntity(s, i)
                out += d; i = n
            } else {
                out.unicodeScalars.append(s[i]); i += 1
            }
        }
        return out
    }

    /// Nettoie le résultat : espaces de fin de ligne, lignes vides multiples.
    static func normalize(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n").map { line -> String in
            var l = line
            while let last = l.last, last == " " || last == "\t" { l.removeLast() }
            return l
        }
        var collapsed: [String] = []
        var blank = 0
        for l in lines {
            if l.isEmpty { blank += 1; if blank > 1 { continue } } else { blank = 0 }
            collapsed.append(l)
        }
        lines = collapsed
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}
