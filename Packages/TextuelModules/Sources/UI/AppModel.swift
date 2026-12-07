import Foundation
import SwiftUI
import AppKit
import TextuelKit
import MailCore
import Storage
import Sanitizer
import ProtocolAdapters

/// Élément de la barre latérale.
public enum SidebarItem: Hashable, Sendable {
    case mailbox(accountID: UUID, remoteID: String)
    case unread
    case flagged
    case withRejectedAttachments
    case quarantine
    case outbox
}

/// Brouillon en cours de rédaction : texte brut, sans aucun champ de pièce jointe.
public struct ComposerDraft: Equatable, Sendable {
    public var accountID: UUID?
    public var to = ""
    public var cc = ""
    public var bcc = ""
    public var subject = ""
    public var body = ""
    public var inReplyTo: String?
    public var references: [String] = []

    public init(accountID: UUID? = nil) { self.accountID = accountID }
}

public enum DetailMode: Equatable {
    case empty
    case reading(String)
    case composing
}

/// Demande d'ouverture d'un lien : toujours soumise à confirmation explicite.
public struct LinkOpenRequest: Identifiable, Equatable {
    public var id: String { url }
    public var url: String
    public var host: String
    public var warnings: [String]
}

/// Modèle principal de l'interface (MVVM).
@MainActor
@Observable
public final class AppModel {
    public let engine: MailEngine?
    public private(set) var settings = AppSettings()
    public var accounts: [Account] = []
    public var mailboxes: [UUID: [Mailbox]] = [:]
    public var selection: SidebarItem?
    public var messages: [MailMessage] = []
    public var selectedMessageID: String?
    public var detail: DetailMode = .empty
    public var draft = ComposerDraft()
    public var searchText = ""
    public var isSearching = false
    public var isLoading = false
    public var isOnline = true
    public var errorMessage: String?
    public var statusMessage: String?
    public var bodies: [String: String] = [:]
    /// Messages dont le « contrat de lecture » a été accepté pendant cette session.
    public var acceptedContracts: Set<String> = []
    public var linkToReveal: String?
    /// Liste de réputation locale (nil en test ou si le répertoire de données est indisponible).
    public var reputation: ReputationList?
    public var reputationStatus: ReputationList.Status?
    public var reputationUpdating = false
    public var linkToOpen: LinkOpenRequest?
    public var neutralizedSource: String?
    public var showAddAccount = false
    public var quarantine: [QuarantineEntry] = []
    public var outbox: [OutboxItem] = []
    /// Texte actuellement sélectionné dans la vue de lecture (pour « Révéler la destination »).
    public var selectedReaderText = ""
    public var searchFocusRequest = 0

    /// Mode démonstration (tests UI) : aucune connexion réseau.
    public var offlineDemo = false
    var demoSeed: (UUID, [RemoteMessage])?

    private let network = NetworkMonitor()
    private var timer: Timer?

    public init(engine: MailEngine?) {
        self.engine = engine
    }

    /// Construit le modèle de production (Keychain + base chiffrée dans Application Support).
    public static func production() -> AppModel {
        let secrets = KeychainSecretStore()
        do {
            let db = try MailDatabase.openDefault(secrets: secrets)
            let quarantine = try? QuarantineStore.openDefault(secrets: secrets, database: db)
            let settingsBox = SettingsBox(db.loadSettings())
            let factory = DefaultAdapterFactory(secrets: secrets, settings: { settingsBox.value })
            let engine = MailEngine(database: db, quarantine: quarantine, secrets: secrets, factory: factory)
            let model = AppModel(engine: engine)
            model.settingsBox = settingsBox
            model.reputation = try? ReputationList(directory: DataDirectory.url())
            return model
        } catch {
            let model = AppModel(engine: nil)
            model.errorMessage = "Impossible d’ouvrir la base locale : \(error.localizedDescription)"
            return model
        }
    }

    var settingsBox = SettingsBox(AppSettings())

    // MARK: Démarrage

    public func start() async {
        guard let engine else { return }
        if let seed = demoSeed {
            _ = try? await engine.ingest(seed.1, account: seed.0)
            demoSeed = nil
        }
        settings = await engine.currentSettings()
        settingsBox.value = settings
        await reloadAccounts()
        if selection == nil, let first = accounts.first,
           let inbox = mailboxes[first.id]?.first(where: { $0.role == .inbox }) ?? mailboxes[first.id]?.first {
            selection = .mailbox(accountID: first.id, remoteID: inbox.remoteID)
        }
        await loadMessages()
        if offlineDemo { return }
        network.start { [weak self] online in
            Task { @MainActor in
                self?.isOnline = online
                if online { await self?.engine?.processOutbox() }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.periodic() }
        }
        await refreshAll()
    }

    private var tick = 0
    private func periodic() async {
        tick += 1
        await engine?.processOutbox()
        outbox = (try? await engine?.outbox()) ?? outbox
        if tick % 5 == 0 { await refreshAll(silent: true) }
    }

    public func reloadAccounts() async {
        guard let engine else { return }
        do {
            accounts = try await engine.accounts()
            var boxes: [UUID: [Mailbox]] = [:]
            for a in accounts { boxes[a.id] = try await engine.mailboxes(a.id) }
            mailboxes = boxes
            quarantine = try await engine.quarantineEntries()
            outbox = try await engine.outbox()
        } catch { report(error) }
    }

    // MARK: Synchronisation

    /// Relève le courrier de tous les comptes.
    public func refreshAll(silent: Bool = false) async {
        guard let engine, isOnline else {
            if !silent && !isOnline { statusMessage = "Hors ligne : relève impossible." }
            return
        }
        // Une relève est déjà en cours (première relève d'un compte, relève périodique) : pas de doublon.
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        var total = 0
        for a in accounts {
            do {
                mailboxes[a.id] = try await engine.refreshMailboxes(a)
                total += try await engine.syncAll(a)
            } catch {
                if !silent { report(error, context: a.displayName) }
            }
        }
        await reloadAccounts()
        await loadMessages()
        if !silent { statusMessage = total == 0 ? "Aucun nouveau message." : "\(total) nouveau(x) message(s)." }
    }

    public func loadMessages() async {
        guard let engine else { return }
        do {
            switch selection {
            case .mailbox(let accountID, let remoteID):
                messages = try await onDatabase(engine) { try $0.messages(account: accountID, mailbox: remoteID) }
            case .unread:
                messages = try await onDatabase(engine) { try $0.allMessages() }.filter { !$0.flags.seen }
            case .flagged:
                messages = try await onDatabase(engine) { try $0.allMessages() }.filter { $0.flags.flagged }
            case .withRejectedAttachments:
                messages = try await onDatabase(engine) { try $0.allMessages() }.filter { !$0.report.attachments.isEmpty }
            case .quarantine:
                quarantine = try await engine.quarantineEntries()
                messages = []
            case .outbox:
                outbox = try await engine.outbox()
                messages = []
            case nil:
                messages = []
            }
            if !searchText.isEmpty { await search() }
        } catch { report(error) }
    }

    /// Les lectures de la base (déchiffrement) s'exécutent hors du fil principal.
    private func onDatabase<T: Sendable>(_ engine: MailEngine, _ body: @escaping @Sendable (MailDatabase) throws -> T) async throws -> T {
        let db = engine.database
        return try await Task.detached(priority: .userInitiated) { try body(db) }.value
    }

    public func select(_ item: SidebarItem?) async {
        selection = item
        selectedMessageID = nil
        if case .composing = detail {} else { detail = .empty }
        await loadMessages()
        // Dossier virtuel (Gmail « Tous les messages »…) : jamais relevé en arrière-plan,
        // seulement à l'ouverture, pour ne pas dupliquer tout le courrier.
        if case .mailbox(let a, let r) = item,
           let box = mailboxes[a]?.first(where: { $0.remoteID == r }), box.role == .all {
            await syncOnDemand(box)
        }
    }

    /// Relève ponctuelle d'un dossier virtuel, à la demande.
    func syncOnDemand(_ box: Mailbox) async {
        guard let engine, isOnline, !isLoading,
              let account = accounts.first(where: { $0.id == box.accountID }) else { return }
        isLoading = true
        defer { isLoading = false }
        statusMessage = "Relève de « \(box.name) »…"
        do {
            let n = try await engine.sync(account, mailbox: box)
            statusMessage = n == 0 ? nil : "\(n) message(s) dans « \(box.name) »."
        } catch { report(error, context: box.name) }
        if selection == .mailbox(accountID: box.accountID, remoteID: box.remoteID) { await loadMessages() }
    }

    // MARK: Lecture

    public var selectedMessage: MailMessage? {
        guard case .reading(let id) = detail else { return nil }
        return messages.first { $0.id == id }
    }

    public func open(_ id: String?) async {
        selectedMessageID = id
        guard let id, let m = messages.first(where: { $0.id == id }) else {
            if case .reading = detail { detail = .empty }
            return
        }
        detail = .reading(id)
        selectedReaderText = ""
        if !settings.readingContract { acceptedContracts.insert(id) }
        if bodies[id] == nil, let engine {
            do { bodies[id] = try await engine.body(for: m) } catch { report(error) }
        }
        if !m.flags.seen, acceptedContracts.contains(id) { await setSeen(m, true) }
    }

    public func acceptContract(for m: MailMessage) async {
        acceptedContracts.insert(m.id)
        if !m.flags.seen { await setSeen(m, true) }
    }

    public func setSeen(_ m: MailMessage, _ seen: Bool) async {
        do {
            try await engine?.setSeen(m, seen)
            if let i = messages.firstIndex(where: { $0.id == m.id }) { messages[i].flags.seen = seen }
        } catch { report(error) }
    }

    public func toggleFlag(_ m: MailMessage) async {
        do {
            try await engine?.setFlagged(m, !m.flags.flagged)
            if let i = messages.firstIndex(where: { $0.id == m.id }) { messages[i].flags.flagged.toggle() }
        } catch { report(error) }
    }

    public func delete(_ m: MailMessage) async {
        do {
            try await engine?.delete(m)
            messages.removeAll { $0.id == m.id }
            bodies[m.id] = nil
            detail = .empty
            selectedMessageID = nil
        } catch { report(error) }
    }

    public func showSource(_ m: MailMessage) async {
        do { neutralizedSource = try await engine?.neutralizedSource(for: m) } catch { report(error) }
    }

    // MARK: Recherche

    public func search() async {
        guard let engine else { return }
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { isSearching = false; await loadMessages(); return }
        isSearching = true
        do {
            var mailbox: Mailbox?
            var account: UUID?
            if case .mailbox(let a, let r) = selection {
                account = a
                mailbox = mailboxes[a]?.first { $0.remoteID == r }
            }
            messages = try await engine.search(q, account: account, mailbox: mailbox, remote: isOnline && mailbox != nil)
        } catch { report(error) }
    }

    /// Recherche globale (tous comptes, tous dossiers).
    public func globalSearch() async {
        guard let engine else { return }
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        do { messages = try await engine.search(q) } catch { report(error) }
    }

    // MARK: Rédaction

    public var defaultAccountID: UUID? {
        if case .mailbox(let a, _) = selection { return a }
        return accounts.first?.id
    }

    public func newMessage() {
        draft = ComposerDraft(accountID: defaultAccountID)
        detail = .composing
    }

    public func reply(all: Bool) {
        guard let m = selectedMessage ?? messages.first(where: { $0.id == selectedMessageID }) else { return }
        var d = ComposerDraft(accountID: m.accountID)
        let me = accounts.first { $0.id == m.accountID }?.emailAddress.lowercased()
        let primary = m.replyTo.isEmpty ? [m.from].compactMap { $0 } : m.replyTo
        d.to = primary.map(\.affichage).joined(separator: ", ")
        if all {
            let others = (m.to + m.cc).filter { $0.address.lowercased() != me && !primary.contains($0) }
            d.cc = others.map(\.affichage).joined(separator: ", ")
        }
        d.subject = m.subject.lowercased().hasPrefix("re:") ? m.subject : "Re: \(m.subject)"
        let body = bodies[m.id] ?? ""
        let quoted = body.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        let date = m.date.formatted(date: .long, time: .shortened)
        d.body = "\n\nLe \(date), \(m.from?.affichage ?? "l’expéditeur") a écrit :\n\(quoted)\n"
        d.inReplyTo = m.messageIDHeader
        d.references = (m.messageIDHeader.map { [$0] } ?? [])
        draft = d
        detail = .composing
    }

    public func cancelDraft() {
        draft = ComposerDraft()
        detail = selectedMessageID.map { .reading($0) } ?? .empty
    }

    /// Valide et met en file d'envoi. Renvoie un message d'erreur en français, ou nil.
    public func send() async -> String? {
        guard let engine else { return "Moteur indisponible." }
        guard let accountID = draft.accountID, let account = accounts.first(where: { $0.id == accountID }) else {
            return "Choisissez un compte d’envoi."
        }
        let to = EmailAddress.parseList(draft.to)
        let cc = EmailAddress.parseList(draft.cc)
        let bcc = EmailAddress.parseList(draft.bcc)
        if to.isEmpty && cc.isEmpty && bcc.isEmpty { return "Ajoutez au moins un destinataire." }
        if let bad = (to + cc + bcc).first(where: { !$0.estValide }) { return "Adresse invalide : \(bad.address)" }
        let msg = OutgoingMessage(accountID: accountID,
                                  from: EmailAddress(name: account.displayName, address: account.emailAddress),
                                  to: to, cc: cc, bcc: bcc, subject: draft.subject, body: draft.body,
                                  inReplyTo: draft.inReplyTo, references: draft.references)
        do {
            try await engine.enqueue(msg)
            outbox = try await engine.outbox()
            let pending = outbox.contains { $0.id == msg.id }
            statusMessage = pending ? "Message placé dans la file d’envoi." : "Message envoyé."
            draft = ComposerDraft()
            detail = .empty
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "Envoi impossible."
        }
    }

    // MARK: Liens

    public func requestReveal(_ link: String) {
        linkToReveal = link
    }

    /// « Révéler la destination » sur le texte sélectionné (Cmd+K).
    public func revealSelection() {
        let sel = selectedReaderText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = selectedMessage {
            if let link = m.links.first(where: { sel.contains($0.url) || $0.url.contains(sel) && !sel.isEmpty }) {
                linkToReveal = link.url
                return
            }
            if sel.isEmpty, let first = m.links.first { linkToReveal = first.url; return }
        }
        if !sel.isEmpty, LinkResolver.validatedURL(sel) != nil { linkToReveal = sel }
    }

    public func resolver() -> LinkResolver { LinkResolver(settings: settings) }

    /// Première étape d'ouverture : préparer la confirmation. Rien n'est ouvert ici.
    public func requestOpen(_ url: String) {
        guard let u = LinkResolver.validatedURL(url), let host = u.host?.lowercased() else {
            errorMessage = "Lien non ouvrable : seuls http et https sont acceptés."
            return
        }
        if settings.isBlocked(host: host) {
            errorMessage = TextuelError.domaineBloque(host).errorDescription
            return
        }
        linkToOpen = LinkOpenRequest(url: u.absoluteString, host: host, warnings: LinkAnalyzer.analyze(u.absoluteString).warnings)
    }

    /// Seconde étape : ouverture dans le navigateur, uniquement après confirmation explicite.
    public func confirmOpen(_ request: LinkOpenRequest) {
        linkToOpen = nil
        guard let url = URL(string: request.url), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Réputation des liens (comparaison locale)

    public func loadReputationStatus() async {
        reputationStatus = await reputation?.currentStatus()
    }

    /// Télécharge la liste publique ; aucune URL consultée n'est transmise.
    public func updateReputationList() async {
        guard let reputation, !reputationUpdating else { return }
        reputationUpdating = true
        defer { reputationUpdating = false }
        do {
            reputationStatus = try await reputation.update()
        } catch { report(error, context: "Liste de réputation") }
    }

    /// Vérifie localement des domaines. Nil si l'option est désactivée ou la liste indisponible.
    public func checkReputation(hosts: [String]) async throws -> ReputationList.Verdict? {
        guard settings.reputationCheckEnabled, let reputation else { return nil }
        let verdict = try await reputation.check(hosts: hosts)
        reputationStatus = verdict.status
        return verdict
    }

    public func blockDomain(_ host: String) async {
        var s = settings
        if !s.blockedDomains.contains(host) { s.blockedDomains.append(host) }
        await updateSettings(s)
        statusMessage = "Domaine bloqué : \(host)"
    }

    // MARK: Réglages et comptes

    /// File d'enregistrement : les réglages sont appliqués tout de suite en mémoire,
    /// puis persistés dans l'ordre des modifications (aucune saisie perdue ni écrasée
    /// par un enregistrement plus ancien).
    private var settingsSave: Task<Void, Never>?

    public func updateSettings(_ new: AppSettings) async {
        settings = new
        settingsBox.value = new
        if new.bunkerMode { bodies = bodies.filter { $0.key == selectedMessageID } }
        let prior = settingsSave
        let engine = self.engine
        let task = Task { @MainActor [weak self] in
            await prior?.value
            do { try await engine?.updateSettings(new) } catch { self?.report(error) }
        }
        settingsSave = task
        await task.value
    }

    /// Modifie un réglage de façon synchrone (liaisons SwiftUI) puis le persiste.
    public func setSetting<T>(_ keyPath: WritableKeyPath<AppSettings, T>, _ value: T) {
        var s = settings
        s[keyPath: keyPath] = value
        settings = s
        settingsBox.value = s
        Task { await updateSettings(s) }
    }

    public func addAccount(_ account: Account, secret: String?) async throws {
        guard let engine else { throw TextuelError.baseDeDonnees("indisponible") }
        try await engine.addAccount(account, secret: secret)
        await reloadAccounts()
        if let inbox = mailboxes[account.id]?.first(where: { $0.role == .inbox }) {
            await select(.mailbox(accountID: account.id, remoteID: inbox.remoteID))
        }
        // La connexion est vérifiée et les dossiers enregistrés : la fenêtre d'ajout peut se fermer.
        // La première relève (potentiellement longue) se poursuit en arrière-plan.
        initialSync = Task { [weak self] in await self?.initialSync(of: account) }
    }

    /// Tâche de première relève d'un compte ajouté (exposée pour les tests).
    var initialSync: Task<Void, Never>?

    /// Première relève : la boîte de réception d'abord, affichée dès qu'elle est prête, puis les autres dossiers.
    private func initialSync(of account: Account) async {
        guard let engine, isOnline else { return }
        while isLoading { try? await Task.sleep(nanoseconds: 200_000_000) }
        isLoading = true
        defer { isLoading = false }
        let name = account.displayName.isEmpty ? account.emailAddress : account.displayName
        statusMessage = "Première relève de \(name)…"
        var total = 0
        do {
            let boxes = mailboxes[account.id] ?? []
            if let inbox = boxes.first(where: { $0.role == .inbox }) {
                total += try await engine.sync(account, mailbox: inbox)
                await reloadAccounts()
                await loadMessages()
            }
            total += try await engine.syncAll(account)
        } catch {
            report(error, context: name)
        }
        await reloadAccounts()
        await loadMessages()
        statusMessage = "\(name) : \(total) message(s) relevé(s)."
    }

    public func removeAccount(_ id: UUID) async {
        do {
            try await engine?.removeAccount(id)
            if case .mailbox(let a, _) = selection, a == id { selection = nil }
            await reloadAccounts()
            await loadMessages()
        } catch { report(error) }
    }

    public func deleteQuarantined(_ id: UUID) async {
        do {
            try await engine?.deleteQuarantined(id)
            quarantine = try await engine?.quarantineEntries() ?? []
        } catch { report(error) }
    }

    public func retryOutbox(_ id: UUID) async {
        do {
            try await engine?.retry(id)
            outbox = try await engine?.outbox() ?? []
        } catch { report(error) }
    }

    public func removeOutbox(_ id: UUID) async {
        do {
            try await engine?.removeFromOutbox(id)
            outbox = try await engine?.outbox() ?? []
        } catch { report(error) }
    }

    public func report(_ error: Error, context: String? = nil) {
        let text = (error as? LocalizedError)?.errorDescription ?? "Erreur inattendue."
        errorMessage = context.map { "\($0) : \(text)" } ?? text
        SecureLog.error("Erreur affichée à l’utilisateur")
    }

    public func shutdown() async {
        timer?.invalidate()
        network.stop()
        bodies.removeAll()
        await engine?.closeAll()
    }
}

/// Boîte partagée pour fournir les réglages courants aux adaptateurs (OAuth).
final class SettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: AppSettings
    init(_ v: AppSettings) { _value = v }
    var value: AppSettings {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
