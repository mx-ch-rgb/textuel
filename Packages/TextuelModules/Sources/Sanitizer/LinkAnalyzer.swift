import Foundation
import TextuelKit

/// Détection et analyse des URL dans du texte brut. Aucun accès réseau.
public enum LinkAnalyzer {
    /// Services de raccourcissement d'URL connus.
    public static let shorteners: Set<String> = [
        "bit.ly", "bitly.com", "t.co", "tinyurl.com", "goo.gl", "ow.ly", "buff.ly", "is.gd", "v.gd",
        "rebrand.ly", "cutt.ly", "shorturl.at", "lnkd.in", "t.ly", "rb.gy", "tiny.cc", "s.id", "bl.ink",
        "soo.gd", "shorte.st", "adf.ly", "bit.do", "mcaf.ee", "su.pr", "x.co", "qr.ae", "trib.al",
        "dlvr.it", "ift.tt", "fb.me", "youtu.be", "amzn.to", "amzn.eu", "aka.ms", "msft.it", "wp.me",
        "apple.co", "spoti.fi", "g.co", "forms.gle", "maps.app.goo.gl", "linktr.ee", "short.io",
        "tiny.one", "urlz.fr", "lc.cx", "frama.link", "huit.re", "kutt.it", "clck.ru", "u.to",
    ]

    /// Paramètres de suivi : préfixes et noms exacts.
    public static let trackingPrefixes = ["utm_", "pk_", "mtm_", "hsa_", "_hs", "oly_", "mc_"]
    public static let trackingNames: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "msclkid", "yclid", "igshid", "twclid", "ttclid", "li_fat_id",
        "mkt_tok", "vero_id", "vero_conv", "wickedid", "_openstat", "srsltid", "ref_src", "s_cid", "trk",
        "trkcampaign", "ncid", "rb_clickid", "zanpid", "epik", "gbraid", "wbraid", "_ga", "_gl",
    ]

    private static let urlRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:https?://|www\.)[^\s<>"'⟨⟩\[\]{}|\\^`]+"#)

    /// Trouve les URL dans un texte (dans l'ordre, sans doublon).
    public static func detect(in text: String, anchors: [(text: String, href: String)] = []) -> [DetectedLink] {
        let ns = text as NSString
        var seen = Set<String>()
        var links: [DetectedLink] = []
        for m in urlRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var url = ns.substring(with: m.range)
            url = trimTrailingPunctuation(url)
            guard url.count > 4, !seen.contains(url) else { continue }
            seen.insert(url)
            let anchor = anchors.first { $0.href == url }?.text
            links.append(analyze(url, anchorText: anchor))
        }
        return links
    }

    static func trimTrailingPunctuation(_ url: String) -> String {
        var u = url
        let trailing: Set<Character> = [".", ",", ";", ":", "!", "?", "»", "”", "’", "'", "\""]
        while let last = u.last {
            if trailing.contains(last) { u.removeLast(); continue }
            // Parenthèse fermante non équilibrée
            if last == ")" && u.filter({ $0 == "(" }).count < u.filter({ $0 == ")" }).count { u.removeLast(); continue }
            break
        }
        return u
    }

    public static func components(_ url: String) -> URLComponents? {
        let lower = url.lowercased()
        let full = lower.hasPrefix("www.") ? "http://" + url : url
        return URLComponents(string: full)
    }

    public static func host(of url: String) -> String? {
        components(url)?.host?.lowercased()
    }

    public static func isShortener(host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        let h = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return shorteners.contains(h)
    }

    public static func trackingParameters(in url: String) -> [String] {
        guard let items = components(url)?.queryItems else { return [] }
        return items.map(\.name).filter { isTracking($0) }
    }

    public static func isTracking(_ name: String) -> Bool {
        let n = name.lowercased()
        return trackingNames.contains(n) || trackingPrefixes.contains { n.hasPrefix($0) }
    }

    /// URL débarrassée de ses paramètres de suivi.
    public static func strippingTracking(_ url: String) -> String {
        guard var c = components(url), let items = c.queryItems else { return url }
        let kept = items.filter { !isTracking($0.name) }
        c.queryItems = kept.isEmpty ? nil : kept
        return c.string ?? url
    }

    public static func analyze(_ url: String, anchorText: String? = nil) -> DetectedLink {
        let comps = components(url)
        let host = comps?.host?.lowercased()
        var warnings: [String] = []
        if let host {
            if host.contains("xn--") {
                warnings.append("Nom de domaine internationalisé (punycode) : vérifiez l’orthographe exacte.")
            }
            if host.unicodeScalars.contains(where: { $0.value > 127 }) {
                warnings.append("Le domaine contient des caractères non latins : risque d’usurpation visuelle.")
            }
            if isIPAddress(host) {
                warnings.append("Le lien pointe vers une adresse IP et non un nom de domaine.")
            }
        } else {
            warnings.append("URL mal formée.")
        }
        if comps?.user != nil || comps?.password != nil {
            warnings.append("L’URL contient « @ » : le vrai domaine est \(host ?? "inconnu").")
        }
        if url.lowercased().hasPrefix("http://") {
            warnings.append("Lien non chiffré (http).")
        }
        if let anchorText, let shown = displayedHost(in: anchorText), let host,
           !sameSite(shown, host) {
            warnings.append("Le texte du lien affiche « \(shown) » mais pointe vers « \(host) ».")
        }
        return DetectedLink(url: url, host: host, isShortener: isShortener(host: host),
                            trackingParameters: trackingParameters(in: url), warnings: warnings, anchorText: anchorText)
    }

    /// Si le texte d'une ancre ressemble à une URL ou un domaine, renvoie son hôte.
    static func displayedHost(in text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.contains(" ") else { return nil }
        if t.hasPrefix("http://") || t.hasPrefix("https://") || t.hasPrefix("www.") { return host(of: t) }
        // « exemple.fr » ou « exemple.fr/chemin »
        let candidate = t.split(separator: "/").first.map(String.init) ?? t
        let labels = candidate.split(separator: ".")
        if labels.count >= 2, let tld = labels.last, tld.count >= 2, tld.allSatisfy({ $0.isLetter }) { return candidate }
        return nil
    }

    static func sameSite(_ a: String, _ b: String) -> Bool {
        func strip(_ h: String) -> String { h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        let x = strip(a), y = strip(b)
        return x == y || x.hasSuffix("." + y) || y.hasSuffix("." + x)
    }

    public static func isIPAddress(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h.contains(":") { return true } // IPv6
        let parts = h.split(separator: ".")
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }
}

/// Neutralisation des caractères invisibles et de contrôle utilisés pour tromper la lecture
/// (inversion bidirectionnelle « RTLO », espaces de largeur nulle, caractères de contrôle).
public enum TextNeutralizer {
    static let removed: Set<UInt32> = [
        0x202A, 0x202B, 0x202C, 0x202D, 0x202E,  // incorporations / forçages bidi
        0x2066, 0x2067, 0x2068, 0x2069,          // isolats bidi
        0x200B, 0x2060, 0xFEFF, 0x180E, 0x200E, 0x200F, // largeur nulle, marques directionnelles
        0x061C, 0x2061, 0x2062, 0x2063, 0x2064,
    ]

    /// Renvoie le texte nettoyé et le nombre de caractères neutralisés.
    public static func neutralize(_ text: String, keepNewlines: Bool = true) -> (String, Int) {
        var out = String.UnicodeScalarView()
        var count = 0
        var previousCR = false
        for u in text.unicodeScalars {
            let v = u.value
            if v == 0x0D { previousCR = true; out.append("\n"); continue }
            if v == 0x0A { if previousCR { previousCR = false; continue }; out.append(keepNewlines ? u : " "); continue }
            previousCR = false
            if v == 0x09 { out.append(u); continue }
            if v < 0x20 || (v >= 0x7F && v < 0xA0) || removed.contains(v) || (v >= 0xFFF9 && v <= 0xFFFB) {
                count += 1
                continue
            }
            out.append(u)
        }
        var s = String(out)
        if !keepNewlines { s = s.replacingOccurrences(of: "\n", with: " ") }
        return (s, count)
    }
}
