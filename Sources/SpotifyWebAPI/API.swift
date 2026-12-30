import Foundation

public actor SpotifyAPI {
    private static let base = "https://api.spotify.com/v1"

    public let auth: SpotifyAuth
    private let transport: HTTPTransport
    private let cache: ResponseCache?
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Int) async -> Void

    public init(
        auth: SpotifyAuth, transport: @escaping HTTPTransport = defaultTransport, cache: ResponseCache? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Int) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.auth = auth
        self.transport = transport
        self.cache = cache
        self.now = now
        self.sleep = sleep
    }

    private struct APIFailure: Decodable {
        struct Body: Decodable {
            var message: String?
            var reason: String?
        }
        var error: Body
    }

    public func clearCache() {
        cache?.clear()
    }

    private static let pathSegmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    private static func segment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? raw
    }

    @discardableResult
    func send(
        _ method: String, _ path: String, query: [String: String] = [:], body: [String: any Sendable]? = nil
    ) async throws -> Data {
        guard var components = URLComponents(string: path.hasPrefix("http") ? path : Self.base + path) else {
            throw SpotifyError.transport("Invalid Spotify URL.")
        }
        if !query.isEmpty {
            components.queryItems = (components.queryItems ?? [])
                + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else {
            throw SpotifyError.transport("Invalid Spotify URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        var refreshed = false
        var lastToken: String?
        var rateLimitRetries = 0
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
            switch response.statusCode {
            case 200..<300:
                return data
            case 401 where !refreshed:
                refreshed = true
            case 429:
                let failure = try? JSONDecoder().decode(APIFailure.self, from: data)
                let retryAfter = Int(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1
                if failure?.error.reason == "QUOTA_EXCEEDED" || rateLimitRetries >= 3 || retryAfter > 30 {
                    throw SpotifyError.quotaExceeded(retryAfter: retryAfter)
                }
                rateLimitRetries += 1
                await sleep(retryAfter)
            default:
                let failure = try? JSONDecoder().decode(APIFailure.self, from: data)
                throw SpotifyError.http(
                    status: response.statusCode,
                    message: failure?.error.reason ?? failure?.error.message ?? "request failed"
                )
            }
        }
    }

    func get<Value: Decodable>(_ path: String, query: [String: String] = [:], maxAge: TimeInterval? = nil) async throws -> Value {
        let key = path + "?" + query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        let cached = maxAge == nil ? nil : cache?.read(key)
        let data: Data
        if let cached, let maxAge, now().timeIntervalSince(cached.storedAt) < maxAge {
            data = cached.data
        } else {
            do {
                data = try await send("GET", path, query: query)
                if maxAge != nil { cache?.write(key, data) }
            } catch let error as SpotifyError {
                guard let cached, case .transport = error else { throw error }
                data = cached.data
            } catch {
                guard let cached else { throw error }
                data = cached.data
            }
        }
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            throw SpotifyError.decoding("\(path): \(error)")
        }
    }

    public func all<Item: Decodable & Sendable>(_ first: Paging<Item>, maxItems: Int = 2000, maxAge: TimeInterval? = nil) async throws -> [Item] {
        var items = first.items
        var next = first.next
        while let url = next, items.count < maxItems {
            let page: Paging<Item> = try await get(url.absoluteString, maxAge: maxAge)
            items += page.items
            next = page.next
        }
        return items
    }

    public func profile() async throws -> UserProfile { try await get("/me") }

    public func search(_ text: String, types: [String] = ["track", "album", "artist", "playlist"], limit: Int = 10) async throws -> SearchResults {
        try await get("/search", query: ["q": String(text.prefix(250)), "type": types.joined(separator: ","), "limit": String(min(10, max(1, limit)))], maxAge: 600)
    }

    public func myPlaylists(limit: Int = 50, offset: Int = 0) async throws -> Paging<Playlist> {
        try await get("/me/playlists", query: ["limit": String(limit), "offset": String(offset)], maxAge: 300)
    }

    public func playlist(_ id: String) async throws -> Playlist {
        try await get("/playlists/\(Self.segment(id))", maxAge: 300)
    }

    public func playlistItems(_ id: String, limit: Int = 100, offset: Int = 0) async throws -> Paging<PlaylistItem> {
        try await get("/playlists/\(Self.segment(id))/items", query: ["limit": String(limit), "offset": String(offset)], maxAge: 300)
    }

    public func savedTracks(limit: Int = 50, offset: Int = 0) async throws -> Paging<SavedTrack> {
        try await get("/me/tracks", query: ["limit": String(limit), "offset": String(offset)], maxAge: 120)
    }

    public func savedAlbums(limit: Int = 50, offset: Int = 0) async throws -> Paging<SavedAlbum> {
        try await get("/me/albums", query: ["limit": String(limit), "offset": String(offset)], maxAge: 300)
    }

    public func followedArtists(limit: Int = 50) async throws -> Paging<ArtistRef> {
        let response: FollowedArtistsResponse = try await get("/me/following", query: ["type": "artist", "limit": String(limit)], maxAge: 600)
        return response.artists
    }

    public func album(_ id: String) async throws -> AlbumRef { try await get("/albums/\(Self.segment(id))", maxAge: 86400) }

    public func albumTracks(_ id: String, limit: Int = 50, offset: Int = 0) async throws -> Paging<Track> {
        try await get("/albums/\(Self.segment(id))/tracks", query: ["limit": String(limit), "offset": String(offset)], maxAge: 86400)
    }

    public func tracks(ids: [String]) async throws -> [Track] {
        var tracks: [Track] = []
        for start in stride(from: 0, to: ids.count, by: 50) {
            let chunk = ids[start..<min(start + 50, ids.count)]
            let response: TracksResponse = try await get("/tracks", query: ["ids": chunk.joined(separator: ",")], maxAge: 86400)
            tracks += response.tracks.compactMap(\.value)
        }
        return tracks
    }

    public func artist(_ id: String) async throws -> ArtistRef { try await get("/artists/\(Self.segment(id))", maxAge: 86400) }

    public func artistAlbums(_ id: String, groups: [String] = ["album", "single"], offset: Int = 0) async throws -> Paging<AlbumRef> {
        try await get("/artists/\(Self.segment(id))/albums", query: ["include_groups": groups.joined(separator: ","), "limit": "10", "offset": String(offset)], maxAge: 3600)
    }

    public func recentlyPlayed(limit: Int = 50) async throws -> Paging<SavedTrack> {
        try await get("/me/player/recently-played", query: ["limit": String(limit)])
    }

    public func topTracks(limit: Int = 50) async throws -> Paging<Track> {
        try await get("/me/top/tracks", query: ["limit": String(limit), "time_range": "short_term"])
    }

    public func libraryContains(uris: [String]) async throws -> [Bool] {
        guard !uris.isEmpty else { return [] }
        var results: [Bool] = []
        for start in stride(from: 0, to: uris.count, by: 40) {
            let chunk = uris[start..<min(start + 40, uris.count)]
            let page: [Bool] = try await get("/me/library/contains", query: ["uris": chunk.joined(separator: ",")])
            results += page
        }
        return results
    }

    public func setSaved(_ saved: Bool, uris: [String]) async throws {
        guard !uris.isEmpty else { return }
        for start in stride(from: 0, to: uris.count, by: 40) {
            let chunk = uris[start..<min(start + 40, uris.count)]
            try await send(saved ? "PUT" : "DELETE", "/me/library", query: ["uris": chunk.joined(separator: ",")])
        }
        cache?.clear()
    }

    public func addToPlaylist(_ id: String, uris: [String]) async throws {
        guard !uris.isEmpty else { return }
        for start in stride(from: 0, to: uris.count, by: 100) {
            let chunk = Array(uris[start..<min(start + 100, uris.count)])
            try await send("POST", "/playlists/\(Self.segment(id))/items", body: ["uris": chunk])
        }
        cache?.clear()
    }

    public func createPlaylist(name: String, description: String = "", isPublic: Bool = false) async throws -> Playlist {
        let data = try await send("POST", "/me/playlists", body: ["name": name, "description": description, "public": isPublic])
        cache?.clear()
        do {
            return try JSONDecoder().decode(Playlist.self, from: data)
        } catch {
            throw SpotifyError.decoding("/me/playlists: \(error)")
        }
    }

    public func updatePlaylist(_ id: String, name: String, description: String) async throws {
        try await send("PUT", "/playlists/\(Self.segment(id))", body: ["name": name, "description": description])
        cache?.clear()
    }

    public func removeFromPlaylist(_ id: String, uris: [String]) async throws {
        guard !uris.isEmpty else { return }
        for start in stride(from: 0, to: uris.count, by: 100) {
            let chunk = uris[start..<min(start + 100, uris.count)]
            try await send("DELETE", "/playlists/\(Self.segment(id))/items", body: ["items": chunk.map { ["uri": $0] }])
        }
        cache?.clear()
    }

    public func reorderPlaylist(_ id: String, rangeStart: Int, insertBefore: Int, rangeLength: Int = 1) async throws {
        guard rangeLength > 0, rangeStart >= 0, insertBefore >= 0 else { return }
        try await send(
            "PUT", "/playlists/\(Self.segment(id))/items",
            body: ["range_start": rangeStart, "insert_before": insertBefore, "range_length": rangeLength]
        )
        cache?.clear()
    }

    public func devices() async throws -> [ConnectDevice] {
        let response: DevicesResponse = try await get("/me/player/devices")
        return response.devices
    }

    public func playback() async throws -> RemotePlayback? {
        let data = try await send("GET", "/me/player")
        guard !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(RemotePlayback.self, from: data)
    }

    public func transfer(to deviceID: String, play: Bool = true) async throws {
        try await send("PUT", "/me/player", body: ["device_ids": [deviceID], "play": play])
    }

    public func play(contextURI: String? = nil, uris: [String]? = nil, offsetURI: String? = nil, deviceID: String? = nil) async throws {
        var body: [String: any Sendable] = [:]
        if let contextURI { body["context_uri"] = contextURI }
        if let uris { body["uris"] = uris }
        if let offsetURI { body["offset"] = ["uri": offsetURI] }
        try await send("PUT", "/me/player/play", query: deviceID.map { ["device_id": $0] } ?? [:], body: body.isEmpty ? nil : body)
    }

    public func pause() async throws { try await send("PUT", "/me/player/pause") }
    public func next() async throws { try await send("POST", "/me/player/next") }
    public func previous() async throws { try await send("POST", "/me/player/previous") }
    public func seek(toMs position: Int) async throws { try await send("PUT", "/me/player/seek", query: ["position_ms": String(position)]) }
    public func setVolume(_ percent: Int) async throws { try await send("PUT", "/me/player/volume", query: ["volume_percent": String(min(100, max(0, percent)))]) }
    public func setShuffle(_ enabled: Bool) async throws { try await send("PUT", "/me/player/shuffle", query: ["state": String(enabled)]) }
    public func setRepeat(_ state: String) async throws { try await send("PUT", "/me/player/repeat", query: ["state": state]) }
    public func addToQueue(uri: String) async throws { try await send("POST", "/me/player/queue", query: ["uri": uri]) }
}
