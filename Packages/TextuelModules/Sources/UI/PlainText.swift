import SwiftUI
import AppKit

/// Fabrique de NSTextView configurés en texte inerte.
/// Aucune détection de liens ou de données, aucune image, aucun attribut `.link` :
/// une URL est un texte comme un autre, jamais cliquable.
@MainActor
public enum InertTextViewFactory {
    public static func configure(_ tv: NSTextView, editable: Bool, transparent: Bool = false) {
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsImageEditing = false
        tv.isEditable = editable
        tv.isSelectable = true
        tv.usesFontPanel = false
        tv.usesRuler = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.enabledTextCheckingTypes = 0
        tv.displaysLinkToolTips = false
        tv.linkTextAttributes = [:]
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.allowsUndo = editable
        tv.textContainerInset = NSSize(width: 12, height: 12)
        tv.drawsBackground = !transparent
        tv.backgroundColor = transparent ? .clear : .textBackgroundColor
        tv.textColor = .textColor
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
    }

    /// Chaîne attribuée strictement inerte : seulement police et couleur.
    public static func inert(_ text: String, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.textColor])
    }

    public static func font(monospaced: Bool, size: Double) -> NSFont {
        monospaced ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
    }
}

/// NSTextView de rédaction qui n'accepte QUE du texte : ni fichier, ni image, ni texte riche,
/// ni par collage, ni par glisser-déposer, ni par service.
public final class PlainOnlyTextView: NSTextView {
    public override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    public override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }
    public override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    public override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
    public override func pasteAsRichText(_ sender: Any?) { pasteAsPlainText(sender) }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        // Un fichier glissé n'est jamais accepté, pas même son chemin.
        if pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return false }
        guard pb.availableType(from: [.string]) != nil else { return false }
        return super.performDragOperation(sender)
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pb = sender.draggingPasteboard
        if pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return [] }
        return super.draggingEntered(sender)
    }

    public override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                        returnType: NSPasteboard.PasteboardType?) -> Any? {
        if let r = returnType, r != .string { return nil }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    /// Mise en garde : toute tentative d'insertion non textuelle est ignorée.
    public override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return false }
        return super.readSelection(from: pboard, type: type)
    }
}

/// Vue de lecture en texte brut (non éditable, sélectionnable).
public struct PlainTextView: NSViewRepresentable {
    public var text: String
    public var monospaced: Bool
    public var fontSize: Double
    @Binding public var selectedText: String
    public var onReveal: ((String) -> Void)?
    public var accessibilityLabel: String
    /// Fond transparent : le texte repose sur une surface de verre.
    public var transparent: Bool

    public init(text: String, monospaced: Bool = true, fontSize: Double = 13, selectedText: Binding<String> = .constant(""),
                accessibilityLabel: String = "Corps du message en texte brut", transparent: Bool = false,
                onReveal: ((String) -> Void)? = nil) {
        self.transparent = transparent
        self.text = text
        self.monospaced = monospaced
        self.fontSize = fontSize
        self._selectedText = selectedText
        self.onReveal = onReveal
        self.accessibilityLabel = accessibilityLabel
    }

    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    public func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let tv = scroll.documentView as? NSTextView else { return scroll }
        InertTextViewFactory.configure(tv, editable: false, transparent: transparent)
        scroll.drawsBackground = !transparent
        tv.delegate = context.coordinator
        tv.setAccessibilityLabel(accessibilityLabel)
        tv.setAccessibilityIdentifier("reader.body")
        scroll.hasVerticalScroller = true
        update(tv)
        return scroll
    }

    public func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        update(tv)
    }

    private func update(_ tv: NSTextView) {
        let font = InertTextViewFactory.font(monospaced: monospaced, size: fontSize)
        if tv.string != text || tv.font != font {
            tv.textStorage?.setAttributedString(InertTextViewFactory.inert(text, font: font))
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlainTextView
        init(_ p: PlainTextView) { parent = p }

        public func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let r = tv.selectedRange()
            let s = r.length > 0 ? (tv.string as NSString).substring(with: r) : ""
            if parent.selectedText != s { parent.selectedText = s }
        }

        /// Menu contextuel : ajoute « Révéler la destination », retire les actions d'ouverture.
        public func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            for item in menu.items where item.title.localizedCaseInsensitiveContains("ouvrir") || item.title.localizedCaseInsensitiveContains("open") {
                menu.removeItem(item)
            }
            guard parent.onReveal != nil else { return menu }
            let item = NSMenuItem(title: "Révéler la destination", action: #selector(reveal(_:)), keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
            return menu
        }

        @objc func reveal(_ sender: Any?) {
            parent.onReveal?(parent.selectedText)
        }

        /// Ceinture et bretelles : même si un attribut de lien apparaissait, il n'est jamais suivi.
        public func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool { true }
    }
}

/// Éditeur de rédaction en texte brut.
public struct PlainTextEditor: NSViewRepresentable {
    @Binding public var text: String
    public var monospaced: Bool
    public var fontSize: Double
    public var transparent: Bool

    public init(text: Binding<String>, monospaced: Bool = true, fontSize: Double = 13, transparent: Bool = false) {
        self.transparent = transparent
        self._text = text
        self.monospaced = monospaced
        self.fontSize = fontSize
    }

    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    public func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        let tv = PlainOnlyTextView(frame: .zero)
        InertTextViewFactory.configure(tv, editable: true, transparent: transparent)
        scroll.drawsBackground = !transparent
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.font = InertTextViewFactory.font(monospaced: monospaced, size: fontSize)
        tv.string = text
        tv.delegate = context.coordinator
        tv.setAccessibilityLabel("Corps du message, texte brut uniquement")
        tv.setAccessibilityIdentifier("composer.body")
        scroll.documentView = tv
        return scroll
    }

    public func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != text { tv.string = text }
        tv.font = InertTextViewFactory.font(monospaced: monospaced, size: fontSize)
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlainTextEditor
        init(_ p: PlainTextEditor) { parent = p }
        public func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

/// Accès à la fenêtre hôte : mode bunker (exclusion des captures logicielles, pas de restauration).
struct WindowConfigurator: NSViewRepresentable {
    var bunker: Bool

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { apply(v.window) }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { apply(nsView.window) }
    }

    private func apply(_ window: NSWindow?) {
        guard let window else { return }
        // Empêche les captures d'écran logicielles (ScreenCaptureKit, partage d'écran).
        // Ne protège PAS contre une photo de l'écran.
        window.sharingType = bunker ? .none : .readOnly
        window.isRestorable = !bunker
    }
}
