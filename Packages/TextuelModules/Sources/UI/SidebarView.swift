import SwiftUI
import TextuelKit

struct SidebarView: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.selection }, set: { item in Task { await model.select(item) } })) {
            ForEach(model.accounts) { account in
                Section {
                    ForEach(model.mailboxes[account.id] ?? []) { box in
                        Label {
                            HStack {
                                Text(box.name)
                                Spacer()
                                if box.unreadCount > 0 {
                                    CountPill(count: box.unreadCount)
                                        .accessibilityLabel("\(box.unreadCount) non lus")
                                }
                            }
                        } icon: {
                            Image(systemName: icon(box.role)).foregroundStyle(tint(box.role))
                        }
                        .tag(SidebarItem.mailbox(accountID: account.id, remoteID: box.remoteID))
                        .accessibilityLabel("\(box.name), dossier de \(account.displayName)")
                    }
                } header: {
                    HStack(spacing: 7) {
                        AvatarView(name: account.displayName, address: account.emailAddress, size: 18)
                        Text(account.displayName.isEmpty ? account.emailAddress : account.displayName)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }

            Section("Filtres") {
                Label { Text("Non lus") } icon: { Image(systemName: "envelope.badge").foregroundStyle(.secondary) }
                    .tag(SidebarItem.unread)
                Label { Text("Favoris") } icon: { Image(systemName: "flag").foregroundStyle(.secondary) }
                    .tag(SidebarItem.flagged)
                Label { Text("PGP détecté") } icon: { Image(systemName: "signature").foregroundStyle(.secondary) }
                    .tag(SidebarItem.pgp)
                Label { Text("Pièces jointes bloquées") } icon: { Image(systemName: "paperclip.badge.ellipsis").foregroundStyle(.secondary) }
                    .tag(SidebarItem.withRejectedAttachments)
            }

            Section("Sécurité") {
                Label {
                    HStack {
                        Text("Quarantaine")
                        Spacer()
                        if !model.quarantine.isEmpty { CountPill(count: model.quarantine.count, tint: Theme.ochre) }
                    }
                } icon: { Image(systemName: "lock.doc").foregroundStyle(.secondary) }
                    .tag(SidebarItem.quarantine)
                Label {
                    HStack {
                        Text("File d’envoi")
                        Spacer()
                        if !model.outbox.isEmpty { CountPill(count: model.outbox.count) }
                    }
                } icon: { Image(systemName: "tray.and.arrow.up").foregroundStyle(.secondary) }
                    .tag(SidebarItem.outbox)
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("sidebar")
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    TextCaret(height: 11)
                    Text(model.settings.bunkerMode ? "Mode bunker actif" : "Texte brut uniquement")
                        .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                }
                Button { model.showAddAccount = true } label: {
                    Label("Ajouter un compte", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .secondaryGlassButton()
                .controlSize(.regular)
                .accessibilityIdentifier("sidebar.addAccount")
            }
            .padding(12)
        }
    }

    private func icon(_ role: MailboxRole) -> String {
        switch role {
        case .inbox: return "tray"
        case .sent: return "paperplane"
        case .drafts: return "doc"
        case .trash: return "trash"
        case .junk: return "xmark.bin"
        case .archive: return "archivebox"
        case .other: return "folder"
        case .all: return "tray.full"
        }
    }

    private func tint(_ role: MailboxRole) -> Color {
        switch role {
        case .inbox: return Theme.accent
        default: return .secondary
        }
    }
}
