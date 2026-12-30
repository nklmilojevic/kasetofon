import Foundation
import Network
import Security

public struct KeychainTokenStore: TokenStore {
    private let service: String
    private let account: String

    public init(service: String, account: String = "spotify-web-api") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func load() -> SpotifyTokens? {
        var query = query
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SpotifyTokens.self, from: data)
    }

    public func save(_ tokens: SpotifyTokens?) {
        guard let tokens else {
            SecItemDelete(query as CFDictionary)
            return
        }
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
        ]
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}

public enum LoopbackCallback {
    static func requestURL(fromHTTP request: String, port: UInt16) -> URL? {
        guard let line = request.split(separator: "\r\n", omittingEmptySubsequences: false).first else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else { return nil }
        return URL(string: "http://127.0.0.1:\(port)\(parts[1])")
    }

    public static func wait(
        port: UInt16 = 8989, path: String = "/login", timeout: Duration = .seconds(300),
        onReady: @escaping @Sendable () -> Void = {}
    ) async throws -> URL {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw SpotifyError.signInFailed("invalid callback port \(port)")
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: nwPort)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "spotify-login-callback")
        let (stream, continuation) = AsyncStream.makeStream(of: Result<URL, SpotifyError>.self)

        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                onReady()
            case .failed(let error):
                continuation.yield(.failure(.signInFailed("could not listen on port \(port): \(error.localizedDescription)")))
            default:
                break
            }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let url = data.flatMap { requestURL(fromHTTP: String(decoding: $0, as: UTF8.self), port: port) }
                let matched = url?.path == path
                let queryItems = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
                let failed = queryItems.contains { $0.name == "error" }
                let heading = failed ? "Sign-in cancelled" : "Signed in"
                let html = matched
                    ? "<html><head><meta name='color-scheme' content='light dark'></head><body style='font-family:-apple-system;text-align:center;padding-top:20vh'><h2>\(heading)</h2><p>You can close this tab and return to Kasetofon.</p></body></html>"
                    : ""
                let head = "HTTP/1.1 \(matched ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + html).utf8), completion: .contentProcessed { _ in connection.cancel() })
                if matched, let url { continuation.yield(.success(url)) }
            }
        }
        listener.start(queue: queue)
        let timer = Task {
            try await Task.sleep(for: timeout)
            continuation.yield(.failure(.signInFailed("timed out waiting for the browser")))
        }
        defer {
            timer.cancel()
            listener.cancel()
            continuation.finish()
        }
        for await result in stream {
            return try result.get()
        }
        throw SpotifyError.signInFailed("cancelled")
    }
}
