import SwiftUI
import AppKit
import TextuelKit
import Crypto

struct ReaderView: View {
    @Bindable var model: AppModel
    var message: MailMessage

    private var accepted: Bool { model.acceptedContracts.contains(message.id) }

    var body: some View {
        ZStack(alignment: .bottom) {
            GlassBackdrop()
            if accepted {
                VStack(alignment: .leading, spacing: 12) {
                    HeaderBlock(message: message)
                        .padding(18)
                        .glassSurface(cornerRadius: 22)
                    if !message.report.phishingWarnings.isEmpty { WarningsBlock(warnings: message.report.phishingWarnings) }
                    PlainTextView(text: model.bodies[message.id] ?? "Chargement…",
                                  monospaced: model.settings.monospacedBody, fontSize: model.settings.fontSize,
                                  selectedText: $model.selectedReaderText,
                                  transparent: true,
                                  onReveal: { _ in model.revealSelection() })
                        .padding(.horizontal, 6).padding(.vertical, 10)
                        .glassSurface(cornerRadius: 22)
                    if !message.links.isEmpty || !message.report.attachments.isEmpty {
                        DetailsBlock(model: model, message: message)
                            .frame(maxHeight: 200)
                            .glassSurface(cornerRadius: 18)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 72)
                ReaderActionBar(model: model, message: message)
                    .padding(.bottom, 14)
            } else {
                ReadingContractView(message: message) { Task { await model.acceptContract(for: message) } }
            }
        }
        .accessibilityIdentifier("reader")
    }
}

/// Barre d'actions flottante en verre.
struct ReaderActionBar: View {
    @Bindable var model: AppModel
    var message: MailMessage

    var body: some View {
        HStack(spacing: 4) {
            barButton("Répondre", "arrowshape.turn.up.left") { model.reply(all: false) }
            barButton("Répondre à tous", "arrowshape.turn.up.left.2") { model.reply(all: true) }
            divider
            barButton(message.flags.flagged ? "Retirer le drapeau" : "Drapeau",
                      message.flags.flagged ? "flag.fill" : "flag",
                      tint: message.flags.flagged ? Theme.ochre : nil) { Task { await model.toggleFlag(message) } }
            barButton("Révéler la destination", "link.badge.plus") { model.revealSelection() }
                .help("Révéler la destination du lien sélectionné (⌘K)")
                .disabled(message.links.isEmpty)
            barButton("Source neutralisée", "doc.plaintext") { Task { await model.showSource(message) } }
                .help("Voir la source MIME neutralisée, sans exécution")
            divider
            barButton("Supprimer", "trash", tint: Theme.clay) { Task { await model.delete(message) } }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .glassCapsule()
    }

    private var divider: some View {
        Rectangle().fill(.secondary.opacity(0.3)).frame(width: 1, height: 18).padding(.horizontal, 4)
    }

    private func barButton(_ title: String, _ icon: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint ?? .primary)
                .frame(width: 32, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// « Contrat de lecture » : ce qui a été transformé, avant d'afficher le texte.
struct ReadingContractView: View {
    var message: MailMessage
    var onAccept: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    ZStack {
                        Circle().fill(Theme.accent.opacity(0.12))
                        Image(systemName: "checkmark.shield").font(.system(size: 22, weight: .regular)).foregroundStyle(Theme.accent)
                    }
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Contrat de lecture").font(.title2.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(message.subject.isEmpty ? "(sans objet)" : message.subject)
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        AvatarView(name: message.from?.name ?? "", address: message.from?.address ?? "?", size: 28)
                        Text(message.from?.affichage ?? "inconnu").font(.callout.weight(.medium))
                    }
                    Text("Empreinte SHA-256 : \(Fingerprint.short(message.fingerprint))")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                    if let p = message.pgp.libelle { Text("PGP : \(p)").font(.caption) }
                }
                .textSelection(.enabled)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Transformations appliquées").font(.headline)
                    ForEach(message.report.lignes, id: \.self) { l in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                            Text(l).font(.callout)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                if !message.report.phishingWarnings.isEmpty {
                    WarningsBlock(warnings: message.report.phishingWarnings)
                }
                HStack(alignment: .top, spacing: 8) {
                    TextCaret(height: 16)
                    Text("Ce message sera affiché en texte brut. Aucune ressource distante ne sera chargée.")
                        .font(.callout.weight(.medium))
                }
                Text("Textuel n’exécute ni ne télécharge aucun contenu actif. Il ne peut pas empêcher une copie ou une photographie de l’écran.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(action: onAccept) {
                        Label("J’accepte, lire en texte brut", systemImage: "text.viewfinder")
                    }
                    .primaryGlassButton()
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("reader.acceptContract")
                }
            }
            .padding(26)
            .glassSurface(cornerRadius: 28)
            .frame(maxWidth: 620)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }
}

struct HeaderBlock: View {
    var message: MailMessage
    @State private var copied = false
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message.subject.isEmpty ? "(sans objet)" : message.subject)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .center, spacing: 12) {
                AvatarView(name: message.from?.name ?? "", address: message.from?.address ?? "?", size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.from?.name.flatMap { $0.isEmpty ? nil : $0 } ?? message.from?.address ?? "inconnu")
                        .font(.headline)
                        .textSelection(.enabled)
                    if let a = message.from?.address, message.from?.name?.isEmpty == false {
                        Text(a).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(message.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                    Button {
                        withAnimation(.snappy) { expanded.toggle() }
                    } label: {
                        Label(expanded ? "Masquer les détails" : "Détails", systemImage: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    row("De", message.from?.affichage ?? "inconnu")
                    if !message.to.isEmpty { row("À", message.to.map(\.affichage).joined(separator: ", ")) }
                    if !message.cc.isEmpty { row("Cc", message.cc.map(\.affichage).joined(separator: ", ")) }
                    if !message.replyTo.isEmpty { row("Répondre à", message.replyTo.map(\.affichage).joined(separator: ", ")) }
                    row("Date", message.date.formatted(date: .complete, time: .standard))
                    HStack(spacing: 6) {
                        Text("Empreinte").foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                        Text(Fingerprint.short(message.fingerprint)).font(.callout.monospaced())
                            .help(message.fingerprint)
                        Button(copied ? "Copiée" : "Copier") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.fingerprint, forType: .string)
                            copied = true
                        }
                        .buttonStyle(.link)
                        .accessibilityLabel("Copier l’empreinte SHA-256 complète")
                    }
                    .font(.callout)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if !message.to.isEmpty {
                Text("À " + message.to.map(\.affichage).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            SecurityBadges(message: message, compact: false)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
            Text(value).textSelection(.enabled)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

struct WarningsBlock: View {
    var warnings: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(warnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.ochre)
                    .font(.callout)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 14, tint: Theme.ochre)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Avertissements de sécurité : " + warnings.joined(separator: ". "))
    }
}

/// Liens neutralisés et pièces jointes bloquées.
struct DetailsBlock: View {
    @Bindable var model: AppModel
    var message: MailMessage

    var body: some View {
        List {
            if !message.links.isEmpty {
                Section("Liens neutralisés (\(message.links.count)) — jamais cliquables") {
                    ForEach(message.links) { link in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(link.url).font(.caption.monospaced()).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                            if let a = link.anchorText, !a.isEmpty, a != link.url {
                                Text("Texte affiché : « \(a) »").font(.caption2).foregroundStyle(.secondary)
                            }
                            HStack(spacing: 6) {
                                if link.isShortener { Badge(text: "Raccourci", systemImage: "arrow.triangle.branch", tint: Theme.ochre) }
                                if !link.trackingParameters.isEmpty { Badge(text: "Suivi", systemImage: "eye", tint: Theme.clay) }
                                Spacer(minLength: 4)
                                Button("Révéler la destination") { model.requestReveal(link.url) }
                                Button("Copier") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(link.url, forType: .string)
                                }
                                Button("Ouvrir…") { model.requestOpen(link.url) }
                                    .help("Ouvrir dans le navigateur, après confirmation")
                            }
                            .controlSize(.small)
                            .secondaryGlassButton()
                            ForEach(link.warnings, id: \.self) { w in
                                Label(w, systemImage: "exclamationmark.triangle").font(.caption2).foregroundStyle(Theme.ochre)
                            }
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .contain)
                    }
                }
            }
            if !message.report.attachments.isEmpty {
                Section("Pièces jointes bloquées — jamais ouvertes") {
                    ForEach(message.report.attachments, id: \.sha256) { a in
                        AttachmentRow(attachment: a)
                    }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
    }
}

struct AttachmentRow: View {
    var attachment: AttachmentDescriptor
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Image(systemName: attachment.disposition == .quarantined ? "lock.doc" : "xmark.octagon")
                    .foregroundStyle(attachment.disposition == .quarantined ? Theme.ochre : Theme.clay)
                Text(attachment.filename ?? "(sans nom)").font(.callout)
                Text("· \(attachment.declaredContentType) · \(ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file))")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(attachment.disposition == .quarantined ? "En quarantaine chiffrée" : "Rejetée")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("SHA-256 : \(attachment.sha256)").font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            ForEach(attachment.warnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle").font(.caption2).foregroundStyle(Theme.ochre)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
