import SwiftUI
import AuthenticationServices
import TextuelKit
import MailCore
import ProtocolAdapters
import Storage

/// Préréglages de serveurs (TLS implicite uniquement : IMAP 993, SMTP 465).
struct ServerPreset: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var imap: String
    var smtp: String
    var note: String

    static let all: [ServerPreset] = [
        ServerPreset(name: "Autre", imap: "", smtp: "", note: ""),
        ServerPreset(name: "Gmail", imap: "imap.gmail.com", smtp: "smtp.gmail.com",
                     note: "Nécessite un mot de passe d’application (validation en deux étapes activée)."),
        ServerPreset(name: "Fastmail", imap: "imap.fastmail.com", smtp: "smtp.fastmail.com",
                     note: "Utilisez un mot de passe d’application Fastmail."),
        ServerPreset(name: "Infomaniak", imap: "mail.infomaniak.com", smtp: "mail.infomaniak.com", note: ""),
    ]
}

struct AddAccountView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var kind: AccountKind = .imapSMTP
    @State private var displayName = ""
    @State private var email = ""
    @State private var username = ""
    @State private var secret = ""
    @State private var useOAuthGoogle = false
    @State private var preset = ServerPreset.all[0]
    @State private var imapHost = ""
    @State private var imapPort = 993
    @State private var smtpHost = ""
    @State private var smtpPort = 465
    @State private var jmapURL = ""
    @State private var jmapBearer = false
    @State private var working = false
    @State private var error: String?
    @State private var oauthSession: OAuthSessionRunner?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Ajouter un compte").font(.title2.bold()).padding([.top, .horizontal])
            Form {
                Picker("Protocole", selection: $kind) {
                    ForEach(AccountKind.allCases, id: \.self) { Text($0.libelle).tag($0) }
                }
                .accessibilityIdentifier("addAccount.kind")
                TextField("Nom affiché", text: $displayName, prompt: Text("Prénom Nom"))
                TextField("Adresse e-mail", text: $email, prompt: Text("vous@exemple.fr"))
                    .accessibilityIdentifier("addAccount.email")
                    .onChange(of: email) { old, new in if username.isEmpty || username == old { username = new } }

                switch kind {
                case .imapSMTP: imapSection
                case .jmap: jmapSection
                case .microsoftGraph: graphSection
                }

                Section {
                    Label("Le mot de passe ou le jeton est stocké uniquement dans le trousseau macOS, jamais dans la base ni dans les journaux.",
                          systemImage: "key")
                    Label("Connexions en TLS implicite uniquement (IMAP 993, SMTP 465), certificats vérifiés. STARTTLS et les connexions en clair sont refusés.",
                          systemImage: "lock")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .formStyle(.grouped)

            HStack {
                if let error { Text(error).foregroundStyle(.red).font(.callout).lineLimit(3) }
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    Task { await submit() }
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Text(primaryLabel) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(working || !isValid)
                .accessibilityIdentifier("addAccount.submit")
            }
            .padding()
        }
        .frame(width: 560, height: 640)
    }

    private var primaryLabel: String {
        if kind == .microsoftGraph || (kind == .imapSMTP && useOAuthGoogle) { return "Se connecter…" }
        return "Ajouter et vérifier"
    }

    @ViewBuilder private var imapSection: some View {
        Section("Serveurs") {
            Picker("Fournisseur", selection: $preset) {
                ForEach(ServerPreset.all) { Text($0.name).tag($0) }
            }
            .onChange(of: preset) { _, p in
                if !p.imap.isEmpty { imapHost = p.imap; smtpHost = p.smtp; imapPort = 993; smtpPort = 465 }
            }
            if !preset.note.isEmpty { Text(preset.note).font(.caption).foregroundStyle(.secondary) }
            HStack {
                TextField("IMAP", text: $imapHost, prompt: Text("imap.exemple.fr"))
                TextField("Port", value: $imapPort, format: .number.grouping(.never)).frame(width: 70)
            }
            HStack {
                TextField("SMTP", text: $smtpHost, prompt: Text("smtp.exemple.fr"))
                TextField("Port", value: $smtpPort, format: .number.grouping(.never)).frame(width: 70)
            }
        }
        Section("Authentification") {
            TextField("Identifiant", text: $username)
            if preset.name == "Gmail" {
                Toggle("Se connecter avec Google (OAuth2)", isOn: $useOAuthGoogle)
                if useOAuthGoogle && (model.settings.googleOAuthClientID.isEmpty || model.settings.googleOAuthRedirectURI.isEmpty) {
                    Label("Aucun identifiant client Google n’est configuré (Réglages > Avancé). Sans lui, désactivez cette option et utilisez un mot de passe d’application Google.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.caption)
                }
            }
            if !useOAuthGoogle {
                SecureField("Mot de passe d’application", text: $secret)
                    .accessibilityIdentifier("addAccount.password")
            }
        }
    }

    @ViewBuilder private var jmapSection: some View {
        Section("JMAP") {
            TextField("URL de session ou domaine", text: $jmapURL, prompt: Text("https://api.fastmail.com/jmap/session"))
            TextField("Identifiant", text: $username)
            Toggle("Jeton d’API (Bearer)", isOn: $jmapBearer)
            SecureField(jmapBearer ? "Jeton d’API" : "Mot de passe d’application", text: $secret)
        }
    }

    @ViewBuilder private var graphSection: some View {
        Section("Microsoft 365") {
            Text("Connexion OAuth 2.0 avec PKCE dans une session de navigation éphémère. Le jeton de rafraîchissement est stocké dans le trousseau.")
                .font(.caption)
            if model.settings.microsoftOAuthClientID.isEmpty {
                Label("Aucun identifiant client Microsoft n’est configuré (Réglages > Avancé).", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption)
            }
        }
    }

    private var isValid: Bool {
        guard EmailAddress(address: email).estValide else { return false }
        switch kind {
        case .imapSMTP:
            return !imapHost.isEmpty && !smtpHost.isEmpty && !username.isEmpty && (useOAuthGoogle || !secret.isEmpty)
        case .jmap:
            return !jmapURL.isEmpty && !secret.isEmpty && (jmapBearer || !username.isEmpty)
        case .microsoftGraph:
            return true
        }
    }

    private func submit() async {
        working = true
        error = nil
        defer { working = false }
        let id = UUID()
        do {
            var account: Account
            var secretToStore: String? = secret
            switch kind {
            case .imapSMTP:
                account = Account(id: id, displayName: displayName, emailAddress: email, kind: .imapSMTP, username: username,
                                  auth: useOAuthGoogle ? .oauth2(provider: .google) : .appPassword,
                                  incoming: ServerEndpoint(host: imapHost.trimmingCharacters(in: .whitespaces), port: imapPort),
                                  outgoing: ServerEndpoint(host: smtpHost.trimmingCharacters(in: .whitespaces), port: smtpPort))
                if useOAuthGoogle {
                    try await runOAuth(.google, accountID: id)
                    secretToStore = nil
                }
            case .jmap:
                var raw = jmapURL.trimmingCharacters(in: .whitespaces)
                if !raw.lowercased().hasPrefix("https://") { raw = "https://" + raw }
                guard let url = URL(string: raw), url.scheme == "https" else { throw TextuelError.contenuRefuse("URL JMAP invalide (HTTPS requis)") }
                account = Account(id: id, displayName: displayName, emailAddress: email, kind: .jmap, username: username,
                                  auth: jmapBearer ? .bearerToken : .appPassword, jmapSessionURL: url)
            case .microsoftGraph:
                account = Account(id: id, displayName: displayName, emailAddress: email, kind: .microsoftGraph, username: email,
                                  auth: .oauth2(provider: .microsoft))
                try await runOAuth(.microsoft, accountID: id)
                secretToStore = nil
            }
            try await model.addAccount(account, secret: secretToStore)
            secret = ""
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Ajout impossible."
            try? KeychainSecretStore().remove(SecretKey.oauthTokens(id))
        }
    }

    /// Flux OAuth PKCE dans une session ASWebAuthenticationSession éphémère.
    private func runOAuth(_ provider: OAuthProviderID, accountID: UUID) async throws {
        let s = model.settings
        let config: OAuthConfiguration = provider == .google
            ? .google(clientID: s.googleOAuthClientID, redirectURI: s.googleOAuthRedirectURI)
            : .microsoft(clientID: s.microsoftOAuthClientID, redirectURI: s.microsoftOAuthRedirectURI)
        guard !config.clientID.isEmpty, let scheme = config.redirectScheme else {
            throw TextuelError.oauthNonConfigure(provider == .google ? "Google" : "Microsoft")
        }
        let client = OAuth2Client(config: config)
        let request = try client.authorizationRequest(loginHint: email)
        let runner = OAuthSessionRunner()
        oauthSession = runner
        let callback = try await runner.run(url: request.url, scheme: scheme)
        let code = try client.code(from: callback, expectedState: request.state)
        let tokens = try await client.exchange(code: code, verifier: request.verifier)
        let provider = OAuthTokenProvider(client: client, secrets: KeychainSecretStore(), accountID: accountID)
        try await provider.store(tokens)
    }
}

/// Enveloppe d'ASWebAuthenticationSession (session éphémère : aucun cookie partagé).
@MainActor
final class OAuthSessionRunner: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func run(url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let finish = Self.completionHandler(resuming: cont)
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme, completionHandler: finish)
            s.prefersEphemeralWebBrowserSession = true
            s.presentationContextProvider = self
            session = s
            if !s.start() { finish(nil, TextuelError.oauth("impossible d’ouvrir la session d’authentification")) }
        }
    }

    /// Gestionnaire de fin de session, volontairement non isolé :
    /// AuthenticationServices l'appelle sur une file XPC quelconque, jamais garantie principale.
    /// Une fermeture créée dans le contexte `@MainActor` hériterait de cette isolation,
    /// et Swift 6 arrêterait l'application à l'appel (vérification d'exécuteur).
    nonisolated static func completionHandler(resuming cont: CheckedContinuation<URL, Error>) -> @Sendable (URL?, Error?) -> Void {
        let once = OAuthResumeOnce()
        return { callback, error in
            guard once.claim() else { return }
            if let callback {
                cont.resume(returning: callback)
            } else if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin {
                cont.resume(throwing: TextuelError.annule)
            } else if let e = error as? TextuelError {
                cont.resume(throwing: e)
            } else {
                cont.resume(throwing: TextuelError.oauth("authentification interrompue"))
            }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor() }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor() }
        }
    }
}

/// Garantit qu'une continuation n'est reprise qu'une fois, quel que soit le fil appelant.
final class OAuthResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
