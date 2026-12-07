// Génère l'icône de Textuel dans toutes les tailles macOS.
// Motif : une enveloppe en verre dépoli sur un dégradé violet-corail, deux lignes de texte brut
// et un curseur vert lumineux. « Du courrier, rien que du texte. »
// Usage : swift scripts/generate-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
/// Facteur pixels / 1024 : les ombres Core Graphics ne suivent pas la matrice de transformation.
var S: CGFloat = 1

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map(\.0) as CFArray, locations: stops.map(\.1))!
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}
/// Ombre seule (sans la forme) : la forme est dessinée hors champ et son ombre ramenée en place.
func shadowOnly(_ c: CGContext, _ path: CGPath, dy: CGFloat, blur: CGFloat, color: CGColor) {
    c.saveGState()
    let far: CGFloat = 4000
    c.setShadow(offset: CGSize(width: 0, height: (-far + dy) * S), blur: blur * S, color: color)
    c.translateBy(x: 0, y: far)
    c.addPath(path); c.setFillColor(rgb(0)); c.fillPath()
    c.restoreGState()
}

/// Dessine l'icône sur une toile logique de 1024 × 1024 (origine en bas à gauche).
func drawIcon(_ c: CGContext) {
    // Carré arrondi aux proportions macOS (824 px, rayon 185) et ombre douce.
    let tile = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 185)
    shadowOnly(c, tile, dy: -12, blur: 28, color: rgb(0, 0.45))

    c.saveGState()
    c.addPath(tile); c.clip()
    // Fond : dégradé nuit → violet électrique, avec deux halos (corail en haut, cyan en bas).
    c.drawLinearGradient(gradient([(rgb(0x7B3CFF), 0), (rgb(0x3A1C9E), 0.55), (rgb(0x120A3A), 1)]),
                         start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.drawRadialGradient(gradient([(rgb(0xFF5C8A, 0.95), 0), (rgb(0xFF5C8A, 0), 1)]),
                         startCenter: CGPoint(x: 860, y: 900), startRadius: 0,
                         endCenter: CGPoint(x: 860, y: 900), endRadius: 560, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.drawRadialGradient(gradient([(rgb(0x22D3EE, 0.70), 0), (rgb(0x22D3EE, 0), 1)]),
                         startCenter: CGPoint(x: 140, y: 140), startRadius: 0,
                         endCenter: CGPoint(x: 140, y: 140), endRadius: 520, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // Reflet supérieur.
    c.drawLinearGradient(gradient([(rgb(0xFFFFFF, 0.22), 0), (rgb(0xFFFFFF, 0), 1)]),
                         start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 600), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
    // Liseré du carré.
    c.saveGState()
    c.addPath(rounded(CGRect(x: 103, y: 103, width: 818, height: 818), 182))
    c.setStrokeColor(rgb(0xFFFFFF, 0.16)); c.setLineWidth(6); c.strokePath()
    c.restoreGState()

    // Enveloppe en verre dépoli.
    let cardRect = CGRect(x: 212, y: 286, width: 600, height: 420)
    let card = rounded(cardRect, 78)
    shadowOnly(c, card, dy: -34, blur: 70, color: rgb(0x0A0520, 0.55))
    c.saveGState()
    c.addPath(card); c.clip()
    c.drawLinearGradient(gradient([(rgb(0xFFFFFF, 0.34), 0), (rgb(0xFFFFFF, 0.12), 1)]),
                         start: CGPoint(x: 300, y: cardRect.maxY), end: CGPoint(x: 700, y: cardRect.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
    // Bord lumineux : clair en haut, presque invisible en bas.
    c.saveGState()
    c.addPath(card.copy(strokingWithWidth: 5, lineCap: .round, lineJoin: .round, miterLimit: 1)); c.clip()
    c.drawLinearGradient(gradient([(rgb(0xFFFFFF, 0.85), 0), (rgb(0xFFFFFF, 0.10), 1)]),
                         start: CGPoint(x: 512, y: cardRect.maxY), end: CGPoint(x: 512, y: cardRect.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()

    // Rabat : chevron épais.
    let flap = CGMutablePath()
    flap.move(to: CGPoint(x: 290, y: 640))
    flap.addLine(to: CGPoint(x: 512, y: 500))
    flap.addLine(to: CGPoint(x: 734, y: 640))
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -6 * S), blur: 14 * S, color: rgb(0x1A0B4A, 0.35))
    c.addPath(flap)
    c.setLineWidth(30); c.setLineCap(.round); c.setLineJoin(.round)
    c.setStrokeColor(rgb(0xFFFFFF, 0.95)); c.strokePath()
    c.restoreGState()

    // Texte brut : deux lignes en chasse fixe.
    c.setFillColor(rgb(0xFFFFFF, 0.88))
    c.addPath(rounded(CGRect(x: 300, y: 418, width: 330, height: 30), 15)); c.fillPath()
    c.setFillColor(rgb(0xFFFFFF, 0.60))
    c.addPath(rounded(CGRect(x: 300, y: 356, width: 176, height: 30), 15)); c.fillPath()

    // Curseur vert lumineux.
    let caret = rounded(CGRect(x: 496, y: 338, width: 32, height: 66), 8)
    c.saveGState()
    c.setShadow(offset: .zero, blur: 40 * S, color: rgb(0x4DFFB4, 1))
    c.addPath(caret); c.setFillColor(rgb(0x5BFFC0)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(caret); c.clip()
    c.drawLinearGradient(gradient([(rgb(0xB8FFE2), 0), (rgb(0x2EE59D), 1)]),
                         start: CGPoint(x: 0, y: 404), end: CGPoint(x: 0, y: 338), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
}

/// Rend l'icône à une taille exacte en pixels (indépendamment de l'écran Retina).
func render(pixels: Int) throws -> Data {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let ctx = NSGraphicsContext(bitmapImageRep: rep) else { fatalError("contexte impossible") }
    rep.size = NSSize(width: pixels, height: pixels)
    S = CGFloat(pixels) / 1024
    let cg = ctx.cgContext
    cg.setShouldAntialias(true)
    cg.interpolationQuality = .high
    cg.scaleBy(x: S, y: S)
    drawIcon(cg)
    ctx.flushGraphics()
    guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("PNG impossible") }
    return png
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
for px in [16, 32, 64, 128, 256, 512, 1024] {
    try render(pixels: px).write(to: outDir.appendingPathComponent("icon_\(px).png"))
}
print("Icônes écrites dans \(outDir.path)")
