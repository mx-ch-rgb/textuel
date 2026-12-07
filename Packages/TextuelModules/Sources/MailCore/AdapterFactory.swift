import Foundation
import TextuelKit
import ProtocolAdapters

/// Construit l'adaptateur de protocole adapté à un compte. Le domaine ne connaît
/// que `MailStore` et `MailTransport`.
public protocol AdapterFactory: Sendable {
    func store(for account: Account) throws -> MailStore
    func transport(for account: Account) throws -> MailTransport
}

public struct DefaultAdapterFactory: AdapterFactory {
    private let secrets: SecretStore
    private let settings: @Sendable () -> AppSettings

    public init(secrets: SecretStore, settings: @escaping @Sendable () -> AppSettings) {
        self.secrets = secrets
        self.settings = settings
    }

    public func oauthConfiguration(_ provider: OAuthProviderID) -> OAuthConfiguration {
        let s = settings()
        switch provider {
        case .google: return .google(clientID: s.googleOAuthClientID, redirectURI: s.googleOAuthRedirectURI)
        case .microsoft: return .microsoft(clientID: s.microsoftOAuthClientID, redirectURI: s.microsoftOAuthRedirectURI)
        }
    }

    private func tokenProvider(_ account: Account, _ provider: OAuthProviderID) -> OAuthTokenProvider {
        OAuthTokenProvider(client: OAuth2Client(config: oauthConfiguration(provider)), secrets: secrets, accountID: account.id)
    }

    public func store(for account: Account) throws -> MailStore {
        switch account.kind {
        case .imapSMTP:
            guard let endpoint = account.incoming else { throw TextuelError.nonPrisEnCharge("serveur IMAP manquant") }
            let creds = imapCredentials(account)
            return IMAPMailStore(accountID: account.id, endpoint: endpoint, credentials: creds)
        case .jmap:
            guard let url = account.jmapSessionURL else { throw TextuelError.nonPrisEnCharge("URL JMAP manquante") }
            return JMAPMailStore(accountID: account.id, sessionURL: url, auth: jmapAuth(account))
        case .microsoftGraph:
            let tp = tokenProvider(account, .microsoft)
            return GraphMailStore(accountID: account.id, token: { try await tp.validAccessToken() })
        }
    }

    public func transport(for account: Account) throws -> MailTransport {
        switch account.kind {
        case .imapSMTP:
            guard let endpoint = account.outgoing else { throw TextuelError.nonPrisEnCharge("serveur SMTP manquant") }
            let user = account.username
            let secrets = self.secrets
            switch account.auth {
            case .oauth2(let provider):
                let tp = tokenProvider(account, provider)
                return SMTPTransport(endpoint: endpoint, credentials: { .xoauth2(user: user, accessToken: try await tp.validAccessToken()) })
            default:
                let id = account.id
                return SMTPTransport(endpoint: endpoint, credentials: {
                    guard let p = try secrets.getString(SecretKey.password(id)) else { throw TextuelError.secretIntrouvable }
                    return .password(user: user, password: p)
                })
            }
        case .jmap:
            guard let url = account.jmapSessionURL else { throw TextuelError.nonPrisEnCharge("URL JMAP manquante") }
            return JMAPMailStore(accountID: account.id, sessionURL: url, auth: jmapAuth(account))
        case .microsoftGraph:
            let tp = tokenProvider(account, .microsoft)
            return GraphMailStore(accountID: account.id, token: { try await tp.validAccessToken() })
        }
    }

    private func imapCredentials(_ account: Account) -> IMAPCredentialProvider {
        let user = account.username
        switch account.auth {
        case .oauth2(let provider):
            let tp = tokenProvider(account, provider)
            return { .xoauth2(user: user, accessToken: try await tp.validAccessToken()) }
        default:
            let secrets = self.secrets
            let id = account.id
            return {
                guard let p = try secrets.getString(SecretKey.password(id)) else { throw TextuelError.secretIntrouvable }
                return .password(user: user, password: p)
            }
        }
    }

    private func jmapAuth(_ account: Account) -> JMAPAuthProvider {
        let secrets = self.secrets
        let id = account.id
        let user = account.username
        switch account.auth {
        case .bearerToken:
            return {
                guard let t = try secrets.getString(SecretKey.bearer(id)) else { throw TextuelError.secretIntrouvable }
                return .bearer(t)
            }
        case .oauth2(let provider):
            let tp = tokenProvider(account, provider)
            return { .bearer(try await tp.validAccessToken()) }
        case .appPassword:
            return {
                guard let p = try secrets.getString(SecretKey.password(id)) else { throw TextuelError.secretIntrouvable }
                return .basic(user: user, password: p)
            }
        }
    }
}
