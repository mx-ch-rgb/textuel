import SwiftUI
import TextuelKit

struct MessageListView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if model.messages.isEmpty {
                if model.isLoading {
                    ProgressView("Chargement…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.isSearching {
                    EmptyStateView(title: "Aucun résultat", systemImage: "magnifyingglass",
                                   message: "Aucun message ne correspond à « \(model.searchText) ».") {
                        Button("Rechercher dans tous les comptes") { Task { await model.globalSearch() } }
                    }
                } else if model.selection == nil {
                    EmptyStateView(title: "Aucun dossier", systemImage: "sidebar.left",
                                   message: "Choisissez un dossier dans la barre latérale.")
                } else {
                    EmptyStateView(title: "Aucun message", systemImage: "tray",
                                   message: model.isOnline ? "Ce dossier est vide." : "Hors ligne : affichage des messages déjà synchronisés.")
                }
            } else {
                List(selection: Binding(get: { model.selectedMessageID }, set: { id in Task { await model.open(id) } })) {
                    ForEach(model.messages) { m in
                        MessageRow(message: m, bunker: model.settings.bunkerMode)
                            .tag(m.id)
                            .contextMenu {
                                Button(m.flags.seen ? "Marquer comme non lu" : "Marquer comme lu") {
                                    Task { await model.setSeen(m, !m.flags.seen) }
                                }
                                Button(m.flags.flagged ? "Retirer le drapeau" : "Ajouter un drapeau") {
                                    Task { await model.toggleFlag(m) }
                                }
                                Divider()
                                Button("Supprimer", role: .destructive) { Task { await model.delete(m) } }
                            }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("messageList")
            }
        }
        .background(GlassBackdrop())
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
    }

    private var subtitle: String {
        let unread = model.messages.filter { !$0.flags.seen }.count
        let n = model.messages.count
        guard n > 0 else { return "" }
        return unread > 0 ? "\(n) messages · \(unread) non lu\(unread > 1 ? "s" : "")" : "\(n) message\(n > 1 ? "s" : "")"
    }

    private var title: String {
        switch model.selection {
        case .mailbox(let a, let r): return model.mailboxes[a]?.first { $0.remoteID == r }?.name ?? "Messages"
        case .unread: return "Non lus"
        case .flagged: return "Favoris"
        case .pgp: return "PGP détecté"
        case .withRejectedAttachments: return "Pièces jointes bloquées"
        default: return "Messages"
        }
    }
}

struct MessageRow: View {
    var message: MailMessage
    var bunker: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            AvatarView(name: message.from?.name ?? "", address: message.from?.address ?? "?", size: 38)
                .overlay(alignment: .topLeading) {
                    if !message.flags.seen {
                        Circle().fill(Theme.accent)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(Theme.paper, lineWidth: 1.5))
                            .offset(x: -1, y: -1)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(message.from?.name ?? message.from?.address ?? "(expéditeur inconnu)")
                        .font(.body.weight(message.flags.seen ? .regular : .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if message.flags.flagged {
                        Image(systemName: "flag.fill").font(.caption).foregroundStyle(Theme.ochre).accessibilityLabel("Favori")
                    }
                    Text(shortDate).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(message.subject.isEmpty ? "(sans objet)" : message.subject)
                    .font(.subheadline.weight(message.flags.seen ? .regular : .semibold))
                    .lineLimit(1)
                if !bunker && !message.snippet.isEmpty {
                    Text(message.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                SecurityBadges(message: message, compact: true)
                    .padding(.top, 1)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var shortDate: String {
        let cal = Calendar.current
        if cal.isDateInToday(message.date) { return message.date.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(message.date) { return "Hier" }
        return message.date.formatted(.dateTime.day().month(.abbreviated))
    }

    private var accessibilityText: String {
        var parts: [String] = []
        if !message.flags.seen { parts.append("Non lu") }
        parts.append("De \(message.from?.affichage ?? "inconnu")")
        parts.append("Objet : \(message.subject.isEmpty ? "sans objet" : message.subject)")
        parts.append(message.date.formatted(date: .abbreviated, time: .shortened))
        if message.report.htmlConverted { parts.append("HTML converti") }
        if !message.report.attachments.isEmpty { parts.append("\(message.report.attachments.count) pièce(s) jointe(s) bloquée(s)") }
        if let p = message.pgp.libelle { parts.append(p) }
        if !message.report.phishingWarnings.isEmpty { parts.append("Avertissement de sécurité") }
        return parts.joined(separator: ", ")
    }
}

/// Badges de sécurité : PGP, transformations, avertissements.
struct SecurityBadges: View {
    var message: MailMessage
    var compact: Bool

    private struct Item: Identifiable {
        var long: String; var short: String; var icon: String; var tint: Color
        var id: String { icon }
    }

    private var items: [Item] {
        let r = message.report
        var out: [Item] = []
        if let p = message.pgp.libelle { out.append(Item(long: p, short: "PGP", icon: "signature", tint: Theme.lavender)) }
        if r.htmlConverted { out.append(Item(long: "HTML converti", short: "HTML", icon: "chevron.left.forwardslash.chevron.right", tint: .secondary)) }
        if r.linksNeutralized > 0 {
            out.append(Item(long: "\(r.linksNeutralized) lien(s) neutralisé(s)", short: "\(r.linksNeutralized) lien(s)", icon: "link", tint: Theme.mist))
        }
        if r.attachmentsRejected > 0 { out.append(Item(long: "\(r.attachmentsRejected) PJ rejetée(s)", short: "\(r.attachmentsRejected) PJ", icon: "paperclip", tint: Theme.clay)) }
        if r.attachmentsQuarantined > 0 { out.append(Item(long: "\(r.attachmentsQuarantined) PJ en quarantaine", short: "\(r.attachmentsQuarantined) PJ", icon: "lock.doc", tint: Theme.ochre)) }
        if r.remoteResourcesBlocked > 0 && !compact {
            out.append(Item(long: "\(r.remoteResourcesBlocked) ressource(s) distante(s) bloquée(s)", short: "\(r.remoteResourcesBlocked) bloquée(s)", icon: "eye.slash", tint: .secondary))
        }
        if !r.phishingWarnings.isEmpty { out.append(Item(long: "Prudence", short: "Prudence", icon: "exclamationmark.triangle.fill", tint: Theme.ochre)) }
        return out
    }

    var body: some View {
        let list = items
        // Le libellé se raccourcit si la place manque, sans jamais passer à la ligne.
        ViewThatFits(in: .horizontal) {
            if !compact { row(list) { $0.long } }
            row(list) { $0.short }
            HStack(spacing: 4) {
                ForEach(list) { i in
                    Image(systemName: i.icon).font(.caption2.weight(.semibold)).foregroundStyle(i.tint)
                        .padding(4).background(i.tint.opacity(0.08), in: Circle())
                        .help(i.long).accessibilityLabel(i.long)
                }
            }
        }
    }

    private func row(_ list: [Item], _ text: @escaping (Item) -> String) -> some View {
        HStack(spacing: 4) {
            ForEach(list) { i in Badge(text: text(i), systemImage: i.icon, tint: i.tint).help(i.long) }
        }
    }
}

struct Badge: View {
    var text: String
    var systemImage: String
    var tint: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption2.weight(.medium))
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.08), in: Capsule())
            .foregroundStyle(tint)
    }
}
