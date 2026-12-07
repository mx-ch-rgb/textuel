import SwiftUI
import TextuelKit
import Storage

/// Fenêtre principale à trois colonnes : comptes/dossiers, messages, lecture/rédaction.
public struct TextuelRootView: View {
    @Bindable var model: AppModel
    @FocusState private var searchFocused: Bool

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        } content: {
            contentColumn
                .navigationSplitViewColumnWidth(min: 280, ideal: 360)
        } detail: {
            detailColumn
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Rechercher (objet, expéditeur, texte)")
        .modifier(SearchFocus(focused: $searchFocused))
        .onSubmit(of: .search) { Task { await model.search() } }
        .onChange(of: model.searchText) { _, new in
            if new.isEmpty { Task { await model.search() } }
        }
        .onChange(of: model.searchFocusRequest) { _, _ in searchFocused = true }
        .toolbar { toolbar }
        .tint(Theme.accent)
        .preferredColorScheme(colorScheme)
        .background(WindowConfigurator(bunker: model.settings.bunkerMode))
        .sheet(isPresented: $model.showAddAccount) { AddAccountView(model: model) }
        .sheet(item: Binding(get: { model.linkToReveal.map(RevealItem.init) }, set: { model.linkToReveal = $0?.url })) { item in
            LinkRevealView(model: model, link: item.url)
        }
        .sheet(item: Binding(get: { model.neutralizedSource.map(SourceItem.init) }, set: { model.neutralizedSource = $0?.text })) { item in
            NeutralizedSourceView(source: item.text, settings: model.settings) { model.neutralizedSource = nil }
        }
        .alert("Ouvrir ce lien dans le navigateur ?", isPresented: Binding(get: { model.linkToOpen != nil }, set: { if !$0 { model.linkToOpen = nil } }),
               presenting: model.linkToOpen) { req in
            Button("Ouvrir \(req.host)", role: .destructive) { model.confirmOpen(req) }
            Button("Annuler", role: .cancel) { model.linkToOpen = nil }
        } message: { req in
            Text("Domaine : \(req.host)\n\nURL complète :\n\(req.url)\n\n"
                 + (req.warnings.isEmpty ? "" : req.warnings.joined(separator: "\n") + "\n\n")
                 + "Le navigateur chargera la page et ses ressources. Textuel ne le fait jamais lui-même.")
        }
        .alert("Erreur", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .task { await model.start() }
    }

    private var colorScheme: ColorScheme? {
        switch model.settings.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    @ViewBuilder private var contentColumn: some View {
        switch model.selection {
        case .quarantine: QuarantineView(model: model)
        case .outbox: OutboxView(model: model)
        default: MessageListView(model: model)
        }
    }

    @ViewBuilder private var detailColumn: some View {
        switch model.detail {
        case .composing:
            ComposerView(model: model)
        case .reading:
            if let m = model.selectedMessage {
                ReaderView(model: model, message: m)
            } else {
                EmptyStateView(title: "Aucun message sélectionné", systemImage: "text.alignleft",
                               message: "Sélectionnez un message pour le lire en texte brut.")
            }
        case .empty:
            if model.accounts.isEmpty && model.engine != nil {
                EmptyStateView(title: "Bienvenue dans Textuel", systemImage: "envelope",
                               message: "Le courrier qui ne contient que du texte.\nAucun HTML. Aucun script. Aucune pièce jointe. Aucun contenu distant.") {
                    Button { model.showAddAccount = true } label: { Label("Ajouter un compte…", systemImage: "plus") }
                        .primaryGlassButton()
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                EmptyStateView(title: "Aucun message sélectionné", systemImage: "text.alignleft",
                               message: "Sélectionnez un message pour le lire en texte brut.")
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { Task { await model.refreshAll() } } label: {
                Label("Relever", systemImage: model.isLoading ? "hourglass" : "arrow.clockwise")
            }
            .help("Relever le courrier (⇧⌘N)")
            .disabled(model.isLoading)
            if !model.isOnline {
                Label("Hors ligne", systemImage: "wifi.slash")
                    .foregroundStyle(Theme.ochre)
                    .help("Hors ligne : les envois sont conservés dans la file d’envoi.")
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.newMessage() } label: { Label("Nouveau message", systemImage: "square.and.pencil") }
                .help("Nouveau message (⌘N)")
                .disabled(model.accounts.isEmpty)
        }
        ToolbarItem(placement: .status) {
            if let s = model.statusMessage {
                Text(s).font(.caption).foregroundStyle(.secondary)
                    .task(id: s) {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        if model.statusMessage == s { model.statusMessage = nil }
                    }
            } else if model.settings.bunkerMode {
                Label("Mode bunker", systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// `searchFocused` n'existe qu'à partir de macOS 15 ; sous macOS 14, ⌘F reste géré par le champ de recherche système.
private struct SearchFocus: ViewModifier {
    var focused: FocusState<Bool>.Binding
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.searchFocused(focused)
        } else {
            content
        }
    }
}

private struct RevealItem: Identifiable { var url: String; var id: String { url } }
private struct SourceItem: Identifiable { var text: String; var id: Int { text.hashValue } }

/// État vide réutilisable.
struct EmptyStateView<Actions: View>: View {
    var title: String
    var systemImage: String
    var message: String
    @ViewBuilder var actions: () -> Actions

    init(title: String, systemImage: String, message: String, @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.title = title
        self.systemImage = systemImage
        self.message = message
        self.actions = actions
    }

    var body: some View {
        ZStack {
            GlassBackdrop()
            VStack(spacing: 16) {
                ZStack {
                    Circle().fill(Theme.accent.opacity(0.10)).frame(width: 72, height: 72)
                    Image(systemName: systemImage).font(.system(size: 28, weight: .light)).foregroundStyle(Theme.accent)
                }
                .accessibilityHidden(true)
                HStack(spacing: 6) {
                    Text(title).font(.title3.weight(.medium))
                    TextCaret(height: 22)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
                actions()
            }
            .padding(36)
            .frame(maxWidth: 460)
            .glassSurface(cornerRadius: 30)
            .padding(24)
        }
    }
}

/// Source MIME neutralisée : texte inerte, rien n'est interprété.
struct NeutralizedSourceView: View {
    var source: String
    var settings: AppSettings
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Source MIME neutralisée", systemImage: "doc.plaintext")
                    .font(.headline)
                Spacer()
                Button("Fermer", action: onClose).keyboardShortcut(.cancelAction)
            }
            Text("Affichage inerte : aucun HTML interprété, caractères de contrôle et d’inversion rendus visibles (⟦…⟧).")
                .font(.caption).foregroundStyle(.secondary)
            PlainTextView(text: source, monospaced: true, fontSize: max(11, settings.fontSize - 1),
                          accessibilityLabel: "Source MIME neutralisée")
        }
        .padding()
        .frame(minWidth: 700, minHeight: 500)
    }
}
