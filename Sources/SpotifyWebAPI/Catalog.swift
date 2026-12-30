import Foundation

public struct AlbumDetail: Sendable, Equatable {
    public var album: AlbumRef
    public var tracks: [Track]

    public init(album: AlbumRef, tracks: [Track]) {
        self.album = album
        self.tracks = tracks
    }
}

public struct ArtistDetail: Sendable, Equatable {
    public var artist: ArtistRef
    public var popular: [Track]
    public var albums: [AlbumRef]
    public var singles: [AlbumRef]

    public init(artist: ArtistRef, popular: [Track] = [], albums: [AlbumRef] = [], singles: [AlbumRef] = []) {
        self.artist = artist
        self.popular = popular
        self.albums = albums
        self.singles = singles
    }
}

public struct PlaylistDetail: Sendable, Equatable {
    public var playlist: Playlist
    public var tracks: [Track]

    public init(playlist: Playlist, tracks: [Track]) {
        self.playlist = playlist
        self.tracks = tracks
    }
}

public protocol MusicCatalog: Sendable {
    func profile() async throws -> UserProfile
    func playlists() async throws -> [Playlist]
    func playlistTracks(id: String) async throws -> [Track]
    func playlistDetail(id: String) async throws -> PlaylistDetail
    func tracks(uris: [String]) async throws -> [Track]
    func likedTracks() async throws -> [Track]
    func libraryAlbums(limit: Int) async throws -> [AlbumRef]
    func libraryArtists() async throws -> [ArtistRef]
    func find(_ text: String) async throws -> SearchResults
    func albumDetail(id: String) async throws -> AlbumDetail
    func artistDetail(id: String) async throws -> ArtistDetail
    func recentTracks() async throws -> [Track]
    func contains(uris: [String]) async throws -> [Bool]
    func save(_ saved: Bool, uris: [String]) async throws
    func add(uris: [String], toPlaylist id: String) async throws
    func createPlaylist(name: String, description: String, isPublic: Bool) async throws -> Playlist
    func updatePlaylist(id: String, name: String, description: String) async throws
    func remove(uris: [String], fromPlaylist id: String) async throws
    func reorderPlaylist(id: String, rangeStart: Int, insertBefore: Int, rangeLength: Int) async throws
}

extension SpotifyAPI: MusicCatalog {
    public func playlists() async throws -> [Playlist] {
        try await all(try await myPlaylists(), maxItems: 500, maxAge: 300)
    }

    public func playlistTracks(id: String) async throws -> [Track] {
        try await all(try await playlistItems(id), maxItems: 2000, maxAge: 300).map(\.track)
    }

    public func playlistDetail(id: String) async throws -> PlaylistDetail {
        async let playlist = playlist(id)
        async let tracks = playlistTracks(id: id)
        return try await PlaylistDetail(playlist: playlist, tracks: tracks)
    }

    public func tracks(uris: [String]) async throws -> [Track] {
        try await tracks(ids: uris.compactMap { $0.split(separator: ":").last.map(String.init) })
    }

    public func likedTracks() async throws -> [Track] {
        try await all(try await savedTracks(), maxItems: 1000, maxAge: 120).map(\.track)
    }

    public func libraryAlbums(limit: Int) async throws -> [AlbumRef] {
        try await all(try await savedAlbums(limit: min(50, max(1, limit))), maxItems: limit, maxAge: 300).prefix(limit).map(\.album)
    }

    public func libraryArtists() async throws -> [ArtistRef] {
        try await followedArtists().items
    }

    public func find(_ text: String) async throws -> SearchResults {
        try await search(text)
    }

    public func albumDetail(id: String) async throws -> AlbumDetail {
        let album = try await album(id)
        let tracks = try await all(try await albumTracks(id), maxAge: 86400).map { track in
            var track = track
            track.album = album
            return track
        }
        return AlbumDetail(album: album, tracks: tracks)
    }

    public func artistDetail(id: String) async throws -> ArtistDetail {
        let artist = try await artist(id)
        let albums = try await all(try await artistAlbums(id, groups: ["album"]), maxItems: 60, maxAge: 3600)
        return ArtistDetail(artist: artist, albums: albums, singles: try await artistAlbums(id, groups: ["single"]).items)
    }

    public func recentTracks() async throws -> [Track] {
        try await recentlyPlayed().items.map(\.track)
    }

    public func contains(uris: [String]) async throws -> [Bool] {
        try await libraryContains(uris: uris)
    }

    public func save(_ saved: Bool, uris: [String]) async throws {
        try await setSaved(saved, uris: uris)
    }

    public func add(uris: [String], toPlaylist id: String) async throws {
        try await addToPlaylist(id, uris: uris)
    }

    public func updatePlaylist(id: String, name: String, description: String) async throws {
        try await updatePlaylist(id, name: name, description: description)
    }

    public func remove(uris: [String], fromPlaylist id: String) async throws {
        try await removeFromPlaylist(id, uris: uris)
    }

    public func reorderPlaylist(id: String, rangeStart: Int, insertBefore: Int, rangeLength: Int) async throws {
        try await reorderPlaylist(id, rangeStart: rangeStart, insertBefore: insertBefore, rangeLength: rangeLength)
    }
}

public struct FallbackCatalog: MusicCatalog {
    public let primary: any MusicCatalog
    public let secondary: any MusicCatalog

    public init(primary: any MusicCatalog, secondary: any MusicCatalog) {
        self.primary = primary
        self.secondary = secondary
    }

    private func read<Value: Sendable>(_ work: @Sendable (any MusicCatalog) async throws -> Value) async throws -> Value {
        do {
            return try await work(primary)
        } catch is CancellationError {
            throw CancellationError()
        } catch SpotifyError.signInFailed(let reason) {
            throw SpotifyError.signInFailed(reason)
        } catch {
            guard let value = try? await work(secondary) else { throw error }
            return value
        }
    }

    private func write<Value: Sendable>(_ work: @Sendable (any MusicCatalog) async throws -> Value) async throws -> Value {
        do {
            return try await work(primary)
        } catch SpotifyError.http(let status, let message) where (400..<500).contains(status) && status != 401 && status != 408 {
            do {
                return try await work(secondary)
            } catch {
                throw SpotifyError.http(status: status, message: message)
            }
        }
    }

    public func profile() async throws -> UserProfile { try await read { try await $0.profile() } }
    public func playlists() async throws -> [Playlist] { try await read { try await $0.playlists() } }
    public func playlistTracks(id: String) async throws -> [Track] { try await read { try await $0.playlistTracks(id: id) } }
    public func playlistDetail(id: String) async throws -> PlaylistDetail { try await read { try await $0.playlistDetail(id: id) } }
    public func tracks(uris: [String]) async throws -> [Track] { try await read { try await $0.tracks(uris: uris) } }
    public func likedTracks() async throws -> [Track] { try await read { try await $0.likedTracks() } }
    public func libraryAlbums(limit: Int) async throws -> [AlbumRef] { try await read { try await $0.libraryAlbums(limit: limit) } }
    public func libraryArtists() async throws -> [ArtistRef] { try await read { try await $0.libraryArtists() } }
    public func find(_ text: String) async throws -> SearchResults { try await read { try await $0.find(text) } }
    public func albumDetail(id: String) async throws -> AlbumDetail { try await read { try await $0.albumDetail(id: id) } }
    public func artistDetail(id: String) async throws -> ArtistDetail { try await read { try await $0.artistDetail(id: id) } }
    public func recentTracks() async throws -> [Track] { try await read { try await $0.recentTracks() } }
    public func contains(uris: [String]) async throws -> [Bool] { try await read { try await $0.contains(uris: uris) } }
    public func save(_ saved: Bool, uris: [String]) async throws { try await write { try await $0.save(saved, uris: uris) } }
    public func add(uris: [String], toPlaylist id: String) async throws { try await write { try await $0.add(uris: uris, toPlaylist: id) } }
    public func createPlaylist(name: String, description: String, isPublic: Bool) async throws -> Playlist {
        try await write { try await $0.createPlaylist(name: name, description: description, isPublic: isPublic) }
    }
    public func updatePlaylist(id: String, name: String, description: String) async throws {
        try await write { try await $0.updatePlaylist(id: id, name: name, description: description) }
    }
    public func remove(uris: [String], fromPlaylist id: String) async throws {
        try await write { try await $0.remove(uris: uris, fromPlaylist: id) }
    }
    public func reorderPlaylist(id: String, rangeStart: Int, insertBefore: Int, rangeLength: Int) async throws {
        try await write { try await $0.reorderPlaylist(id: id, rangeStart: rangeStart, insertBefore: insertBefore, rangeLength: rangeLength) }
    }
}
