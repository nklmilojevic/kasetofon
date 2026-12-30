import Foundation
import Testing
@testable import SpotifyWebAPI

final class StubCatalog: MusicCatalog, @unchecked Sendable {
    private let lock = NSLock()
    private let name: String
    private let failure: SpotifyError?
    private(set) var calls: [String] = []

    init(_ name: String, failure: SpotifyError? = nil) {
        self.name = name
        self.failure = failure
    }

    private func record(_ call: String) throws {
        lock.withLock { calls.append(call) }
        if let failure { throw failure }
    }

    func profile() async throws -> UserProfile {
        try record("profile")
        return UserProfile(id: name)
    }

    func playlists() async throws -> [Playlist] {
        try record("playlists")
        return [Playlist(id: name, name: name, uri: "spotify:playlist:\(name)")]
    }

    func playlistTracks(id: String) async throws -> [Track] { try await tracks(uris: [id]) }

    func playlistDetail(id: String) async throws -> PlaylistDetail {
        try record("playlist")
        return PlaylistDetail(playlist: Playlist(id: id, name: name, uri: "spotify:playlist:\(id)"), tracks: [])
    }

    func tracks(uris: [String]) async throws -> [Track] {
        try record("tracks")
        return uris.map { Track(id: $0, name: name, uri: $0, duration_ms: 1) }
    }

    func likedTracks() async throws -> [Track] { try await tracks(uris: ["liked"]) }

    func libraryAlbums(limit: Int) async throws -> [AlbumRef] {
        try record("albums")
        return []
    }

    func libraryArtists() async throws -> [ArtistRef] {
        try record("artists")
        return []
    }

    func find(_ text: String) async throws -> SearchResults {
        try record("find")
        return SearchResults(artists: [ArtistRef(id: name, name: text, uri: "spotify:artist:\(name)")])
    }

    func albumDetail(id: String) async throws -> AlbumDetail {
        try record("album")
        return AlbumDetail(album: AlbumRef(id: id, name: name, uri: "spotify:album:\(id)"), tracks: [])
    }

    func artistDetail(id: String) async throws -> ArtistDetail {
        try record("artist")
        return ArtistDetail(artist: ArtistRef(id: id, name: name, uri: "spotify:artist:\(id)"))
    }

    func recentTracks() async throws -> [Track] { try await tracks(uris: ["recent"]) }

    func contains(uris: [String]) async throws -> [Bool] {
        try record("contains")
        return uris.map { _ in true }
    }

    func save(_ saved: Bool, uris: [String]) async throws { try record("save") }
    func add(uris: [String], toPlaylist id: String) async throws { try record("add") }

    func createPlaylist(name: String, description: String, isPublic: Bool) async throws -> Playlist {
        try record("create")
        return Playlist(id: self.name, name: name, uri: "spotify:playlist:\(self.name)", description: description, trackCount: 0)
    }

    func updatePlaylist(id: String, name: String, description: String) async throws { try record("update") }
    func remove(uris: [String], fromPlaylist id: String) async throws { try record("remove") }
    func reorderPlaylist(id: String, rangeStart: Int, insertBefore: Int, rangeLength: Int) async throws { try record("reorder") }
}

@Suite struct Fallback {
    @Test func aWorkingPrimaryIsTheOnlyOneAsked() async throws {
        let primary = StubCatalog("session")
        let secondary = StubCatalog("web")
        let catalog = FallbackCatalog(primary: primary, secondary: secondary)
        #expect(try await catalog.playlists().map(\.name) == ["session"])
        try await catalog.save(true, uris: ["spotify:track:a"])
        #expect(secondary.calls.isEmpty)
    }

    @Test func readsFallBackWhenThePrimaryFails() async throws {
        let secondary = StubCatalog("web")
        let catalog = FallbackCatalog(primary: StubCatalog("session", failure: .http(status: 500, message: "down")), secondary: secondary)
        #expect(try await catalog.profile().id == "web")
        #expect(try await catalog.find("q").artists?.items.first?.id == "web")
        #expect(try await catalog.albumDetail(id: "a").album.name == "web")
        #expect(try await catalog.artistDetail(id: "r").artist.name == "web")
        #expect(try await catalog.playlistDetail(id: "p").playlist.name == "web")
        #expect(try await catalog.contains(uris: ["spotify:track:a"]) == [true])
        #expect(secondary.calls == ["profile", "find", "album", "artist", "playlist", "contains"])
    }

    @Test func thePrimaryFailureIsReportedWhenBothFail() async {
        let catalog = FallbackCatalog(
            primary: StubCatalog("session", failure: .decoding("first")), secondary: StubCatalog("web", failure: .decoding("second"))
        )
        await #expect(throws: SpotifyError.decoding("first")) { try await catalog.likedTracks() }
    }

    @Test func aLostSignInIsNotHiddenByTheSecondary() async {
        let secondary = StubCatalog("web")
        let catalog = FallbackCatalog(primary: StubCatalog("session", failure: .signInFailed("revoked")), secondary: secondary)
        await #expect(throws: SpotifyError.signInFailed("revoked")) { try await catalog.playlists() }
        #expect(secondary.calls.isEmpty)
    }

    @Test func writesFallBackOnlyWhenThePrimarySurelyRefused() async throws {
        let refusedThenWeb = StubCatalog("web")
        try await FallbackCatalog(primary: StubCatalog("session", failure: .http(status: 400, message: "no")), secondary: refusedThenWeb)
            .add(uris: ["spotify:track:a"], toPlaylist: "p")
        #expect(refusedThenWeb.calls == ["add"])

        let unsure = StubCatalog("web")
        let catalog = FallbackCatalog(primary: StubCatalog("session", failure: .http(status: 502, message: "maybe")), secondary: unsure)
        await #expect(throws: SpotifyError.http(status: 502, message: "maybe")) { try await catalog.add(uris: ["spotify:track:a"], toPlaylist: "p") }
        await #expect(throws: SpotifyError.transport("offline")) {
            try await FallbackCatalog(primary: StubCatalog("session", failure: .transport("offline")), secondary: unsure).save(true, uris: ["spotify:track:a"])
        }
        #expect(unsure.calls.isEmpty)
    }

    @Test func aRefusedWriteReportsThePrimaryFailureWhenTheSecondaryFailsToo() async {
        let catalog = FallbackCatalog(
            primary: StubCatalog("session", failure: .http(status: 403, message: "first")), secondary: StubCatalog("web", failure: .decoding("second"))
        )
        await #expect(throws: SpotifyError.http(status: 403, message: "first")) { try await catalog.save(false, uris: ["spotify:track:a"]) }
        await #expect(throws: SpotifyError.http(status: 403, message: "first")) {
            _ = try await catalog.createPlaylist(name: "Mix", description: "", isPublic: false)
        }
        await #expect(throws: SpotifyError.http(status: 403, message: "first")) {
            try await catalog.updatePlaylist(id: "p", name: "Mix", description: "")
        }
        await #expect(throws: SpotifyError.http(status: 403, message: "first")) {
            try await catalog.remove(uris: ["spotify:track:a"], fromPlaylist: "p")
        }
        await #expect(throws: SpotifyError.http(status: 403, message: "first")) {
            try await catalog.reorderPlaylist(id: "p", rangeStart: 0, insertBefore: 2, rangeLength: 1)
        }
    }

    @Test func playlistManagementWritesFallBackOnlyOnRefusal() async throws {
        let secondary = StubCatalog("web")
        let refused = FallbackCatalog(primary: StubCatalog("session", failure: .http(status: 403, message: "no")), secondary: secondary)
        let created = try await refused.createPlaylist(name: "Mix", description: "notes", isPublic: true)
        #expect(created.id == "web")
        try await refused.updatePlaylist(id: "p", name: "New", description: "desc")
        try await refused.remove(uris: ["spotify:track:a"], fromPlaylist: "p")
        try await refused.reorderPlaylist(id: "p", rangeStart: 0, insertBefore: 2, rangeLength: 1)
        #expect(secondary.calls == ["create", "update", "remove", "reorder"])

        let untouched = StubCatalog("web")
        let unsure = FallbackCatalog(primary: StubCatalog("session", failure: .http(status: 503, message: "maybe")), secondary: untouched)
        await #expect(throws: SpotifyError.http(status: 503, message: "maybe")) {
            _ = try await unsure.createPlaylist(name: "Mix", description: "", isPublic: false)
        }
        await #expect(throws: SpotifyError.http(status: 503, message: "maybe")) {
            try await unsure.updatePlaylist(id: "p", name: "New", description: "")
        }
        await #expect(throws: SpotifyError.http(status: 503, message: "maybe")) {
            try await unsure.remove(uris: ["spotify:track:a"], fromPlaylist: "p")
        }
        await #expect(throws: SpotifyError.http(status: 503, message: "maybe")) {
            try await unsure.reorderPlaylist(id: "p", rangeStart: 0, insertBefore: 2, rangeLength: 1)
        }
        await #expect(throws: SpotifyError.http(status: 408, message: "timeout")) {
            _ = try await FallbackCatalog(
                primary: StubCatalog("session", failure: .http(status: 408, message: "timeout")), secondary: untouched
            ).createPlaylist(name: "Mix", description: "", isPublic: false)
        }
        #expect(untouched.calls.isEmpty)
    }
}

@Suite struct WebCatalog {
    func api(_ server: FakeServer) -> SpotifyAPI {
        let auth = SpotifyAuth(clientID: "cid", store: MemoryStore(validTokens()), transport: server.transport, now: { fixedNow })
        return SpotifyAPI(auth: auth, transport: server.transport, sleep: { _ in })
    }

    @Test func albumDetailJoinsTheAlbumWithItsTracks() async throws {
        let server = FakeServer([
            .init(body: #"{"id":"al","name":"Album","uri":"spotify:album:al","release_date":"2020-01-01","artists":[{"id":"a","name":"Band","uri":"spotify:artist:a"}]}"#),
            .init(body: #"{"items":[{"id":"t1","name":"Song","uri":"spotify:track:t1","duration_ms":1000,"artists":[]}],"total":1,"next":null}"#),
        ])
        let detail = try await api(server).albumDetail(id: "al")
        #expect(detail.album.year == "2020")
        #expect(detail.tracks.map(\.album?.name) == ["Album"])
        #expect(server.requests.map(\.url?.path) == ["/v1/albums/al", "/v1/albums/al/tracks"])
    }

    @Test func tracksAreLookedUpByTheIDsInTheirURIs() async throws {
        let server = FakeServer([.init(body: #"{"tracks":[\#(Requests.track),null]}"#)])
        #expect(try await api(server).tracks(uris: ["spotify:track:t1", "spotify:track:t2"]).map(\.id) == ["t1"])
        #expect(server.requests[0].url?.query == "ids=t1,t2")
    }

    @Test func artistDetailHasAlbumsAndSinglesButNoPopularSongs() async throws {
        func albums(_ name: String) -> FakeServer.Reply {
            .init(body: #"{"items":[{"id":"\#(name)","name":"\#(name)","uri":"spotify:album:\#(name)"}],"total":1,"next":null}"#)
        }
        let server = FakeServer([.init(body: #"{"id":"a","name":"Band","uri":"spotify:artist:a"}"#), albums("Album"), albums("Single")])
        let detail = try await api(server).artistDetail(id: "a")
        #expect(detail.artist.name == "Band")
        #expect(detail.albums.map(\.name) == ["Album"])
        #expect(detail.singles.map(\.name) == ["Single"])
        #expect(detail.popular.isEmpty)
        #expect(server.requests.map(\.url?.query) == [nil, "include_groups=album&limit=10&offset=0", "include_groups=single&limit=10&offset=0"])
    }

    @Test func playlistDetailFetchesPlaylistMetadataAndTracks() async throws {
        final class RecordedPaths: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String] = []
            func append(_ path: String) { lock.withLock { values.append(path) } }
            var all: [String] { lock.withLock { values } }
        }
        let paths = RecordedPaths()
        let transport: HTTPTransport = { request in
            let path = request.url?.path ?? ""
            paths.append(path)
            let body: String
            switch path {
            case "/v1/playlists/p1":
                body = #"{"id":"p1","name":"Roadtrip","uri":"spotify:playlist:p1","description":"long drive","owner":{"id":"u1","display_name":"Driver"},"images":[{"url":"https://i.scdn.co/image/cover","width":640,"height":640}],"tracks":{"total":1}}"#
            case "/v1/playlists/p1/items":
                body = #"{"items":[{"track":\#(Requests.track)}],"total":1,"next":null}"#
            default:
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let auth = SpotifyAuth(clientID: "cid", store: MemoryStore(validTokens()), transport: transport, now: { fixedNow })
        let client = SpotifyAPI(auth: auth, transport: transport, sleep: { _ in })

        let detail = try await client.playlistDetail(id: "p1")
        #expect(detail.playlist.id == "p1")
        #expect(detail.playlist.name == "Roadtrip")
        #expect(detail.playlist.description == "long drive")
        #expect(detail.playlist.owner == Playlist.Owner(id: "u1", display_name: "Driver"))
        #expect(detail.playlist.trackCount == 1)
        #expect(detail.playlist.images?.first?.url.absoluteString == "https://i.scdn.co/image/cover")
        #expect(detail.tracks.map(\.name) == ["Song"])
        #expect(Set(paths.all) == ["/v1/playlists/p1", "/v1/playlists/p1/items"])
    }
}
