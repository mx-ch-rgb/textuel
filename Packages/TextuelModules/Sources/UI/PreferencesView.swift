import SwiftUI
import TextuelKit
import MailCore

/// Préférences : comptes, sécurité, apparence, pièces jointes, mode bunker, avancé.
public struct PreferencesView: View {
    @Bindable var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        TabView {
            AccountsPane(model: model).tabItem { Label("Comptes", systemImage: "person.crop.circle") }
            SecurityPane(model: model).tabItem { Label("Sécurité", systemImage: "lock.shield") }
            AppearancePane(model: model).tabItem { Label("Apparence", systemImage: "textformat") }
            BunkerPane(model: model).tabItem { Label("Mode bunker", systemImage: "lock.square.stack") }
            AdvancedPane(model: model).tabItem { Label("Avancé", systemImage: "gearshape.2") }
        }
        .frame(width: 600, height: 460)
    }
}

/// Liaison vers un champ des réglages, enregistrée à chaque modification.
@MainActor
private func setting<T>(_ model: AppModel, _ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
    Binding(get: { model.settings[keyPath: keyPath] }, set: { v in model.setSetting(keyPath, v) })
}

private struct AccountsPane: View {
    @Bindable var model: AppModel
    @State private var toRemove: Account?

    var body: some View {
        Form {
            if model.accounts.isEmpty {
                Text("Aucun compte configuré.").foregroundStyle(.secondary)
            }
            ForEach(model.accounts) { a in
                HStack {
                    VStack(alignment: .leading) {
                        Text(a.displayName.isEmpty ? a.emailAddress : a.displayName)
                        Text("\(a.emailAddress) · \(a.kind.libelle)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Supprimer…", role: .destructive) { toRemove = a }
                }
            }
            Button("Ajouter un compte…") { model.showAddAccount = true }
        }
        .formStyle(.grouped)
        .confirmationDialog("Supprimer ce compte ?", isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } }),
                            presenting: toRemove) { a in
            Button("Supprimer \(a.emailAddress)", role: .destructive) { Task { await model.removeAccount(a.id) } }
        } message: { _ in
            Text("Les messages synchronisés localement et les identifiants du trousseau seront effacés. Les messages restent sur le serveur.")
        }
    }
}

private struct SecurityPane: View {
    @Bindable var model: AppModel
    @State private var newDomain = ""

    var body: some View {
        Form {
            Section("Règles permanentes (non désactivables)") {
                Label("Aucun HTML, CSS, JavaScript, iframe ni image rendu", systemImage: "checkmark.seal")
                Label("Aucune ressource distante chargée pendant la lecture", systemImage: "checkmark.seal")
                Label("Aucune pièce jointe envoyée ni ouverte", systemImage: "checkmark.seal")
                Label("Liens jamais cliquables ni ouverts sans confirmation", systemImage: "checkmark.seal")
            }
            .font(.callout)
            Section("Pièces jointes reçues") {
                Picker("Politique", selection: setting(model, \.attachmentPolicy)) {
                    ForEach(AttachmentPolicy.allCases, id: \.self) { Text($0.libelle).tag($0) }
                }
                Text("En quarantaine, les fichiers sont chiffrés (AES-256-GCM) et ne peuvent qu’être supprimés : Textuel ne les ouvre jamais.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Lecture") {
                Toggle("Contrat de lecture avant chaque message", isOn: setting(model, \.readingContract))
            }
            Section("Liens") {
                Stepper("Délai de résolution : \(Int(model.settings.linkResolutionTimeout)) s",
                        value: setting(model, \.linkResolutionTimeout), in: 2...15)
                Toggle("Vérifier la réputation des liens", isOn: Binding(
                    get: { model.settings.reputationCheckEnabled },
                    set: { on in
                        model.setSetting(\.reputationCheckEnabled, on)
                        if on, model.reputationStatus == nil { Task { await model.updateReputationList() } }
                    }))
                    .accessibilityIdentifier("settings.reputation")
                    .task { await model.loadReputationStatus() }
                Text("Compare les domaines d’un lien à la liste publique \(ReputationList.sourceName) (hameçonnage), téléchargée sur votre Mac et mise à jour chaque jour. La comparaison est locale : aucune URL n’est envoyée à un tiers.")
                    .font(.caption).foregroundStyle(.secondary)
                if model.settings.reputationCheckEnabled {
                    HStack {
                        if model.reputationUpdating {
                            ProgressView().controlSize(.small)
                            Text("Téléchargement de la liste…").font(.caption).foregroundStyle(.secondary)
                        } else if let s = model.reputationStatus {
                            Text("Liste du \(s.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(s.count.formatted()) domaines")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Liste pas encore téléchargée.").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Mettre à jour") { Task { await model.updateReputationList() } }
                            .disabled(model.reputationUpdating)
                    }
                }
            }
            Section("Domaines bloqués") {
                ForEach(model.settings.blockedDomains, id: \.self) { d in
                    HStack {
                        Text(d)
                        Spacer()
                        Button("Retirer") {
                            var s = model.settings
                            s.blockedDomains.removeAll { $0 == d }
                            Task { await model.updateSettings(s) }
                        }
                    }
                }
                HStack {
                    TextField("exemple.com", text: $newDomain)
                    Button("Bloquer") {
                        let d = newDomain.trimmingCharacters(in: .whitespaces).lowercased()
                        guard !d.isEmpty else { return }
                        Task { await model.blockDomain(d) }
                        newDomain = ""
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AppearancePane: View {
    @Bindable var model: AppModel
    var body: some View {
        Form {
            Picker("Thème", selection: setting(model, \.appearance)) {
                ForEach(AppearancePreference.allCases, id: \.self) { Text($0.libelle).tag($0) }
            }
            Toggle("Police à chasse fixe pour les messages", isOn: setting(model, \.monospacedBody))
            Stepper("Taille du texte : \(Int(model.settings.fontSize)) pt", value: setting(model, \.fontSize), in: 10...24)
        }
        .formStyle(.grouped)
    }
}

private struct BunkerPane: View {
    @Bindable var model: AppModel
    var body: some View {
        Form {
            Toggle("Activer le mode bunker", isOn: setting(model, \.bunkerMode))
                .accessibilityIdentifier("prefs.bunker")
            Section("Effets") {
                Label("Aucun aperçu du contenu dans la liste des messages", systemImage: "eye.slash")
                Label("Corps des messages jamais écrits sur disque (récupérés à la demande, gardés en mémoire)", systemImage: "internaldrive")
                Label("Corps déjà conservés effacés à l’activation", systemImage: "trash")
                Label("Données exclues de la sauvegarde Time Machine", systemImage: "externaldrive.badge.xmark")
                Label("Fenêtre exclue du partage d’écran (aucune protection absolue contre la capture ou la photo)", systemImage: "rectangle.dashed.badge.record")
                Label("Pas de restauration de fenêtre au relancement", systemImage: "macwindow")
            }
            .font(.callout)
            Section {
                Text("En permanence : aucune indexation Spotlight (répertoire marqué .metadata_never_index), aucune notification, aucune télémétrie.")
                Text("Le mode bunker ne protège pas contre une photographie de l’écran ni contre un logiciel malveillant installé sur le Mac.")
                    .foregroundStyle(.orange)
            }
            .font(.caption)
        }
        .formStyle(.grouped)
    }
}

private struct AdvancedPane: View {
    @Bindable var model: AppModel
    var body: some View {
        Form {
            Section("OAuth Google (IMAP/SMTP)") {
                TextField("Identifiant client", text: setting(model, \.googleOAuthClientID))
                TextField("URI de redirection", text: setting(model, \.googleOAuthRedirectURI))
            }
            Section("OAuth Microsoft 365 (Graph)") {
                TextField("Identifiant client (Entra ID)", text: setting(model, \.microsoftOAuthClientID))
                TextField("URI de redirection", text: setting(model, \.microsoftOAuthRedirectURI))
            }
            Text("Ces identifiants sont publics (clients natifs avec PKCE, sans secret). Ils doivent être enregistrés par l’éditeur auprès de Google et de Microsoft ; le schéma de l’URI de redirection doit être déclaré dans l’application.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}
