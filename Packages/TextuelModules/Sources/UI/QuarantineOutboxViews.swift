import SwiftUI
import TextuelKit
import Storage

struct QuarantineView: View {
    @Bindable var model: AppModel
    @State private var toDelete: QuarantineEntry?

    var body: some View {
        Group {
            if model.quarantine.isEmpty {
                EmptyStateView(title: "Quarantaine vide", systemImage: "lock.doc",
                               message: model.settings.attachmentPolicy == .reject
                               ? "Politique actuelle : les pièces jointes sont rejetées sans être conservées."
                               : "Aucune pièce jointe en quarantaine.")
            } else {
                List {
                    Section {
                        Text("Fichiers chiffrés, jamais ouverts, jamais prévisualisés. Seules la consultation des empreintes et la suppression définitive sont possibles.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(model.quarantine) { e in
                        VStack(alignment: .leading, spacing: 2) {
                            AttachmentRow(attachment: e.descriptor)
                            Text("Message : « \(e.messageSubject) » de \(e.messageFrom)").font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Text(e.receivedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                                Spacer()
                                Button("Supprimer définitivement", role: .destructive) { toDelete = e }.controlSize(.small)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Quarantaine")
        .confirmationDialog("Supprimer définitivement ce fichier ?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
                            presenting: toDelete) { e in
            Button("Supprimer", role: .destructive) { Task { await model.deleteQuarantined(e.id) } }
        } message: { _ in
            Text("Le fichier chiffré sera écrasé puis supprimé. Cette action est irréversible.")
        }
    }
}

struct OutboxView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if model.outbox.isEmpty {
                EmptyStateView(title: "File d’envoi vide", systemImage: "tray.and.arrow.up",
                               message: "Les messages en attente (hors ligne, serveur indisponible) apparaissent ici et sont réessayés automatiquement.")
            } else {
                List(model.outbox) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.message.subject.isEmpty ? "(sans objet)" : item.message.subject).bold()
                        Text("À : \(item.message.to.map(\.address).joined(separator: ", "))").font(.caption)
                        if item.attempts >= 8 {
                            Text("Échec : \(item.lastError ?? "erreur inconnue")").font(.caption).foregroundStyle(.red)
                        } else {
                            Text("Tentatives : \(item.attempts) · prochain essai \(item.nextAttempt.formatted(date: .omitted, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                            if let e = item.lastError { Text(e).font(.caption2).foregroundStyle(.orange) }
                        }
                        HStack {
                            Spacer()
                            Button("Réessayer maintenant") { Task { await model.retryOutbox(item.id) } }.controlSize(.small)
                            Button("Supprimer", role: .destructive) { Task { await model.removeOutbox(item.id) } }.controlSize(.small)
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("File d’envoi")
    }
}

/// Menus et raccourcis clavier natifs.
public struct TextuelCommands: Commands {
    var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nouveau message") { model.newMessage() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(model.accounts.isEmpty)
            Button("Ajouter un compte…") { model.showAddAccount = true }
        }
        CommandMenu("Message") {
            Button("Relever le courrier") { Task { await model.refreshAll() } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Répondre") { model.reply(all: false) }
                .keyboardShortcut("r", modifiers: .command)
            Button("Répondre à tous") { model.reply(all: true) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Révéler la destination du lien") { model.revealSelection() }
                .keyboardShortcut("k", modifiers: .command)
            Button("Afficher la source neutralisée") {
                if let m = model.selectedMessage { Task { await model.showSource(m) } }
            }
            .keyboardShortcut("u", modifiers: [.command, .option])
            Divider()
            Button("Marquer comme lu / non lu") {
                if let m = model.selectedMessage { Task { await model.setSeen(m, !m.flags.seen) } }
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Drapeau") {
                if let m = model.selectedMessage { Task { await model.toggleFlag(m) } }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Supprimer") {
                if let m = model.selectedMessage { Task { await model.delete(m) } }
            }
            .keyboardShortcut(.delete, modifiers: .command)
        }
        CommandGroup(after: .textEditing) {
            Button("Rechercher dans les messages") { model.searchFocusRequest += 1 }
                .keyboardShortcut("f", modifiers: .command)
        }
    }
}
