import Foundation
import SpotifyWebAPI

public struct SessionPlaylist: Sendable, Equatable, Identifiable {
    public var uri: String
    public var name: String
    public var description: String
    public var image: URL?

    public var id: String { uri.split(separator: ":").last.map(String.init) ?? uri }

    public init(uri: String, name: String, description: String = "", image: URL? = nil) {
        self.uri = uri
        self.name = name
        self.description = description
        self.image = image
    }
}

public struct SessionPlaylistContents: Sendable, Equatable {
    public var name: String
    public var trackURIs: [String]
}

public struct SessionLyrics: Sendable, Equatable {
    public var isSynced: Bool
    public var provider: String
    public var lines: [Line]

    public struct Line: Sendable, Equatable {
        public var startMs: Double
        public var text: String
    }
}

public enum SessionParsing {
    static let djPlaylist = "spotify:playlist:37i9dQZF1EYkqdzj48dyYq"

    public static func madeForYou(_ data: Data) -> [SessionPlaylist]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = ((json["data"] as? [String: Any])?["homeSections"] as? [String: Any])?["sections"] as? [[String: Any]]
        else { return nil }
        let items = (sections.first?["sectionItems"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return items.compactMap { item in
            guard let content = (item["content"] as? [String: Any])?["data"] as? [String: Any],
                  let uri = content["uri"] as? String, uri.hasPrefix("spotify:playlist:"), uri != djPlaylist,
                  let name = content["name"] as? String
            else { return nil }
            let images = (content["images"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
            let source = (images.first?["sources"] as? [[String: Any]])?.first?["url"] as? String
            return SessionPlaylist(uri: uri, name: name, description: content["description"] as? String ?? "", image: source.flatMap(URL.init))
        }
    }

    public static func lyrics(_ data: Data) -> SessionLyrics? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let lyrics = json["lyrics"] as? [String: Any], let lines = lyrics["lines"] as? [[String: Any]]
        else { return nil }
        return SessionLyrics(
            isSynced: lyrics["syncType"] as? String == "LINE_SYNCED",
            provider: lyrics["providerDisplayName"] as? String ?? "",
            lines: lines.map { line in
                let text = line["words"] as? String ?? ""
                return SessionLyrics.Line(startMs: Double(line["startTimeMs"] as? String ?? "0") ?? 0, text: text == "♪" ? "" : text)
            }
        )
    }

    public static func playlist(_ data: Data) -> SessionPlaylistContents? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let items = (json["contents"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return SessionPlaylistContents(
            name: (json["attributes"] as? [String: Any])?["name"] as? String ?? "",
            trackURIs: items.compactMap { $0["uri"] as? String }.filter { $0.hasPrefix("spotify:track:") }
        )
    }
}

public actor SpotifySessionClient {
    public static let callbackPort: UInt16 = 8898
    public static let redirectURI = "http://127.0.0.1:8898/login"
    static let userAgent = "Spotify/124200290 OSX/0 (librespot-87687cb)"
    static let madeForYouSection = "spotify:section:0JQ5DAUnp4wcj0bCb3wh3S"
    static let homeSectionHashes = [
        "eb3fba2d388cf4fc4d696b1757a58584e9538a3b515ea742e9cc9465807340be",
        "b15801631eddd11480e2ffff75f2e7e68678c3f2fa4e9893829ee6b7dff1ff0b",
    ]

    public static func makeAuth(store: TokenStore, transport: @escaping HTTPTransport = defaultTransport) -> SpotifyAuth {
        SpotifyAuth(clientID: ConnectState.clientID, store: store, redirectURI: redirectURI, scopes: ["streaming"], transport: transport)
    }

    public let auth: SpotifyAuth
    private let transport: HTTPTransport
    private let deviceID = SpotifySessionClient.hex(20)
    private let sessionID = SpotifySessionClient.hex(16)
    private var messageID: UInt64 = 0
    private var hosts: (dealer: String, spclient: String)?
    private var socket: URLSessionWebSocketTask?
    private var connectionID: String?
    private var listener: Task<Void, Never>?
    var account: SessionAccount?
    var trackCache: [String: Track] = [:]
    var collections: [String: (readAt: Date, rows: [CollectionRow])] = [:]

    public init(auth: SpotifyAuth, transport: @escaping HTTPTransport = defaultTransport) {
        self.auth = auth
        self.transport = transport
    }

    static func hex(_ count: Int) -> String {
        (0..<count).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    private var nowMs: UInt64 { UInt64(Date().timeIntervalSince1970 * 1000) }

    private func resolveHosts() async throws -> (dealer: String, spclient: String) {
        if let hosts { return hosts }
        var request = URLRequest(url: URL(string: "https://apresolve.spotify.com/?type=dealer&type=spclient")!)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await transport(request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String]] ?? [:]
        guard let dealer = json["dealer"]?.first, let spclient = json["spclient"]?.first else {
            throw SpotifyError.transport("Could not find Spotify's servers.")
        }
        hosts = (dealer, spclient)
        return (dealer, spclient)
    }

    private static let pathSegmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    static func segment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? raw
    }

    func send(
        _ method: String, _ url: String, accept: String? = nil, contentType: String? = nil,
        headers: [String: String] = [:], body: Data? = nil
    ) async throws -> Data {
        guard let parsedURL = URL(string: url) else {
            throw SpotifyError.transport("Invalid Spotify URL.")
        }
        var request = URLRequest(url: parsedURL)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        var refreshed = false
        var lastToken: String?
        while true {
            let token: String
            if refreshed, let lastToken {
                token = try await auth.accessToken(replacing: lastToken)
            } else {
                token = try await auth.accessToken(forceRefresh: refreshed)
            }
            lastToken = token
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await transport(request)
            if response.statusCode == 401, !refreshed {
                refreshed = true
                continue
            }
            guard (200..<300).contains(response.statusCode) else {
                throw SpotifyError.http(status: response.statusCode, message: String(decoding: data.prefix(120), as: UTF8.self))
            }
            return data
        }
    }

    func spclient(_ path: String) async throws -> String {
        "https://\(try await resolveHosts().spclient)\(path)"
    }

    public func raw(
        _ method: String, _ target: String, accept: String? = nil, contentType: String? = nil, body: Data? = nil
    ) async throws -> Data {
        try await send(method, target.hasPrefix("/") ? try await spclient(target) : target, accept: accept, contentType: contentType, body: body)
    }

    public func graph(operation: String, hash: String, variablesJSON: String) async throws -> Data {
        let body = #"{"operationName":"\#(operation)","variables":\#(variablesJSON),"extensions":{"persistedQuery":{"version":1,"sha256Hash":"\#(hash)"}}}"#
        return try await send(
            "POST", "https://api-partner.spotify.com/pathfinder/v2/query",
            accept: "application/json", contentType: "application/json", body: Data(body.utf8)
        )
    }

    public func madeForYou(country: String) async throws -> [SessionPlaylist] {
        var failure: Error = SpotifyError.decoding("Made for You is not available right now.")
        for hash in Self.homeSectionHashes {
            let variables: [String: Any] = [
                "uri": Self.madeForYouSection, "timeZone": "UTC", "sp_t": Self.hex(16), "country": country,
                "sectionItemsOffset": 0, "sectionItemsLimit": 20,
            ]
            let body = try JSONSerialization.data(withJSONObject: [
                "operationName": "homeSection", "variables": variables,
                "extensions": ["persistedQuery": ["version": 1, "sha256Hash": hash]],
            ] as [String: Any], options: [.sortedKeys])
            do {
                let data = try await send(
                    "POST", "https://api-partner.spotify.com/pathfinder/v2/query",
                    accept: "application/json", contentType: "application/json", body: body
                )
                if let playlists = SessionParsing.madeForYou(data) { return playlists }
            } catch {
                failure = error
            }
        }
        throw failure
    }

    public func playlist(id: String) async throws -> SessionPlaylistContents {
        let path = "/playlist/v2/playlist/\(Self.segment(id))?decorate=revision,length,attributes,owner,capabilities&from=0&length=500"
        let data = try await send("GET", try await spclient(path), accept: "application/json")
        guard let contents = SessionParsing.playlist(data) else { throw SpotifyError.decoding("playlist \(id)") }
        return contents
    }

    public func lyrics(trackID: String) async throws -> SessionLyrics? {
        do {
            let data = try await send("GET", try await spclient("/color-lyrics/v2/track/\(Self.segment(trackID))"), accept: "application/json")
            return SessionParsing.lyrics(data)
        } catch SpotifyError.http(let status, _) where status == 404 {
            return nil
        }
    }

    public func setQuality(level: Int, on device: String) async throws {
        let body: [String: Any] = [
            "device_descriptor": ["device_id": device],
            "field": [["id": "AUDIO_QUALITY", "value": ["int_value": level]]],
        ]
        _ = try await send(
            "POST", try await spclient("/playback-settings/spotify.playbacksettings.PlaybackSettingsService/WriteDeviceValue"),
            contentType: "application/json", body: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        )
    }

    public func clusterUpdates() -> AsyncStream<Cluster> {
        let (stream, continuation) = AsyncStream.makeStream(of: Cluster.self)
        listener?.cancel()
        listener = Task { await listen(continuation) }
        continuation.onTermination = { [weak self] _ in Task { await self?.stop() } }
        return stream
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        connectionID = nil
    }

    public func signOut() async {
        stop()
        account = nil
        trackCache = [:]
        collections = [:]
        hosts = nil
        await auth.signOut()
    }

    private func listen(_ output: AsyncStream<Cluster>.Continuation) async {
        while !Task.isCancelled {
            do {
                let token = try await auth.accessToken()
                let dealer = try await resolveHosts().dealer
                var components = URLComponents()
                components.scheme = "wss"
                let hostParts = dealer.split(separator: ":", maxSplits: 1)
                components.host = String(hostParts[0])
                if hostParts.count == 2, let port = Int(hostParts[1]) { components.port = port }
                components.path = "/"
                components.queryItems = [URLQueryItem(name: "access_token", value: token)]
                guard let socketURL = components.url else {
                    throw SpotifyError.transport("Invalid Spotify dealer address.")
                }
                let socket = URLSession.shared.webSocketTask(with: socketURL)
                socket.maximumMessageSize = 16 * 1024 * 1024
                socket.resume()
                self.socket = socket
                let pinger = Task {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(30))
                        socket.sendPing { error in
                            if error != nil {
                                socket.cancel(with: .abnormalClosure, reason: nil)
                            }
                        }
                    }
                }
                defer { pinger.cancel() }
                while !Task.isCancelled {
                    guard case .string(let text) = try await socket.receive() else { continue }
                    switch DealerMessage(json: text) {
                    case .connection(let id):
                        connectionID = id
                        output.yield(try await announce())
                    case .cluster(let cluster):
                        output.yield(cluster)
                    case .request(let key):
                        let reply = try JSONSerialization.data(withJSONObject: ["type": "reply", "key": key, "payload": ["success": false]])
                        try await socket.send(.string(String(decoding: reply, as: UTF8.self)))
                    case .other:
                        break
                    }
                }
            } catch SpotifyError.notSignedIn {
                break
            } catch SpotifyError.signInFailed {
                break
            } catch {
                hosts = nil
            }
            socket?.cancel(with: .goingAway, reason: nil)
            socket = nil
            connectionID = nil
            if Task.isCancelled { break }
            try? await Task.sleep(for: .seconds(5))
        }
        output.finish()
    }

    public func announce() async throws -> Cluster {
        guard let connectionID else { throw SpotifyError.transport("Not connected to Spotify's device service yet.") }
        messageID += 1
        let data = try await send(
            "PUT", try await spclient("/connect-state/v1/devices/\(Self.segment(deviceID))"),
            accept: "application/x-protobuf", contentType: "application/x-protobuf",
            headers: ["X-Spotify-Connection-Id": connectionID],
            body: ConnectState.observerState(deviceID: deviceID, sessionID: sessionID, messageID: messageID, nowMs: nowMs)
        )
        return try Cluster(data: data)
    }

    public func transfer(to device: String) async throws {
        let safe = Self.segment(device)
        _ = try await send("POST", try await spclient("/connect-state/v1/connect/transfer/from/\(safe)/to/\(safe)"))
    }

    public func setVolume(percent: Int, on device: String) async throws {
        let volume = min(100, max(0, percent)) * 65535 / 100
        _ = try await send(
            "PUT", try await spclient("/connect-state/v1/connect/volume/from/\(Self.segment(deviceID))/to/\(Self.segment(device))"),
            contentType: "application/json", body: Data(#"{"volume":\#(volume)}"#.utf8)
        )
    }

    public func command(_ command: SessionCommand, to device: String) async throws {
        _ = try await send(
            "POST", try await spclient("/connect-state/v1/player/command/from/\(Self.segment(deviceID))/to/\(Self.segment(device))"),
            contentType: "application/json",
            body: ConnectState.commandBody(command, deviceID: deviceID, commandID: Self.hex(16), nowMs: nowMs)
        )
    }
}
