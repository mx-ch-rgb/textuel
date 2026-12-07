import SwiftUI
import AppKit

// MARK: - Système de design « verre », version apaisée
//
// Sur macOS 26 et plus : vrai Liquid Glass (`glassEffect`, styles de bouton `.glass`).
// Sur macOS 14–15 : matériaux translucides + liseré discret, rendu équivalent.
// Principes : aucune couleur en dégradé, une seule teinte d'accent (sauge),
// des tons minéraux désaturés, la couleur réservée à ce qui doit être remarqué.
// Tout reste local : aucune image ni police distante, aucun rendu HTML.

enum Theme {
    /// Couleur adaptée au mode clair / sombre.
    static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }

    /// Accent unique : vert sauge, calme et lisible.
    static let accent = adaptive(light: (0.33, 0.50, 0.43), dark: (0.56, 0.72, 0.64))
    /// Bleu-gris brumeux : informations neutres (liens, envoi).
    static let mist = adaptive(light: (0.40, 0.50, 0.58), dark: (0.62, 0.70, 0.77))
    /// Ocre doux : attention (quarantaine, prudence, drapeau).
    static let ochre = adaptive(light: (0.66, 0.50, 0.25), dark: (0.84, 0.70, 0.46))
    /// Terre cuite assourdie : danger (rejet, suppression, suivi).
    static let clay = adaptive(light: (0.68, 0.36, 0.30), dark: (0.86, 0.57, 0.50))
    /// Lavande grise : PGP.
    static let lavender = adaptive(light: (0.48, 0.45, 0.60), dark: (0.70, 0.67, 0.80))

    /// Fond de fenêtre : papier chaud en clair, ardoise profonde en sombre.
    static let paper = adaptive(light: (0.955, 0.950, 0.935), dark: (0.105, 0.115, 0.115))

    /// Teinte unie et stable dérivée d'une adresse (monogrammes) : aucune photo distante n'est jamais chargée.
    static func avatarColor(for seed: String) -> Color {
        let tones: [Color] = [
            adaptive(light: (0.45, 0.58, 0.52), dark: (0.36, 0.48, 0.43)),   // sauge
            adaptive(light: (0.47, 0.56, 0.64), dark: (0.36, 0.44, 0.52)),   // brume
            adaptive(light: (0.62, 0.55, 0.45), dark: (0.50, 0.44, 0.36)),   // sable
            adaptive(light: (0.55, 0.52, 0.63), dark: (0.44, 0.42, 0.52)),   // lavande
            adaptive(light: (0.60, 0.50, 0.47), dark: (0.50, 0.40, 0.38)),   // argile
            adaptive(light: (0.50, 0.54, 0.52), dark: (0.40, 0.43, 0.42)),   // pierre
        ]
        var h: UInt64 = 1469598103934665603
        for b in seed.lowercased().utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return tones[Int(h % UInt64(tones.count))]
    }
}

/// Fond uni et chaud, sous les surfaces de verre.
struct GlassBackdrop: View {
    var body: some View {
        Theme.paper
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

extension View {
    /// Surface de verre arrondie.
    @ViewBuilder
    func glassSurface(cornerRadius: CGFloat = 20, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            let glass: Glass = {
                var g = Glass.regular
                if let tint { g = g.tint(tint.opacity(0.12)) }
                if interactive { g = g.interactive() }
                return g
            }()
            self.glassEffect(glass, in: .rect(cornerRadius: cornerRadius))
        } else {
            self
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.regularMaterial)
                        if let tint { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(tint.opacity(0.06)) }
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.primary.opacity(0.07), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
        }
    }

    /// Capsule de verre (barres d'actions flottantes, puces).
    @ViewBuilder
    func glassCapsule(tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(tint.map { Glass.regular.tint($0.opacity(0.12)).interactive() } ?? Glass.regular.interactive(), in: .capsule)
        } else {
            self
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.07), lineWidth: 1))
                .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
        }
    }

    /// Bouton principal (Envoyer, Accepter) : sauge unie.
    @ViewBuilder
    func primaryGlassButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glassProminent).tint(Theme.accent)
        } else {
            self.buttonStyle(SolidCapsuleButtonStyle())
        }
    }

    /// Bouton secondaire, neutre.
    @ViewBuilder
    func secondaryGlassButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass).tint(nil).foregroundStyle(.primary)
        } else {
            self.buttonStyle(.bordered).buttonBorderShape(.capsule).tint(nil)
        }
    }
}

/// Repli macOS 14–15 du bouton principal : capsule unie couleur sauge.
struct SolidCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 7)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Monogramme de l'expéditeur, sur teinte unie.
struct AvatarView: View {
    var name: String
    var address: String
    var size: CGFloat = 36

    var body: some View {
        Circle()
            .fill(Theme.avatarColor(for: address))
            .overlay {
                Text(initials).font(.system(size: size * 0.38, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.95))
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var initials: String {
        let source = name.isEmpty ? address : name
        let words = source.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "@" || $0 == "_" || $0 == "-" })
        let letters = words.prefix(2).compactMap(\.first).map(String.init)
        return letters.joined().uppercased().isEmpty ? "?" : letters.joined().uppercased()
    }
}

/// Compteur discret (non lus, quarantaine…).
struct CountPill: View {
    var count: Int
    var tint: Color = .secondary
    var body: some View {
        Text("\(count)")
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(tint)
    }
}

/// Curseur sauge, signature visuelle « texte brut ».
struct TextCaret: View {
    var height: CGFloat = 14
    var body: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(Theme.accent)
            .frame(width: max(2, height * 0.15), height: height)
            .accessibilityHidden(true)
    }
}
