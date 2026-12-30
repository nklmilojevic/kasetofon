import Foundation
import SpotifyWebAPI

public struct SessionAccount: Sendable, Equatable, Codable {
    public var username: String
    public var displayName: String
    public var country: String
    public var avatarURL: URL?

    public init(username: String, displayName: String = "", country: String = "", avatarURL: URL? = nil) {
        self.username = username
        self.displayName = displayName
        self.country = country
        self.avatarURL = avatarURL
    }
}

struct CollectionRow: Equatable, Sendable {
    var uri: String
    var addedAt: UInt64 = 0
    var removed = false
}

extension SessionParsing {
    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func dig(_ value: Any?, _ path: String...) -> Any? {
        path.reduce(value) { current, key in (current as? [String: Any])?[key] }
    }

    private static func list(_ value: Any?, _ path: String...) -> [[String: Any]] {
        path.reduce(value) { current, key in (current as? [String: Any])?[key] } as? [[String: Any]] ?? []
    }

    private static func sources(_ value: Any?) -> [SpotifyImage]? {
        let images = (value as? [[String: Any]] ?? []).compactMap { source -> SpotifyImage? in
            guard let url = (source["url"] as? String).flatMap(URL.init) else { return nil }
            return SpotifyImage(url: url, width: source["width"] as? Int, height: source["height"] as? Int)
        }
        return images.isEmpty ? nil : images
    }

    private static func artists(_ value: Any?) -> [ArtistRef] {
        list(value, "items").compactMap { item in
            guard let uri = item["uri"] as? String, uri.hasPrefix("spotify:artist:") else { return nil }
            return ArtistRef(id: SpotifyID.id(ofURI: uri), name: dig(item, "profile", "name") as? String ?? "", uri: uri)
        }
    }

    public static func account(_ data: Data) -> SessionAccount? {
        guard let profile = dig(object(data), "data", "me", "profile") as? [String: Any],
              let username = profile["username"] as? String, !username.isEmpty
        else { return nil }
        let avatarSources = sources(dig(profile, "avatar", "sources")) ?? sources(dig(profile, "avatarImage", "sources"))
        return SessionAccount(
            username: username,
            displayName: profile["name"] as? String ?? "",
            avatarURL: avatarSources?.url(atLeast: 64)
        )
    }

    public static func profileImageURL(_ data: Data) -> URL? {
        guard let raw = object(data)?["image_url"] as? String, let url = URL(string: raw), url.scheme == "https" else { return nil }
        return url
    }

    public static func country(_ data: Data) -> String? {
        object(data)?["country"] as? String
    }

    static func playlistImages(_ attributes: [String: Any]) -> [SpotifyImage]? {
        let widths = ["small": 60, "default": 300, "large": 640, "xlarge": 1000]
        let sized = (attributes["pictureSize"] as? [[String: Any]] ?? []).compactMap { entry -> SpotifyImage? in
            guard let url = (entry["url"] as? String).flatMap(URL.init), url.scheme == "https" else { return nil }
            return SpotifyImage(url: url, width: widths[entry["targetName"] as? String ?? ""])
        }
        if !sized.isEmpty { return sized }
        guard let picture = (attributes["picture"] as? String).flatMap({ Data(base64Encoded: $0) }), !picture.isEmpty,
              let url = URL(string: "https://i.scdn.co/image/" + picture.map { String(format: "%02x", $0) }.joined())
        else { return nil }
        return [SpotifyImage(url: url)]
    }

    public static func rootlist(_ data: Data, account: SessionAccount?) -> (playlists: [Playlist], itemCount: Int, length: Int)? {
        var folderStack: [(id: String, name: String)] = []
        return rootlist(data, account: account, folderStack: &folderStack)
    }

    static func rootlist(
        _ data: Data,
        account: SessionAccount?,
        folderStack: inout [(id: String, name: String)]
    ) -> (playlists: [Playlist], itemCount: Int, length: Int)? {
        guard let json = object(data) else { return nil }
        let items = list(json, "contents", "items")
        let meta = list(json, "contents", "metaItems")
        var playlists: [Playlist] = []
        for (index, item) in items.enumerated() {
            guard let uri = item["uri"] as? String else { continue }
            if uri.hasPrefix("spotify:start-group:") {
                let parts = uri.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
                let id = parts.count > 2 ? String(parts[2]) : ""
                let rawName = parts.count > 3 ? String(parts[3]) : ""
                let decoded = (rawName.removingPercentEncoding ?? rawName)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                folderStack.append((id: id, name: decoded.isEmpty ? "Folder" : decoded))
                continue
            }
            if uri.hasPrefix("spotify:end-group:") {
                let id = String(uri.dropFirst("spotify:end-group:".count))
                if let match = folderStack.lastIndex(where: { $0.id == id }) {
                    folderStack.removeSubrange(match...)
                } else if !folderStack.isEmpty {
                    folderStack.removeLast()
                }
                continue
            }
            guard uri.hasPrefix("spotify:playlist:"), meta.indices.contains(index) else { continue }
            let facts = meta[index]
            let status = facts["statusCode"] as? Int ?? 200
            let attributes = facts["attributes"] as? [String: Any] ?? [:]
            guard status == 0 || status == 200, let name = attributes["name"] as? String else { continue }
            let owner = facts["ownerUsername"] as? String ?? ""
            let shownOwner = owner == account?.username && account?.displayName.isEmpty == false ? account?.displayName : (owner == "spotify" ? "Spotify" : owner)
            playlists.append(Playlist(
                id: SpotifyID.id(ofURI: uri), name: name, uri: uri, images: playlistImages(attributes),
                owner: owner.isEmpty ? nil : Playlist.Owner(id: owner, display_name: shownOwner),
                description: attributes["description"] as? String, trackCount: facts["length"] as? Int,
                folderPath: folderStack.isEmpty ? nil : folderStack.map(\.name)
            ))
        }
        return (playlists, items.count, json["length"] as? Int ?? items.count)
    }

    public static func playlistMeta(_ data: Data, id: String, account: SessionAccount?) -> Playlist? {
        guard let json = object(data),
              let attributes = json["attributes"] as? [String: Any],
              let name = attributes["name"] as? String
        else { return nil }
        let owner = json["ownerUsername"] as? String ?? ""
        let shownOwner = owner == account?.username && account?.displayName.isEmpty == false
            ? account?.displayName
            : (owner == "spotify" ? "Spotify" : owner)
        return Playlist(
            id: id, name: name, uri: "spotify:playlist:\(id)", images: playlistImages(attributes),
            owner: owner.isEmpty ? nil : Playlist.Owner(id: owner, display_name: shownOwner),
            description: attributes["description"] as? String, trackCount: json["length"] as? Int
        )
    }

    static func playlistPage(_ data: Data) -> (trackURIs: [String], itemCount: Int, length: Int)? {
        guard let json = object(data) else { return nil }
        let uris = list(json, "contents", "items").compactMap { $0["uri"] as? String }
        return (uris.filter { $0.hasPrefix("spotify:track:") }, uris.count, json["length"] as? Int ?? uris.count)
    }

    public static func search(_ data: Data) -> SearchResults? {
        guard let results = dig(object(data), "data", "searchV2") as? [String: Any] else { return nil }
        let tracks = list(results, "tracksV2", "items").compactMap { entry -> Track? in
            guard let item = dig(entry, "item", "data") as? [String: Any], let uri = item["uri"] as? String, uri.hasPrefix("spotify:track:") else { return nil }
            var album: AlbumRef?
            if let source = item["albumOfTrack"] as? [String: Any], let albumURI = source["uri"] as? String {
                album = AlbumRef(
                    id: SpotifyID.id(ofURI: albumURI), name: source["name"] as? String ?? "", uri: albumURI,
                    images: sources(dig(source, "coverArt", "sources"))
                )
            }
            return Track(
                id: SpotifyID.id(ofURI: uri), name: item["name"] as? String ?? "", uri: uri,
                duration_ms: dig(item, "duration", "totalMilliseconds") as? Int ?? 0,
                explicit: dig(item, "contentRating", "label") as? String == "EXPLICIT",
                artists: artists(item["artists"]), album: album
            )
        }
        let albums = list(results, "albumsV2", "items").compactMap { entry -> AlbumRef? in
            guard let item = entry["data"] as? [String: Any], let uri = item["uri"] as? String, uri.hasPrefix("spotify:album:") else { return nil }
            let found = artists(item["artists"])
            return AlbumRef(
                id: SpotifyID.id(ofURI: uri), name: item["name"] as? String ?? "", uri: uri,
                images: sources(dig(item, "coverArt", "sources")), artists: found.isEmpty ? nil : found,
                album_type: (item["type"] as? String)?.lowercased(), release_date: (dig(item, "date", "year") as? Int).map(String.init)
            )
        }
        let foundArtists = list(results, "artists", "items").compactMap { entry -> ArtistRef? in
            guard let item = entry["data"] as? [String: Any], let uri = item["uri"] as? String, uri.hasPrefix("spotify:artist:") else { return nil }
            return ArtistRef(
                id: SpotifyID.id(ofURI: uri), name: dig(item, "profile", "name") as? String ?? "", uri: uri,
                images: sources(dig(item, "visuals", "avatarImage", "sources"))
            )
        }
        let playlists = list(results, "playlists", "items").compactMap { entry -> Playlist? in
            guard let item = entry["data"] as? [String: Any], let uri = item["uri"] as? String, uri.hasPrefix("spotify:playlist:"),
                  let name = item["name"] as? String
            else { return nil }
            let owner = dig(item, "ownerV2", "data") as? [String: Any]
            return Playlist(
                id: SpotifyID.id(ofURI: uri), name: name, uri: uri,
                images: sources(list(item, "images", "items").first?["sources"]),
                owner: owner.map { Playlist.Owner(id: $0["username"] as? String ?? "", display_name: $0["name"] as? String) },
                description: item["description"] as? String
            )
        }
        return SearchResults(tracks: tracks, albums: albums, artists: foundArtists, playlists: playlists)
    }

    public static func whatsNewAlbums(_ data: Data) -> [AlbumRef]? {
        guard let feed = dig(object(data), "data", "whatsNewFeedItems") as? [String: Any] else { return nil }
        var seen = Set<String>()
        return list(feed, "items").compactMap { entry -> AlbumRef? in
            guard let item = dig(entry, "content", "data") as? [String: Any],
                  let uri = item["uri"] as? String,
                  uri.hasPrefix("spotify:album:"),
                  seen.insert(uri).inserted
            else { return nil }
            let found = artists(item["artists"])
            let iso = dig(item, "date", "isoString") as? String
            let releaseDate = iso.flatMap { $0.isEmpty ? nil : String($0.prefix(10)) }
                ?? (dig(item, "date", "year") as? Int).map(String.init)
            return AlbumRef(
                id: SpotifyID.id(ofURI: uri),
                name: item["name"] as? String ?? "",
                uri: uri,
                images: sources(dig(item, "coverArt", "sources")),
                artists: found.isEmpty ? nil : found,
                album_type: (item["type"] as? String)?.lowercased(),
                release_date: releaseDate
            )
        }
    }

    static func trackURIs(_ uris: [String]) -> [String] {
        var seen = Set<String>()
        return uris.filter { $0.hasPrefix("spotify:track:") && seen.insert($0).inserted }
    }

    public static func recentTrackURIs(_ data: Data) -> [String]? {
        guard let json = object(data) else { return nil }
        return trackURIs(list(json, "playContexts").compactMap { $0["lastPlayedTrackUri"] as? String })
    }

    public static func resolvedTrackURIs(_ data: Data) -> [String]? {
        guard let json = object(data) else { return nil }
        return trackURIs(list(json, "pages").flatMap { list($0, "tracks").compactMap { $0["uri"] as? String } })
    }

    static func collectionPage(_ data: Data) -> (rows: [CollectionRow], next: String)? {
        guard let fields = try? ProtoReader.fields(data) else { return nil }
        let rows = fields.all(1).map { item -> CollectionRow in
            let row = item.fields
            return CollectionRow(uri: row.first(1)?.string ?? "", addedAt: row.first(2)?.value ?? 0, removed: row.first(3)?.value ?? 0 != 0)
        }
        return (rows, fields.first(2)?.string ?? "")
    }

    static func containsAnswers(_ data: Data) -> [Bool]? {
        guard let fields = try? ProtoReader.fields(data) else { return nil }
        return fields.all(1).flatMap { $0.bytes.isEmpty ? [$0.value != 0] : $0.bytes.map { $0 != 0 } }
    }

    static func createdPlaylistURI(_ data: Data) -> String? {
        guard let fields = try? ProtoReader.fields(data),
              let uri = fields.first(1)?.string,
              uri.hasPrefix("spotify:playlist:")
        else { return nil }
        let id = uri.dropFirst("spotify:playlist:".count)
        return !id.isEmpty && !id.contains(":") ? uri : nil
    }
}

enum CollectionRequests {
    static let contentType = "application/vnd.collection-v2.spotify.proto"

    static func set(forURI uri: String) -> String? {
        switch uri.split(separator: ":").dropFirst().first {
        case "track", "album": "collection"
        case "artist": "artist"
        default: nil
        }
    }

    static func page(user: String, set: String, token: String, limit: UInt64 = 500) -> Data {
        var writer = ProtoWriter()
        writer.string(1, user)
        writer.string(2, set)
        writer.string(3, token)
        writer.uint(4, limit)
        return writer.data
    }

    static func contains(user: String, set: String, uris: [String]) -> Data {
        var writer = ProtoWriter()
        writer.string(1, user)
        writer.string(2, set)
        for uri in uris { writer.message(3) { $0.string(1, uri) } }
        return writer.data
    }

    static func write(user: String, set: String, uris: [String], saved: Bool, nowSeconds: UInt64) -> Data {
        var writer = ProtoWriter()
        writer.string(1, user)
        writer.string(2, set)
        for uri in uris {
            writer.message(3) { item in
                item.string(1, uri)
                if saved { item.uint(2, nowSeconds) } else { item.bool(3, true) }
            }
        }
        return writer.data
    }

    static func listChanges(user: String, nowMs: UInt64, operation: (inout ProtoWriter) -> Void) -> Data {
        var writer = ProtoWriter()
        writer.message(2) { delta in
            delta.message(2, operation)
            delta.message(4) { info in
                info.string(1, user)
                info.uint(2, nowMs)
            }
        }
        return writer.data
    }

    private static func writeAdd(_ operation: inout ProtoWriter, uris: [String], user: String, nowMs: UInt64, first: Bool) {
        operation.uint(1, 2)
        operation.message(2) { add in
            for (offset, uri) in uris.enumerated() {
                add.message(2) { item in
                    item.string(1, uri)
                    item.message(2) { attributes in
                        attributes.string(1, user)
                        attributes.uint(2, nowMs + UInt64(offset))
                    }
                }
            }
            add.bool(first ? 5 : 4, true)
        }
    }

    private static func writeUpdateAttributes(
        _ operation: inout ProtoWriter, name: String, description: String, clearEmptyDescription: Bool
    ) {
        operation.uint(1, 6)
        operation.message(6) { update in
            update.message(1) { state in
                state.message(1) { values in
                    values.string(1, name)
                    values.string(2, description)
                }
                if clearEmptyDescription, description.isEmpty {
                    state.uint(2, 2)
                }
            }
        }
    }

    static func createPlaylist(name: String, description: String) -> Data {
        var writer = ProtoWriter()
        writer.message(1) { writeUpdateAttributes(&$0, name: name, description: description, clearEmptyDescription: false) }
        return writer.data
    }

    static func append(uris: [String], user: String, nowMs: UInt64) -> Data {
        listChanges(user: user, nowMs: nowMs) { writeAdd(&$0, uris: uris, user: user, nowMs: nowMs, first: false) }
    }

    static func prepend(uris: [String], user: String, nowMs: UInt64) -> Data {
        listChanges(user: user, nowMs: nowMs) { writeAdd(&$0, uris: uris, user: user, nowMs: nowMs, first: true) }
    }

    static func remove(uris: [String], user: String, nowMs: UInt64) -> Data {
        listChanges(user: user, nowMs: nowMs) { operation in
            operation.uint(1, 3)
            operation.message(3) { rem in
                for uri in uris {
                    rem.message(3) { $0.string(1, uri) }
                }
                rem.bool(7, true)
            }
        }
    }

    static func move(fromIndex: Int, length: Int, toIndex: Int, user: String, nowMs: UInt64) -> Data {
        listChanges(user: user, nowMs: nowMs) { operation in
            operation.uint(1, 4)
            operation.message(4) { mov in
                mov.uint(1, UInt64(fromIndex), omitZero: false)
                mov.uint(2, UInt64(length))
                mov.uint(3, UInt64(toIndex), omitZero: false)
            }
        }
    }

    static func updateAttributes(name: String, description: String, user: String, nowMs: UInt64) -> Data {
        listChanges(user: user, nowMs: nowMs) {
            writeUpdateAttributes(&$0, name: name, description: description, clearEmptyDescription: true)
        }
    }
}

extension SpotifySessionClient: MusicCatalog {
    static let queryHashes: [String: [String]] = [
        "profileAttributes": [
            "53bcb064f6cd18c23f752bc324a791194d20df612d8e1239c735144ab0399ced",
            "08ffb4730af3746e04a8301396f20875dbbce10c75243803091a9274eacc8ac0",
        ],
        "searchDesktop": ["eff59fa0a3d026b88b56fddbcf4bdfa16a186b8175a5c1a358c072e053c2e5b0"],
        "queryWhatsNewFeed": ["d889c8c936ab192af8ced595427f5ba2acdf63478fdc0a181c8d477f8322630e"],
    ]
    static let searchVariables = #","offset":0,"limit":30,"numberOfTopResults":5,"includeAudiobooks":false,"includePreReleases":false,"includeAlbumPreReleases":false,"includeAuthors":false,"includeEpisodeContentRatingsV2":false}"#

    private var nowSeconds: UInt64 { UInt64(Date().timeIntervalSince1970) }

    private static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }

    private static func quoted(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    private func query<Value>(_ operation: String, variablesJSON: String, parse: (Data) -> Value?) async throws -> Value {
        var failure: Error = SpotifyError.decoding("Spotify no longer answers “\(operation)”.")
        for hash in Self.queryHashes[operation] ?? [] {
            do {
                if let value = parse(try await graph(operation: operation, hash: hash, variablesJSON: variablesJSON)) { return value }
            } catch let error as SpotifyError {
                if case .signInFailed = error { throw error }
                failure = error
            }
        }
        throw failure
    }

    public func restore(account: SessionAccount) {
        if self.account == nil { self.account = account }
    }

    public func currentAccount(refresh: Bool = false) async throws -> SessionAccount {
        if let account, !refresh { return account }
        do {
            var fresh = try await query("profileAttributes", variablesJSON: "{}", parse: SessionParsing.account)
            let state = try? await send("GET", try await spclient("/melody/v1/product_state"), accept: "application/json")
            fresh.country = state.flatMap(SessionParsing.country) ?? account?.country ?? ""
            if fresh.avatarURL == nil {
                let view = try? await send("GET", try await spclient("/user-profile-view/v3/profile/\(Self.escaped(fresh.username))"), accept: "application/json")
                fresh.avatarURL = view.flatMap(SessionParsing.profileImageURL) ?? account?.avatarURL
            }
            account = fresh
            return fresh
        } catch {
            guard let account else { throw error }
            return account
        }
    }

    public func profile() async throws -> UserProfile {
        let account = try await currentAccount()
        return UserProfile(
            id: account.username,
            display_name: account.displayName.isEmpty ? account.username : account.displayName,
            images: account.avatarURL.map { [SpotifyImage(url: $0)] }
        )
    }

    func records(uris: [String]) async throws -> [String: Data] {
        var seen = Set<String>()
        let wanted = uris.filter { Metadata.kind(ofURI: $0) != nil && seen.insert($0).inserted }
        guard !wanted.isEmpty else { return [:] }
        let url = try await spclient(Metadata.path)
        let batches = stride(from: 0, to: wanted.count, by: Metadata.batchSize).map { Array(wanted[$0..<min($0 + Metadata.batchSize, wanted.count)]) }
        return try await withThrowingTaskGroup(of: [String: Data].self) { group in
            var found: [String: Data] = [:]
            var pending = batches.makeIterator()
            func start() {
                guard let batch = pending.next() else { return }
                group.addTask {
                    Metadata.response(try await self.send(
                        "POST", url, accept: "application/x-protobuf", contentType: "application/x-protobuf", body: Metadata.request(uris: batch)
                    ))
                }
            }
            for _ in 0..<4 { start() }
            while let part = try await group.next() {
                found.merge(part) { first, _ in first }
                start()
            }
            return found
        }
    }

    public func tracks(uris: [String]) async throws -> [Track] {
        let found = try await records(uris: uris.filter { trackCache[$0] == nil })
        if trackCache.count + found.count > 6000 { trackCache.removeAll() }
        for (uri, data) in found {
            guard var track = Metadata.track(data) else { continue }
            track.uri = uri
            track.id = SpotifyID.id(ofURI: uri)
            trackCache[uri] = track
        }
        return uris.compactMap { trackCache[$0] }
    }

    func albums(uris: [String]) async throws -> [AlbumRecord] {
        let found = try await records(uris: uris)
        return uris.compactMap { found[$0].flatMap(Metadata.album) }
    }

    public func playlists() async throws -> [Playlist] {
        let account = try await currentAccount()
        var playlists: [Playlist] = []
        var folderStack: [(id: String, name: String)] = []
        var offset = 0
        for _ in 0..<10 {
            let path = "/playlist/v2/user/\(Self.escaped(account.username))/rootlist?decorate=revision,attributes,length,owner,capabilities,status_code&from=\(offset)&length=500"
            guard let page = SessionParsing.rootlist(
                try await send("GET", try await spclient(path), accept: "application/json"),
                account: account,
                folderStack: &folderStack
            ) else {
                throw SpotifyError.decoding("your playlists")
            }
            playlists += page.playlists
            offset += page.itemCount
            if page.itemCount == 0 || offset >= page.length { break }
        }
        return playlists
    }

    public func playlistTracks(id: String) async throws -> [Track] {
        var uris: [String] = []
        var offset = 0
        let safeID = Self.segment(id)
        while offset < 3000 {
            let path = "/playlist/v2/playlist/\(safeID)?decorate=revision,length,attributes,owner,capabilities&from=\(offset)&length=500"
            guard let page = SessionParsing.playlistPage(try await send("GET", try await spclient(path), accept: "application/json")) else {
                throw SpotifyError.decoding("playlist \(id)")
            }
            uris += page.trackURIs
            offset += page.itemCount
            if page.itemCount == 0 || offset >= page.length { break }
        }
        return try await tracks(uris: uris)
    }

    public func playlistDetail(id: String) async throws -> PlaylistDetail {
        var uris: [String] = []
        var offset = 0
        var meta: Playlist?
        let safeID = Self.segment(id)
        while offset < 3000 {
            let path = "/playlist/v2/playlist/\(safeID)?decorate=revision,length,attributes,owner,capabilities&from=\(offset)&length=500"
            let data = try await send("GET", try await spclient(path), accept: "application/json")
            if meta == nil {
                guard let parsed = SessionParsing.playlistMeta(data, id: id, account: try? await currentAccount()) else {
                    throw SpotifyError.decoding("playlist \(id)")
                }
                meta = parsed
            }
            guard let page = SessionParsing.playlistPage(data) else {
                throw SpotifyError.decoding("playlist \(id)")
            }
            uris += page.trackURIs
            offset += page.itemCount
            if page.itemCount == 0 || offset >= page.length { break }
        }
        guard let playlist = meta else { throw SpotifyError.decoding("playlist \(id)") }
        return PlaylistDetail(playlist: playlist, tracks: try await tracks(uris: uris))
    }

    func collection(_ set: String) async throws -> [CollectionRow] {
        if let cached = collections[set], Date().timeIntervalSince(cached.readAt) < 60 { return cached.rows }
        let account = try await currentAccount()
        let url = try await spclient("/collection/v2/paging")
        var rows: [CollectionRow] = []
        var token = ""
        for _ in 0..<200 {
            let data = try await send(
                "POST", url, accept: CollectionRequests.contentType, contentType: CollectionRequests.contentType,
                body: CollectionRequests.page(user: account.username, set: set, token: token)
            )
            guard let page = SessionParsing.collectionPage(data) else { throw SpotifyError.decoding("your library") }
            rows += page.rows.filter { !$0.removed && !$0.uri.isEmpty }
            if page.next.isEmpty || page.next == token { break }
            token = page.next
        }
        let sorted = rows.enumerated().sorted { ($0.element.addedAt, $1.offset) > ($1.element.addedAt, $0.offset) }.map(\.element)
        collections[set] = (Date(), sorted)
        return sorted
    }

    public func likedTracks() async throws -> [Track] {
        try await tracks(uris: Array(try await collection("collection").map(\.uri).filter { $0.hasPrefix("spotify:track:") }.prefix(3000)))
    }

    public func libraryAlbums(limit: Int) async throws -> [AlbumRef] {
        try await albums(uris: Array(try await collection("collection").map(\.uri).filter { $0.hasPrefix("spotify:album:") }.prefix(limit))).map(\.album)
    }

    public func libraryArtists() async throws -> [ArtistRef] {
        let uris = Array(try await collection("artist").map(\.uri).filter { $0.hasPrefix("spotify:artist:") }.prefix(1000))
        let found = try await records(uris: uris)
        return uris.compactMap { found[$0].flatMap { Metadata.artist($0, country: "") }?.artist }
    }

    public func newReleases(limit: Int = 20) async throws -> [AlbumRef] {
        let maxCount = max(0, limit)
        do {
            let found = try await query(
                "queryWhatsNewFeed",
                variablesJSON: #"{"offset":0,"limit":50,"onlyUnPlayedItems":false,"includedContentTypes":["ALBUM"],"includeEpisodeContentRatingsV2":false}"#,
                parse: SessionParsing.whatsNewAlbums
            )
            return Array(found.prefix(maxCount))
        } catch let failure {
            if case SpotifyError.signInFailed = failure { throw failure }
            do {
                let artistURIs = Array(
                    try await collection("artist").map(\.uri).filter { $0.hasPrefix("spotify:artist:") }.prefix(100)
                )
                guard !artistURIs.isEmpty else { return [] }
                let artistRecords = try await records(uris: artistURIs)
                var seen = Set<String>()
                var candidateURIs: [String] = []
                for uri in artistURIs {
                    guard let data = artistRecords[uri], let record = Metadata.artist(data, country: "") else { continue }
                    for albumURI in Array(record.albums.prefix(2)) + Array(record.singles.prefix(2)) {
                        if seen.insert(albumURI).inserted {
                            candidateURIs.append(albumURI)
                        }
                    }
                }
                guard !candidateURIs.isEmpty else { return [] }
                let sorted = try await albums(uris: candidateURIs)
                    .map(\.album)
                    .sorted { ($0.release_date ?? "") > ($1.release_date ?? "") }
                return Array(sorted.prefix(maxCount))
            } catch {
                throw failure
            }
        }
    }

    public func find(_ text: String) async throws -> SearchResults {
        let term = String(text.prefix(250))
        do {
            return try await query("searchDesktop", variablesJSON: #"{"searchTerm":\#(Self.quoted(term))"# + Self.searchVariables, parse: SessionParsing.search)
        } catch let failure {
            if case SpotifyError.signInFailed = failure { throw failure }
            let words = term.split(separator: " ").map { Self.escaped(String($0)) }.joined(separator: "+")
            guard let data = try? await send("GET", try await spclient("/context-resolve/v1/spotify:search:\(words)"), accept: "application/json"),
                  let uris = SessionParsing.resolvedTrackURIs(data), let tracks = try? await tracks(uris: Array(uris.prefix(50))), !tracks.isEmpty
            else { throw failure }
            return SearchResults(tracks: tracks)
        }
    }

    public func albumDetail(id: String) async throws -> AlbumDetail {
        guard let record = try await albums(uris: ["spotify:album:\(id)"]).first else { throw SpotifyError.decoding("album \(id)") }
        let tracks = try await tracks(uris: record.trackURIs).map { track in
            var track = track
            track.album = record.album
            return track
        }
        return AlbumDetail(album: record.album, tracks: tracks)
    }

    public func artistDetail(id: String) async throws -> ArtistDetail {
        let uri = "spotify:artist:\(id)"
        let country = (try? await currentAccount())?.country ?? ""
        guard let record = try await records(uris: [uri])[uri].flatMap({ Metadata.artist($0, country: country) }) else {
            throw SpotifyError.decoding("artist \(id)")
        }
        let albumURIs = Array(record.albums.prefix(60))
        let singleURIs = Array(record.singles.prefix(40))
        async let popular = tracks(uris: Array(record.popular.prefix(10)))
        let found = Dictionary(try await albums(uris: albumURIs + singleURIs).map { ($0.album.uri, $0.album) }, uniquingKeysWith: { first, _ in first })
        func newestFirst(_ uris: [String]) -> [AlbumRef] {
            var seen = Set<String>()
            return uris.compactMap { seen.insert($0).inserted ? found[$0] : nil }
                .sorted { ($0.release_date ?? "") > ($1.release_date ?? "") }
        }
        return ArtistDetail(
            artist: record.artist, popular: (try? await popular) ?? [], albums: newestFirst(albumURIs), singles: newestFirst(singleURIs)
        )
    }

    public func recentTracks() async throws -> [Track] {
        let account = try await currentAccount()
        let path = "/recently-played/v3/user/\(Self.escaped(account.username))/recently-played?format=json&offset=0&limit=50&filter=default,collection-new-episodes"
        guard let uris = SessionParsing.recentTrackURIs(try await send("GET", try await spclient(path), accept: "application/json")) else {
            throw SpotifyError.decoding("recently played")
        }
        return try await tracks(uris: uris)
    }

    public func contains(uris: [String]) async throws -> [Bool] {
        guard !uris.isEmpty else { return [] }
        let account = try await currentAccount()
        var answers = [Bool](repeating: false, count: uris.count)
        for set in ["collection", "artist"] {
            let indices = uris.indices.filter { CollectionRequests.set(forURI: uris[$0]) == set }
            guard !indices.isEmpty else { continue }
            let url = try await spclient("/collection/v2/contains")
            for start in stride(from: 0, to: indices.count, by: 100) {
                let chunk = Array(indices[start..<min(start + 100, indices.count)])
                let data = try await send(
                    "POST", url, accept: CollectionRequests.contentType, contentType: CollectionRequests.contentType,
                    body: CollectionRequests.contains(user: account.username, set: set, uris: chunk.map { uris[$0] })
                )
                guard let found = SessionParsing.containsAnswers(data), found.count == chunk.count else {
                    throw SpotifyError.decoding("your library")
                }
                for (index, answer) in zip(chunk, found) { answers[index] = answer }
            }
        }
        let playlistIndices = uris.indices.filter { uris[$0].hasPrefix("spotify:playlist:") }
        if !playlistIndices.isEmpty {
            let known = Set(try await playlists().map(\.uri))
            for index in playlistIndices {
                answers[index] = known.contains(uris[index])
            }
        }
        return answers
    }

    public func save(_ saved: Bool, uris: [String]) async throws {
        guard !uris.isEmpty else { return }
        let account = try await currentAccount()
        for set in ["collection", "artist"] {
            let chosen = uris.filter { CollectionRequests.set(forURI: $0) == set }
            guard !chosen.isEmpty else { continue }
            let url = try await spclient("/collection/v2/write")
            for start in stride(from: 0, to: chosen.count, by: 100) {
                _ = try await send(
                    "POST", url, accept: CollectionRequests.contentType, contentType: CollectionRequests.contentType,
                    body: CollectionRequests.write(
                        user: account.username, set: set, uris: Array(chosen[start..<min(start + 100, chosen.count)]),
                        saved: saved, nowSeconds: nowSeconds
                    )
                )
            }
            collections[set] = nil
        }
        let playlistURIs = uris.filter { $0.hasPrefix("spotify:playlist:") }
        if !playlistURIs.isEmpty {
            let rootlistURL = try await spclient("/playlist/v2/user/\(Self.escaped(account.username))/rootlist/changes")
            for start in stride(from: 0, to: playlistURIs.count, by: 100) {
                let chunk = Array(playlistURIs[start..<min(start + 100, playlistURIs.count)])
                let body = saved
                    ? CollectionRequests.prepend(uris: chunk, user: account.username, nowMs: nowSeconds * 1000)
                    : CollectionRequests.remove(uris: chunk, user: account.username, nowMs: nowSeconds * 1000)
                _ = try await send("POST", rootlistURL, accept: "application/x-protobuf", contentType: "application/x-protobuf", body: body)
            }
        }
    }

    public func add(uris: [String], toPlaylist id: String) async throws {
        guard !uris.isEmpty else { return }
        let account = try await currentAccount()
        let url = try await spclient("/playlist/v2/playlist/\(Self.segment(id))/changes")
        for start in stride(from: 0, to: uris.count, by: 100) {
            let chunk = Array(uris[start..<min(start + 100, uris.count)])
            _ = try await send(
                "POST", url, accept: "application/x-protobuf", contentType: "application/x-protobuf",
                body: CollectionRequests.append(uris: chunk, user: account.username, nowMs: nowSeconds * 1000)
            )
        }
    }

    public func createPlaylist(name: String, description: String, isPublic: Bool) async throws -> Playlist {
        let account = try await currentAccount()
        let permission = isPublic ? "VIEWER" : "BLOCKED"
        let reply = try await send(
            "POST", try await spclient("/playlist/v2/playlist?base-permission=\(permission)"),
            accept: "application/x-protobuf", contentType: "application/x-protobuf",
            body: CollectionRequests.createPlaylist(name: name, description: description)
        )
        guard let uri = SessionParsing.createdPlaylistURI(reply) else {
            throw SpotifyError.decoding("new playlist")
        }
        let id = SpotifyID.id(ofURI: uri)
        _ = try await send(
            "POST", try await spclient("/playlist/v2/user/\(Self.escaped(account.username))/rootlist/changes"),
            accept: "application/x-protobuf", contentType: "application/x-protobuf",
            body: CollectionRequests.prepend(uris: [uri], user: account.username, nowMs: nowSeconds * 1000)
        )
        return Playlist(
            id: id, name: name, uri: uri,
            owner: Playlist.Owner(id: account.username, display_name: account.displayName.isEmpty ? account.username : account.displayName),
            description: description, trackCount: 0
        )
    }

    public func updatePlaylist(id: String, name: String, description: String) async throws {
        let account = try await currentAccount()
        _ = try await send(
            "POST", try await spclient("/playlist/v2/playlist/\(Self.segment(id))/changes"),
            accept: "application/x-protobuf", contentType: "application/x-protobuf",
            body: CollectionRequests.updateAttributes(name: name, description: description, user: account.username, nowMs: nowSeconds * 1000)
        )
    }

    public func remove(uris: [String], fromPlaylist id: String) async throws {
        guard !uris.isEmpty else { return }
        let account = try await currentAccount()
        let url = try await spclient("/playlist/v2/playlist/\(Self.segment(id))/changes")
        for start in stride(from: 0, to: uris.count, by: 100) {
            let chunk = Array(uris[start..<min(start + 100, uris.count)])
            _ = try await send(
                "POST", url, accept: "application/x-protobuf", contentType: "application/x-protobuf",
                body: CollectionRequests.remove(uris: chunk, user: account.username, nowMs: nowSeconds * 1000)
            )
        }
    }

    public func reorderPlaylist(id: String, rangeStart: Int, insertBefore: Int, rangeLength: Int) async throws {
        guard rangeLength > 0, rangeStart >= 0, insertBefore >= 0 else { return }
        let account = try await currentAccount()
        _ = try await send(
            "POST", try await spclient("/playlist/v2/playlist/\(Self.segment(id))/changes"),
            accept: "application/x-protobuf", contentType: "application/x-protobuf",
            body: CollectionRequests.move(
                fromIndex: rangeStart, length: rangeLength, toIndex: insertBefore,
                user: account.username, nowMs: nowSeconds * 1000
            )
        )
    }
}
