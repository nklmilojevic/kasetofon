import CryptoKit
import Foundation

public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public let defaultTransport: HTTPTransport = { request in
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw SpotifyError.transport("not an HTTP response") }
    return (data, http)
}

public enum SpotifyError: Error, Equatable, LocalizedError {
    case notSignedIn
    case signInFailed(String)
    case transport(String)
    case http(status: Int, message: String)
    case quotaExceeded(retryAfter: Int)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "Not signed in to Spotify."
        case .signInFailed(let reason): "Spotify sign-in failed: \(reason)"
        case .transport(let reason): reason
        case .http(let status, let message): "Spotify returned \(status): \(message)"
        case .quotaExceeded(let retryAfter): "Spotify's request quota is used up. Try again in \(max(1, retryAfter / 60)) min."
        case .decoding(let reason): "Unexpected response from Spotify: \(reason)"
        }
    }
}

public struct SpotifyTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date

    public init(accessToken: String, refreshToken: String, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

public protocol TokenStore: Sendable {
    func load() -> SpotifyTokens?
    func save(_ tokens: SpotifyTokens?)
}

public enum PKCE {
    public static func verifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 64)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public actor SpotifyAuth {
    public static let redirectURI = "http://127.0.0.1:8989/login"
    public static let scopes = [
        "user-read-playback-state", "user-modify-playback-state", "user-read-currently-playing",
        "user-read-recently-played", "user-top-read", "user-follow-read", "user-follow-modify",
        "user-library-read", "user-library-modify", "playlist-read-private",
        "playlist-modify-public", "playlist-modify-private",
    ]
    private static let tokenURL = URL(string: "https://accounts.spotify.com/api/token")!

    public let clientID: String
    public let redirectURI: String
    private let scopes: [String]
    private let store: TokenStore
    private let transport: HTTPTransport
    private let now: @Sendable () -> Date
    private var cached: SpotifyTokens?
    private var didLoad = false
    private var pending: (verifier: String, state: String)?
    private var refreshing: Task<SpotifyTokens, Error>?

    public init(
        clientID: String, store: TokenStore, redirectURI: String = SpotifyAuth.redirectURI,
        scopes: [String] = SpotifyAuth.scopes, transport: @escaping HTTPTransport = defaultTransport,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.scopes = scopes
        self.store = store
        self.transport = transport
        self.now = now
    }

    private var tokens: SpotifyTokens? {
        get {
            if !didLoad {
                cached = store.load()
                didLoad = true
            }
            return cached
        }
        set {
            cached = newValue
            didLoad = true
        }
    }

    public var isSignedIn: Bool { tokens != nil }

    public static func isPlausibleClientID(_ text: String) -> Bool {
        text.count == 32 && text.allSatisfy { $0.isHexDigit }
    }

    public func beginAuthorization() -> URL {
        let verifier = PKCE.verifier()
        let state = UUID().uuidString
        pending = (verifier, state)
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
        ]
        return components.url!
    }

    public func finishAuthorization(callback: URL) async throws {
        let query = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        guard let pending else { throw SpotifyError.signInFailed("no sign-in in progress") }
        self.pending = nil
        if let error = value("error") { throw SpotifyError.signInFailed(error) }
        guard value("state") == pending.state, let code = value("code") else {
            throw SpotifyError.signInFailed("the response did not match this sign-in")
        }
        let tokens = try await requestTokens([
            "grant_type": "authorization_code", "code": code, "redirect_uri": redirectURI,
            "client_id": clientID, "code_verifier": pending.verifier,
        ], previousRefreshToken: nil)
        self.tokens = tokens
        store.save(tokens)
    }

    public func signOut() {
        tokens = nil
        store.save(nil)
    }

    public func accessToken(forceRefresh: Bool = false) async throws -> String {
        try await accessToken(forceRefresh: forceRefresh, replacing: nil)
    }

    public func accessToken(replacing staleToken: String) async throws -> String {
        try await accessToken(forceRefresh: true, replacing: staleToken)
    }

    private func accessToken(forceRefresh: Bool, replacing staleToken: String?) async throws -> String {
        guard let tokens else { throw SpotifyError.notSignedIn }
        if (!forceRefresh || (staleToken != nil && tokens.accessToken != staleToken)),
           tokens.expiresAt.timeIntervalSince(now()) > 60 {
            return tokens.accessToken
        }
        if let refreshing { return try await refreshing.value.accessToken }
        let task = Task {
            try await requestTokens([
                "grant_type": "refresh_token", "refresh_token": tokens.refreshToken, "client_id": clientID,
            ], previousRefreshToken: tokens.refreshToken)
        }
        refreshing = task
        defer { refreshing = nil }
        do {
            let refreshed = try await task.value
            self.tokens = refreshed
            store.save(refreshed)
            return refreshed.accessToken
        } catch SpotifyError.http(let status, let message) where status == 400 {
            signOut()
            throw SpotifyError.signInFailed(message)
        }
    }

    private struct TokenResponse: Decodable {
        var access_token: String
        var expires_in: Double
        var refresh_token: String?
    }

    private struct TokenFailure: Decodable {
        var error: String
        var error_description: String?
    }

    private func requestTokens(_ form: [String: String], previousRefreshToken: String?) async throws -> SpotifyTokens {
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, response) = try await transport(request)
        guard response.statusCode == 200 else {
            let failure = try? JSONDecoder().decode(TokenFailure.self, from: data)
            throw SpotifyError.http(
                status: response.statusCode, message: failure?.error_description ?? failure?.error ?? "token request failed"
            )
        }
        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard let refreshToken = decoded.refresh_token ?? previousRefreshToken else {
            throw SpotifyError.signInFailed("no refresh token returned")
        }
        return SpotifyTokens(
            accessToken: decoded.access_token, refreshToken: refreshToken,
            expiresAt: now().addingTimeInterval(decoded.expires_in)
        )
    }
}
