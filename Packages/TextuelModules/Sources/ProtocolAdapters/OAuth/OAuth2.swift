import Foundation
import TextuelKit
import Crypto

/// Configuration OAuth 2.0 (client public, PKCE obligatoire, aucun secret client).
public struct OAuthConfiguration: Sendable, Hashable {
    public var provider: OAuthProviderID
    public var authorizationEndpoint: URL
    public var tokenEndpoint: URL
    public var clientID: String
    public var redirectURI: String
    public var scopes: [String]

    public init(provider: OAuthProviderID, authorizationEndpoint: URL, tokenEndpoint: URL,
                clientID: String, redirectURI: String, scopes: [String]) {
        self.provider = provider
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.scopes = scopes
    }

    /// Google (IMAP/SMTP via XOAUTH2). L'identifiant client et l'URI de redirection
    /// doivent être enregistrés par l'éditeur dans la console Google Cloud.
    public static func google(clientID: String, redirectURI: String) -> OAuthConfiguration {
        OAuthConfiguration(provider: .google,
                           authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
                           tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!,
                           clientID: clientID, redirectURI: redirectURI,
                           scopes: ["https://mail.google.com/"])
    }

    /// Microsoft 365 (Graph). Application à enregistrer dans Microsoft Entra ID.
    public static func microsoft(clientID: String, redirectURI: String) -> OAuthConfiguration {
        OAuthConfiguration(provider: .microsoft,
                           authorizationEndpoint: URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize")!,
                           tokenEndpoint: URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/token")!,
                           clientID: clientID, redirectURI: redirectURI,
                           scopes: ["offline_access", "Mail.ReadWrite", "Mail.Send", "User.Read"])
    }

    public var redirectScheme: String? { URL(string: redirectURI)?.scheme }
}

public struct OAuthTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date

    public init(accessToken: String, refreshToken: String?, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

/// Requête d'autorisation PKCE (RFC 7636).
public struct PKCERequest: Sendable {
    public var url: URL
    public var verifier: String
    public var state: String
}

public struct OAuth2Client: Sendable {
    public let config: OAuthConfiguration
    let http: HTTPClient

    public init(config: OAuthConfiguration, http: HTTPClient = HTTPClient()) {
        self.config = config
        self.http = http
    }

    public func authorizationRequest(loginHint: String? = nil) throws -> PKCERequest {
        guard !config.clientID.isEmpty else { throw TextuelError.oauthNonConfigure(config.provider.rawValue) }
        let verifier = RandomBytes.base64URL(RandomBytes.make(32))
        let state = RandomBytes.base64URL(RandomBytes.make(16))
        var c = URLComponents(url: config.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: config.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: RandomBytes.sha256Base64URL(verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        if config.provider == .google {
            items.append(URLQueryItem(name: "access_type", value: "offline"))
            items.append(URLQueryItem(name: "prompt", value: "consent"))
        }
        if let loginHint { items.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        c.queryItems = items
        return PKCERequest(url: c.url!, verifier: verifier, state: state)
    }

    /// Extrait le code de l'URL de redirection, en vérifiant `state`.
    public func code(from callback: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let err = items.first(where: { $0.name == "error" })?.value { throw TextuelError.oauth(err) }
        guard items.first(where: { $0.name == "state" })?.value == expectedState else {
            throw TextuelError.oauth("paramètre state invalide")
        }
        guard let code = items.first(where: { $0.name == "code" })?.value else { throw TextuelError.oauth("code absent") }
        return code
    }

    public func exchange(code: String, verifier: String, now: Date = Date()) async throws -> OAuthTokens {
        try await tokenRequest([
            "grant_type": "authorization_code", "code": code, "redirect_uri": config.redirectURI,
            "client_id": config.clientID, "code_verifier": verifier,
        ], previousRefresh: nil, now: now)
    }

    public func refresh(_ refreshToken: String, now: Date = Date()) async throws -> OAuthTokens {
        try await tokenRequest([
            "grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": config.clientID,
        ], previousRefresh: refreshToken, now: now)
    }

    private func tokenRequest(_ form: [String: String], previousRefresh: String?, now: Date) async throws -> OAuthTokens {
        var req = URLRequest(url: config.tokenEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        req.httpBody = Data(form.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
        let (data, http) = try await http.send(req)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200..<300).contains(http.statusCode), let access = obj["access_token"] as? String else {
            let err = obj["error"] as? String ?? "HTTP \(http.statusCode)"
            throw TextuelError.oauth(err)
        }
        let expires = (obj["expires_in"] as? Double) ?? (obj["expires_in"] as? Int).map(Double.init) ?? 3600
        // Certains fournisseurs ne renvoient pas de nouveau refresh token : on conserve l'ancien.
        let refresh = (obj["refresh_token"] as? String) ?? previousRefresh
        return OAuthTokens(accessToken: access, refreshToken: refresh, expiresAt: now.addingTimeInterval(expires))
    }
}

/// Fournit un jeton d'accès valide, rafraîchi si nécessaire, persisté dans le Keychain.
public actor OAuthTokenProvider {
    private let client: OAuth2Client
    private let secrets: SecretStore
    private let key: String
    private let clock: Clock

    public init(client: OAuth2Client, secrets: SecretStore, accountID: UUID, clock: Clock = SystemClock()) {
        self.client = client
        self.secrets = secrets
        self.key = SecretKey.oauthTokens(accountID)
        self.clock = clock
    }

    public func store(_ tokens: OAuthTokens) throws {
        try secrets.set(JSONEncoder().encode(tokens), for: key)
    }

    public func validAccessToken() async throws -> String {
        guard let data = try secrets.get(key), let tokens = try? JSONDecoder().decode(OAuthTokens.self, from: data) else {
            throw TextuelError.secretIntrouvable
        }
        if tokens.expiresAt.timeIntervalSince(clock.now()) > 60 { return tokens.accessToken }
        guard let refresh = tokens.refreshToken else { throw TextuelError.authentificationEchouee }
        SecureLog.info("OAuth : rafraîchissement du jeton")
        let fresh = try await client.refresh(refresh, now: clock.now())
        try store(fresh)
        return fresh.accessToken
    }
}
