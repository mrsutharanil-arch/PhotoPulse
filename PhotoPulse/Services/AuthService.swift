import Foundation
import AuthenticationServices
import CryptoKit
import UIKit

enum GooglePhotosScope {
    static let profile = "openid email profile"
    static let pickerReadonly = "https://www.googleapis.com/auth/photospicker.mediaitems.readonly"
    static let libraryAppendOnly = "https://www.googleapis.com/auth/photoslibrary.appendonly"
    static let libraryReadAppCreated = "https://www.googleapis.com/auth/photoslibrary.readonly.appcreateddata"
    static let libraryEditAppCreated = "https://www.googleapis.com/auth/photoslibrary.edit.appcreateddata"

    static let allAppScopes: [String] = [
        "openid",
        "email",
        "profile",
        pickerReadonly,
        libraryAppendOnly,
        libraryReadAppCreated,
        libraryEditAppCreated
    ]
}

actor AuthService {
    static let shared = AuthService()

    private let keychain = KeychainStore.shared
    private let redirectURI = "com.photopulse.app:/oauth2redirect"
    private let callbackScheme = "com.photopulse.app"
    private let authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    private let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    private let revokeEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!

    private var refreshTasks: [NamespaceType: Task<String, Error>] = [:]
    private var activePresentationAnchor: ASPresentationAnchor?

    func setGoogleClientID(_ clientId: String) throws {
        try keychain.saveData(Data(clientId.utf8), account: "config.googleClientId")
    }

    func googleClientID() -> String? {
        guard let data = try? keychain.loadData(account: "config.googleClientId") else { return nil }
        let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (str?.isEmpty == false) ? str : nil
    }

    func savedSession(for namespace: NamespaceType) -> OAuthAccountSession? {
        try? keychain.loadCodable(OAuthAccountSession.self, account: "oauth.session.\(namespace.rawValue)")
    }

    func signInDemo(namespace: NamespaceType, email: String? = nil) throws -> OAuthAccountSession {
        let resolvedEmail = email ?? (namespace == .office ? "alex.chen@acme-corp.com" : "alex.chen@gmail.com")
        let session = OAuthAccountSession(
            accountId: "demo-\(namespace.rawValue)",
            email: resolvedEmail,
            displayName: namespace == .office ? "Alex Chen (Enterprise SSO)" : "Alex Chen",
            namespace: namespace,
            providerName: namespace == .office ? "Enterprise OIDC + Workspace" : "Google Photos (Sandbox)",
            grantedScopes: GooglePhotosScope.allAppScopes,
            accessToken: "demo_access_token_\(UUID().uuidString)",
            refreshToken: "demo_refresh_token_\(UUID().uuidString)",
            expiresAt: Date().addingTimeInterval(3600 * 24),
            isDemoSession: true
        )
        try keychain.saveCodable(session, account: "oauth.session.\(namespace.rawValue)", requireUnlocked: namespace == .office)
        return session
    }

    func signInWithGoogleOAuth(
        namespace: NamespaceType,
        scopes: [String] = GooglePhotosScope.allAppScopes,
        enterpriseDomainHint: String? = nil
    ) async throws -> OAuthAccountSession {
        guard let clientId = googleClientID() else {
            return try signInDemo(namespace: namespace)
        }

        let codeVerifier = Self.generateCodeVerifier()
        let codeChallenge = Self.codeChallenge(for: codeVerifier)
        let state = UUID().uuidString

        var components = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "include_granted_scopes", value: "true")
        ]
        if let enterpriseDomainHint, !enterpriseDomainHint.isEmpty {
            queryItems.append(URLQueryItem(name: "hd", value: enterpriseDomainHint))
        }
        components.queryItems = queryItems

        let callbackURL = try await startWebAuthSession(url: components.url!, scheme: callbackScheme)
        let callbackItems = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []

        if let errorParam = callbackItems.first(where: { $0.name == "error" })?.value {
            throw PhotoPulseError.unauthorized(errorParam)
        }
        guard callbackItems.first(where: { $0.name == "state" })?.value == state,
              let authCode = callbackItems.first(where: { $0.name == "code" })?.value else {
            throw PhotoPulseError.unauthorized("Invalid OAuth state or missing authorization code")
        }

        let tokenResponse = try await exchangeCodeForTokens(
            code: authCode,
            clientId: clientId,
            codeVerifier: codeVerifier
        )

        let session = OAuthAccountSession(
            accountId: UUID().uuidString,
            email: enterpriseDomainHint.map { "user@\($0)" } ?? "google.user@gmail.com",
            displayName: namespace == .office ? "Workspace User" : "Google User",
            namespace: namespace,
            providerName: enterpriseDomainHint != nil ? "Google Workspace SSO" : "Google OAuth2",
            grantedScopes: scopes,
            accessToken: tokenResponse.accessToken,
            refreshToken: tokenResponse.refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(tokenResponse.expiresIn)),
            isDemoSession: false
        )
        try keychain.saveCodable(session, account: "oauth.session.\(namespace.rawValue)", requireUnlocked: namespace == .office)
        return session
    }

    func validAccessToken(for namespace: NamespaceType) async throws -> String {
        guard let session = savedSession(for: namespace) else {
            throw PhotoPulseError.unauthorized("No active session for \(namespace.displayName)")
        }
        if session.isDemoSession || !session.isExpired {
            return session.accessToken
        }
        if let existingTask = refreshTasks[namespace] {
            return try await existingTask.value
        }

        let task = Task<String, Error> {
            defer { refreshTasks[namespace] = nil }
            guard let refreshToken = session.refreshToken, let clientId = googleClientID() else {
                throw PhotoPulseError.unauthorized("Missing refresh token or client ID")
            }
            let refreshed = try await refreshAccessToken(refreshToken: refreshToken, clientId: clientId)
            var updated = session
            updated.accessToken = refreshed.accessToken
            updated.expiresAt = Date().addingTimeInterval(TimeInterval(refreshed.expiresIn))
            try keychain.saveCodable(updated, account: "oauth.session.\(namespace.rawValue)", requireUnlocked: namespace == .office)
            return refreshed.accessToken
        }
        refreshTasks[namespace] = task
        return try await task.value
    }

    func revokeAndSignOut(namespace: NamespaceType) async {
        if let session = savedSession(for: namespace), !session.isDemoSession {
            let tokenToRevoke = session.refreshToken ?? session.accessToken
            var req = URLRequest(url: revokeEndpoint)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = "token=\(tokenToRevoke)".data(using: .utf8)
            _ = try? await URLSession.shared.data(for: req)
        }
        keychain.deleteData(account: "oauth.session.\(namespace.rawValue)")
    }

    // MARK: - PKCE & Token HTTP Calls

    private struct TokenExchangeResponse: Decodable {
        let accessToken: String
        let expiresIn: Int
        let refreshToken: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresIn = "expires_in"
            case refreshToken = "refresh_token"
        }
    }

    private func exchangeCodeForTokens(code: String, clientId: String, codeVerifier: String) async throws -> TokenExchangeResponse {
        var req = URLRequest(url: tokenEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = [
            "code=\(code)",
            "client_id=\(clientId)",
            "code_verifier=\(codeVerifier)",
            "redirect_uri=\(redirectURI)",
            "grant_type=authorization_code"
        ].joined(separator: "&")
        req.httpBody = body.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw PhotoPulseError.networkFailure(code, String(data: data, encoding: .utf8) ?? "Token exchange failed")
        }
        return try JSONDecoder().decode(TokenExchangeResponse.self, from: data)
    }

    private func refreshAccessToken(refreshToken: String, clientId: String) async throws -> TokenExchangeResponse {
        var req = URLRequest(url: tokenEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = [
            "refresh_token=\(refreshToken)",
            "client_id=\(clientId)",
            "grant_type=refresh_token"
        ].joined(separator: "&")
        req.httpBody = body.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw PhotoPulseError.unauthorized("Refresh token rejected (\(code))")
        }
        return try JSONDecoder().decode(TokenExchangeResponse.self, from: data)
    }

    @MainActor
    private func startWebAuthSession(url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let provider = WebAuthContextProvider()
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callbackURL, error in
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else {
                    continuation.resume(throwing: error ?? PhotoPulseError.unauthorized("Web auth cancelled"))
                }
                _ = provider
            }
            session.presentationContextProvider = provider
            session.prefersEphemeralWebBrowserSession = false
            session.start()
        }
    }

    static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func codeChallenge(for verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

@MainActor
private final class WebAuthContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}
