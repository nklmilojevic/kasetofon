import Foundation
import Testing
import SpotifyWebAPI
@testable import SpotifySession

final class RoutedServer: @unchecked Sendable {
    private let lock = NSLock()
    private let route: @Sendable (URLRequest) -> FakeServer.Reply
    private(set) var requests: [URLRequest] = []

    init(_ route: @escaping @Sendable (URLRequest) -> FakeServer.Reply) { self.route = route }

    var transport: HTTPTransport {
        { [self] request in
            lock.withLock { requests.append(request) }
            let reply = request.url?.host == "apresolve.spotify.com" ? resolved : route(request)
            return (reply.body, HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!)
        }
    }

    func requests(to path: String) -> [URLRequest] { lock.withLock { requests.filter { $0.url?.path == path } } }

    var client: SpotifySessionClient {
        let tokens = SpotifyTokens(accessToken: "access", refreshToken: "refresh", expiresAt: Date().addingTimeInterval(3600))
        return SpotifySessionClient(auth: SpotifySessionClient.makeAuth(store: MemoryStore(tokens), transport: transport), transport: transport)
    }
}

enum Fixture {
    static func gid(_ seed: UInt8) -> Data { Data((0..<16).map { UInt8($0) &+ seed }) }
    static func id(_ seed: UInt8) -> String { SpotifyID.base62(gid(seed))! }
    static func zigzag(_ value: Int) -> UInt64 { UInt64(bitPattern: Int64((value << 1) ^ (value >> 63))) }

    static func imageGroup(_ writer: inout ProtoWriter, field: Int) {
        writer.message(field) { group in
            for (byte, width) in [(UInt8(0xAB), 640), (0x01, 64)] {
                group.message(1) { image in
                    image.bytes(1, Data([byte, 0xCD]))
                    image.uint(3, zigzag(width))
                    image.uint(4, zigzag(width))
                }
            }
        }
    }

    static func artistFields(_ writer: inout ProtoWriter, seed: UInt8, name: String) {
        writer.bytes(1, gid(seed))
        writer.string(2, name)
    }

    static func albumFields(_ writer: inout ProtoWriter, seed: UInt8, name: String, year: Int = 2013, month: Int = 5) {
        writer.bytes(1, gid(seed))
        writer.string(2, name)
        writer.message(3) { artistFields(&$0, seed: 30, name: "The Band") }
        writer.uint(4, 1)
        writer.message(6) { date in
            date.uint(1, zigzag(year))
            date.uint(2, zigzag(month))
        }
        imageGroup(&writer, field: 17)
    }

    static func track(seed: UInt8, name: String) -> Data {
        var writer = ProtoWriter()
        writer.bytes(1, gid(seed))
        writer.string(2, name)
        writer.message(3) { albumFields(&$0, seed: 20, name: "The Album") }
        writer.message(4) { artistFields(&$0, seed: 30, name: "The Band") }
        writer.message(4) { artistFields(&$0, seed: 31, name: "A Guest") }
        writer.uint(5, zigzag(3))
        writer.uint(7, zigzag(215_000))
        writer.bool(9, true)
        return writer.data
    }

    static func album(seed: UInt8, name: String, tracks: [UInt8], year: Int = 2013) -> Data {
        var writer = ProtoWriter()
        albumFields(&writer, seed: seed, name: name, year: year)
        writer.message(11) { disc in
            for track in tracks { disc.message(3) { $0.bytes(1, gid(track)) } }
        }
        return writer.data
    }

    static func artist() -> Data {
        var writer = ProtoWriter()
        artistFields(&writer, seed: 30, name: "The Band")
        for (country, tracks) in [("ZZ", [UInt8(1)]), ("RS", [2, 1])] {
            writer.message(4) { chart in
                chart.string(1, country)
                for track in tracks { chart.message(2) { $0.bytes(1, gid(track)) } }
            }
        }
        for (field, albums) in [(5, [UInt8(20), 21]), (6, [22])] {
            for album in albums {
                writer.message(field) { group in
                    group.message(1) { $0.bytes(1, gid(album)) }
                    group.message(1) { $0.bytes(1, gid(album &+ 100)) }
                }
            }
        }
        imageGroup(&writer, field: 17)
        return writer.data
    }

    static func metadata(_ records: [(String, Data)]) -> Data {
        var writer = ProtoWriter()
        writer.message(2) { array in
            for (uri, value) in records {
                array.message(3) { entity in
                    entity.message(1) { $0.uint(1, 200) }
                    entity.string(2, uri)
                    entity.message(3) { any in
                        any.string(1, "type.googleapis.com/spotify.metadata")
                        any.bytes(2, value)
                    }
                }
            }
            array.message(3) { entity in
                entity.message(1) { $0.uint(1, 404) }
                entity.string(2, "spotify:track:gone")
            }
        }
        return writer.data
    }

    static func requestedURIs(_ request: URLRequest) -> [String] {
        ((try? ProtoReader.fields(request.httpBody ?? Data())) ?? []).all(2).compactMap { $0.fields.first(1)?.string }
    }

    static func metadataReply(_ request: URLRequest, _ known: [String: Data]) -> FakeServer.Reply {
        .init(body: metadata(requestedURIs(request).compactMap { uri in known[uri].map { (uri, $0) } }))
    }

    static let profile = Data(#"{"data":{"me":{"profile":{"name":"Test Person","uri":"spotify:user:tester","username":"tester"}}}}"#.utf8)
    static let productState = Data(#"{"country":"RS","product":"premium"}"#.utf8)

    static func account(_ request: URLRequest) -> FakeServer.Reply? {
        if request.url?.host == "api-partner.spotify.com", String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("profileAttributes") {
            return .init(body: profile)
        }
        if request.url?.path == "/melody/v1/product_state" { return .init(body: productState) }
        return nil
    }
}

@Suite struct Identifiers {
    @Test func base62MatchesAKnownTrackID() {
        let gid = SpotifyID.gid("4u7EnebtmKWzUH433cf5Qv")
        #expect(gid?.count == 16)
        #expect(gid.flatMap(SpotifyID.base62) == "4u7EnebtmKWzUH433cf5Qv")
        #expect(SpotifyID.base62(Data(repeating: 0, count: 16)) == String(repeating: "0", count: 22))
        #expect(SpotifyID.base62(Data([1, 2, 3])) == nil)
        #expect(SpotifyID.gid("not an id") == nil)
    }

    @Test func zigzagIntegersDecode() {
        #expect(ProtoField(number: 1, value: Fixture.zigzag(215_000), bytes: Data()).signed == 215_000)
        #expect(ProtoField(number: 1, value: Fixture.zigzag(-2), bytes: Data()).signed == -2)
    }
}

@Suite struct MetadataParsing {
    @Test func trackCarriesArtistsAlbumArtworkAndDuration() throws {
        let track = try #require(Metadata.track(Fixture.track(seed: 1, name: "Song")))
        #expect(track.uri == "spotify:track:\(Fixture.id(1))")
        #expect(track.name == "Song")
        #expect(track.duration_ms == 215_000)
        #expect(track.track_number == 3)
        #expect(track.explicit == true)
        #expect(track.artistNames == "The Band, A Guest")
        #expect(track.artists[1].uri == "spotify:artist:\(Fixture.id(31))")
        #expect(track.album?.name == "The Album")
        #expect(track.album?.uri == "spotify:album:\(Fixture.id(20))")
        #expect(track.album?.release_date == "2013-05")
        #expect(track.album?.year == "2013")
        #expect(track.album?.images?.map(\.width) == [64, 640])
        #expect(track.album?.images?.url(atLeast: 300)?.absoluteString == "https://i.scdn.co/image/abcd")
    }

    @Test func albumListsItsTracksInOrder() throws {
        let record = try #require(Metadata.album(Fixture.album(seed: 20, name: "The Album", tracks: [2, 1])))
        #expect(record.album.artistNames == "The Band")
        #expect(record.album.album_type == "album")
        #expect(record.album.total_tracks == 2)
        #expect(record.trackURIs == ["spotify:track:\(Fixture.id(2))", "spotify:track:\(Fixture.id(1))"])
    }

    @Test func artistPrefersTheAccountCountryForPopularSongs() throws {
        let local = try #require(Metadata.artist(Fixture.artist(), country: "RS"))
        #expect(local.artist.name == "The Band")
        #expect(local.artist.images?.count == 2)
        #expect(local.popular == ["spotify:track:\(Fixture.id(2))", "spotify:track:\(Fixture.id(1))"])
        #expect(local.albums == ["spotify:album:\(Fixture.id(20))", "spotify:album:\(Fixture.id(21))"])
        #expect(local.singles == ["spotify:album:\(Fixture.id(22))"])
        #expect(Metadata.artist(Fixture.artist(), country: "US")?.popular == ["spotify:track:\(Fixture.id(1))"])
    }

    @Test func garbageIsNotARecord() {
        #expect(Metadata.track(Data([0xFF, 0xFF])) == nil)
        #expect(Metadata.album(Data()) == nil)
        #expect(Metadata.artist(Data("nope".utf8), country: "") == nil)
    }

    @Test func requestNamesEachEntityWithItsKind() throws {
        let entities = try ProtoReader.fields(Metadata.request(uris: ["spotify:track:t", "spotify:album:a", "spotify:artist:r", "spotify:local:x"])).all(2)
        #expect(entities.map { $0.fields.first(1)?.string } == ["spotify:track:t", "spotify:album:a", "spotify:artist:r"])
        #expect(entities.map { $0.fields.first(2)?.fields.first(1)?.value } == [10, 9, 8])
    }

    @Test func responseSkipsEntitiesWithoutData() {
        let found = Metadata.response(Fixture.metadata([("spotify:track:a", Data([1, 2]))]))
        #expect(found == ["spotify:track:a": Data([1, 2])])
    }
}

@Suite struct LibraryParsing {
    static let rootlist = #"""
    {"length":5,"contents":{"items":[
      {"uri":"spotify:playlist:own1"},{"uri":"spotify:start-group:abc:Folder"},{"uri":"spotify:playlist:theirs"},
      {"uri":"spotify:end-group:abc"},{"uri":"spotify:playlist:gone"}],
     "metaItems":[
      {"attributes":{"name":"Mine","description":"notes","picture":"q80B"},"length":12,"ownerUsername":"tester","statusCode":200},
      {},
      {"attributes":{"name":"Theirs","pictureSize":[{"targetName":"small","url":"https://img.example/s"},{"targetName":"large","url":"https://img.example/l"}]},"length":3,"ownerUsername":"spotify","statusCode":200},
      {},
      {"statusCode":403}]}}
    """#

    @Test func rootlistKeepsReadablePlaylistsAndTracksFolders() throws {
        let account = SessionAccount(username: "tester", displayName: "Test Person")
        let page = try #require(SessionParsing.rootlist(Data(Self.rootlist.utf8), account: account))
        #expect(page.itemCount == 5 && page.length == 5)
        #expect(page.playlists.map(\.id) == ["own1", "theirs"])
        #expect(page.playlists[0].owner == Playlist.Owner(id: "tester", display_name: "Test Person"))
        #expect(page.playlists[0].trackCount == 12)
        #expect(page.playlists[0].description == "notes")
        #expect(page.playlists[0].images?.first?.url.absoluteString == "https://i.scdn.co/image/abcd01")
        #expect(page.playlists[0].folderPath == nil)
        #expect(page.playlists[1].owner?.display_name == "Spotify")
        #expect(page.playlists[1].images?.url(atLeast: 300)?.absoluteString == "https://img.example/l")
        #expect(page.playlists[1].folderPath == ["Folder"])
    }

    @Test func rootlistParsesNestedAndPercentEncodedFolders() throws {
        let body = #"""
        {"length":11,"contents":{"items":[
          {"uri":"spotify:start-group:f1:My%20Favorites"},
          {"uri":"spotify:playlist:p1"},
          {"uri":"spotify:start-group:f2:Focus:Late%20Night"},
          {"uri":"spotify:playlist:p2"},
          {"uri":"spotify:end-group:f2"},
          {"uri":"spotify:start-group:f3:%20%20"},
          {"uri":"spotify:playlist:p3"},
          {"uri":"spotify:end-group:f3"},
          {"uri":"spotify:playlist:p4"},
          {"uri":"spotify:end-group:f1"},
          {"uri":"spotify:playlist:p5"}],
         "metaItems":[
          {},
          {"attributes":{"name":"P1"},"ownerUsername":"tester","statusCode":200},
          {},
          {"attributes":{"name":"P2"},"ownerUsername":"tester","statusCode":200},
          {},
          {},
          {"attributes":{"name":"P3"},"ownerUsername":"tester","statusCode":200},
          {},
          {"attributes":{"name":"P4"},"ownerUsername":"tester","statusCode":200},
          {},
          {"attributes":{"name":"P5"},"ownerUsername":"tester","statusCode":200}]}}
        """#
        let page = try #require(SessionParsing.rootlist(Data(body.utf8), account: nil))
        #expect(page.playlists.map(\.id) == ["p1", "p2", "p3", "p4", "p5"])
        #expect(page.playlists.map(\.folderPath) == [
            ["My Favorites"],
            ["My Favorites", "Focus:Late Night"],
            ["My Favorites", "Folder"],
            ["My Favorites"],
            nil,
        ])
    }

    @Test func playlistMetaMapsOwnerArtworkAndCount() throws {
        let account = SessionAccount(username: "tester", displayName: "Test Person")
        let ownBody = #"{"length":42,"ownerUsername":"tester","attributes":{"name":"My Mix","description":"favorites","picture":"q80B"}}"#
        let own = try #require(SessionParsing.playlistMeta(Data(ownBody.utf8), id: "p1", account: account))
        #expect(own == Playlist(
            id: "p1", name: "My Mix", uri: "spotify:playlist:p1",
            images: [SpotifyImage(url: URL(string: "https://i.scdn.co/image/abcd01")!)],
            owner: Playlist.Owner(id: "tester", display_name: "Test Person"),
            description: "favorites", trackCount: 42
        ))

        let editorialBody = #"{"length":10,"ownerUsername":"spotify","attributes":{"name":"Today's Hits","pictureSize":[{"targetName":"large","url":"https://img.example/l"}]}}"#
        let editorial = try #require(SessionParsing.playlistMeta(Data(editorialBody.utf8), id: "p2", account: account))
        #expect(editorial.owner == Playlist.Owner(id: "spotify", display_name: "Spotify"))
        #expect(editorial.images == [SpotifyImage(url: URL(string: "https://img.example/l")!, width: 640)])

        let otherBody = #"{"length":5,"ownerUsername":"friend","attributes":{"name":"Shared"}}"#
        #expect(SessionParsing.playlistMeta(Data(otherBody.utf8), id: "p3", account: nil)?.owner == Playlist.Owner(id: "friend", display_name: "friend"))
        #expect(SessionParsing.playlistMeta(Data(#"{"attributes":{}}"#.utf8), id: "p4", account: nil) == nil)
    }

    static let search = #"""
    {"data":{"searchV2":{
      "tracksV2":{"items":[{"item":{"data":{"uri":"spotify:track:t1","name":"Song","duration":{"totalMilliseconds":1000},
        "contentRating":{"label":"EXPLICIT"},"artists":{"items":[{"uri":"spotify:artist:r1","profile":{"name":"Band"}}]},
        "albumOfTrack":{"uri":"spotify:album:a1","name":"Record","coverArt":{"sources":[{"url":"https://img.example/c","width":300,"height":300}]}}}}},
        {"item":{"data":{"__typename":"NotFound"}}}]},
      "albumsV2":{"items":[{"data":{"uri":"spotify:album:a1","name":"Record","type":"ALBUM","date":{"year":2020},
        "artists":{"items":[{"uri":"spotify:artist:r1","profile":{"name":"Band"}}]},"coverArt":{"sources":[{"url":"https://img.example/c","width":300}]}}}]},
      "artists":{"items":[{"data":{"uri":"spotify:artist:r1","profile":{"name":"Band"},"visuals":{"avatarImage":{"sources":[{"url":"https://img.example/p","width":160}]}}}}]},
      "playlists":{"items":[{"data":{"uri":"spotify:playlist:p1","name":"This Is Band","description":"hits",
        "images":{"items":[{"sources":[{"url":"https://img.example/m","width":null}]}]},"ownerV2":{"data":{"name":"Spotify","username":"spotify"}}}},
        {"data":{"__typename":"NotFound"}}]}}}}
    """#

    @Test func searchMapsEveryKindOntoTheSharedModels() throws {
        let results = try #require(SessionParsing.search(Data(Self.search.utf8)))
        let track = try #require(results.tracks?.items.first)
        #expect(results.tracks?.items.count == 1)
        #expect(track.id == "t1" && track.duration_ms == 1000 && track.explicit == true)
        #expect(track.artists == [ArtistRef(id: "r1", name: "Band", uri: "spotify:artist:r1")])
        #expect(track.album?.id == "a1")
        #expect(track.album?.images?.first?.width == 300)
        #expect(results.albums?.items.first?.year == "2020")
        #expect(results.albums?.items.first?.artistNames == "Band")
        #expect(results.albums?.items.first?.album_type == "album")
        #expect(results.artists?.items.first?.images?.first?.url.absoluteString == "https://img.example/p")
        #expect(results.playlists?.items.map(\.name) == ["This Is Band"])
        #expect(results.playlists?.items.first?.owner == Playlist.Owner(id: "spotify", display_name: "Spotify"))
        #expect(SessionParsing.search(Data(#"{"errors":[{"message":"PersistedQueryNotFound"}]}"#.utf8)) == nil)
    }

    static let whatsNew = #"""
    {"data":{"whatsNewFeedItems":{"items":[
      {"content":{"__typename":"AlbumResponseWrapper","data":{
        "__typename":"Album","uri":"spotify:album:a1","name":"Fresh Drop","type":"ALBUM",
        "date":{"isoString":"2026-04-10T00:00:00Z"},
        "coverArt":{"sources":[{"url":"https://img.example/a1","width":640,"height":640}]},
        "artists":{"items":[{"uri":"spotify:artist:r1","profile":{"name":"Band"}}]}}}},
      {"content":{"__typename":"EpisodeResponseWrapper","data":{
        "__typename":"Episode","uri":"spotify:episode:e1","name":"Podcast Ep"}}},
      {"content":{"__typename":"AlbumResponseWrapper","data":{
        "__typename":"Album","uri":"spotify:album:a1","name":"Fresh Drop Duplicate","type":"ALBUM",
        "date":{"isoString":"2026-04-10T00:00:00Z"}}}},
      {"content":{"__typename":"AlbumResponseWrapper","data":{
        "__typename":"Album","uri":"spotify:album:a2","name":"Year Only Single","type":"SINGLE",
        "date":{"year":2025},
        "artists":{"items":[]}}}},
      {"content":{"__typename":"AlbumResponseWrapper","data":{"__typename":"NotFound"}}}]}}}
    """#

    @Test func whatsNewAlbumsParsesDeduplicatesAndSkipsNonAlbums() throws {
        let albums = try #require(SessionParsing.whatsNewAlbums(Data(Self.whatsNew.utf8)))
        #expect(albums.count == 2)
        #expect(albums[0] == AlbumRef(
            id: "a1",
            name: "Fresh Drop",
            uri: "spotify:album:a1",
            images: [SpotifyImage(url: URL(string: "https://img.example/a1")!, width: 640, height: 640)],
            artists: [ArtistRef(id: "r1", name: "Band", uri: "spotify:artist:r1")],
            album_type: "album",
            release_date: "2026-04-10"
        ))
        #expect(albums[1] == AlbumRef(
            id: "a2",
            name: "Year Only Single",
            uri: "spotify:album:a2",
            images: nil,
            artists: nil,
            album_type: "single",
            release_date: "2025"
        ))
        #expect(SessionParsing.whatsNewAlbums(Data(#"{"errors":[{"message":"PersistedQueryNotFound"}]}"#.utf8)) == nil)
        #expect(SessionParsing.whatsNewAlbums(Data(#"{"data":{}}"#.utf8)) == nil)
    }

    @Test func recentlyPlayedKeepsEachSongOnce() {
        let body = #"{"playContexts":[{"uri":"spotify:album:a","lastPlayedTrackUri":"spotify:track:1"},{"uri":"spotify:playlist:p","lastPlayedTrackUri":"spotify:track:1"},{"uri":"spotify:show:s","lastPlayedTrackUri":"spotify:episode:e"},{"uri":"spotify:artist:r","lastPlayedTrackUri":"spotify:track:2"}]}"#
        #expect(SessionParsing.recentTrackURIs(Data(body.utf8)) == ["spotify:track:1", "spotify:track:2"])
        #expect(SessionParsing.recentTrackURIs(Data("x".utf8)) == nil)
    }

    @Test func accountNeedsAUsernameAndReadsAvatar() {
        #expect(SessionParsing.account(Fixture.profile) == SessionAccount(username: "tester", displayName: "Test Person"))
        let withAvatar = #"{"data":{"me":{"profile":{"name":"Test Person","username":"tester","avatar":{"sources":[{"url":"https://i.scdn.co/image/small","width":64,"height":64},{"url":"https://i.scdn.co/image/large","width":300,"height":300}]}}}}}"#
        #expect(SessionParsing.account(Data(withAvatar.utf8))?.avatarURL?.absoluteString == "https://i.scdn.co/image/small")
        #expect(SessionParsing.profileImageURL(Data(#"{"image_url":"https://i.scdn.co/image/profile"}"#.utf8))?.absoluteString == "https://i.scdn.co/image/profile")
        #expect(SessionParsing.profileImageURL(Data(#"{"image_url":"http://insecure.example/x"}"#.utf8)) == nil)
        #expect(SessionParsing.account(Data(#"{"data":{"me":null}}"#.utf8)) == nil)
        #expect(SessionParsing.country(Fixture.productState) == "RS")
    }

    @Test func collectionPageReadsRowsAndTheNextToken() throws {
        var writer = ProtoWriter()
        writer.message(1) { $0.string(1, "spotify:track:a"); $0.uint(2, 100) }
        writer.message(1) { $0.string(1, "spotify:album:b"); $0.uint(2, 200); $0.bool(3, true) }
        writer.string(2, "next-token")
        let page = try #require(SessionParsing.collectionPage(writer.data))
        #expect(page.rows == [CollectionRow(uri: "spotify:track:a", addedAt: 100), CollectionRow(uri: "spotify:album:b", addedAt: 200, removed: true)])
        #expect(page.next == "next-token")
    }

    @Test func containsAnswersComeSingleOrPacked() {
        var single = ProtoWriter()
        single.bool(1, true)
        #expect(SessionParsing.containsAnswers(single.data) == [true])
        var packed = ProtoWriter()
        packed.bytes(1, Data([1, 0, 1]))
        #expect(SessionParsing.containsAnswers(packed.data) == [true, false, true])
    }

    @Test func writeMarksSavedWithATimeAndRemovedWithAFlag() throws {
        let saved = try ProtoReader.fields(CollectionRequests.write(user: "tester", set: "collection", uris: ["spotify:track:a"], saved: true, nowSeconds: 42))
        #expect(saved.first(1)?.string == "tester" && saved.first(2)?.string == "collection")
        #expect(saved.first(3)?.fields.first(1)?.string == "spotify:track:a")
        #expect(saved.first(3)?.fields.first(2)?.value == 42)
        #expect(saved.first(3)?.fields.first(3) == nil)
        let removed = try ProtoReader.fields(CollectionRequests.write(user: "tester", set: "collection", uris: ["spotify:track:a"], saved: false, nowSeconds: 42))
        #expect(removed.first(3)?.fields.first(3)?.value == 1)
        #expect(removed.first(3)?.fields.first(2) == nil)
        #expect(CollectionRequests.set(forURI: "spotify:artist:x") == "artist")
        #expect(CollectionRequests.set(forURI: "spotify:playlist:x") == nil)
    }

    @Test func appendAddsRowsAtTheEndWithTheirAuthor() throws {
        let delta = try #require(ProtoReader.fields(CollectionRequests.append(uris: ["spotify:track:a", "spotify:track:b"], user: "tester", nowMs: 5000)).first(2)?.fields)
        let operation = try #require(delta.first(2)?.fields)
        #expect(operation.first(1)?.value == 2)
        let add = try #require(operation.first(2)?.fields)
        #expect(add.all(2).map { $0.fields.first(1)?.string } == ["spotify:track:a", "spotify:track:b"])
        #expect(add.all(2).map { $0.fields.first(2)?.fields.first(2)?.value } == [5000, 5001])
        #expect(add.first(2)?.fields.first(2)?.fields.first(1)?.string == "tester")
        #expect(add.first(4)?.value == 1)
        #expect(delta.first(4)?.fields.first(1)?.string == "tester")
    }
}

@Suite struct LibraryRequests {
    static let songs: [String: Data] = [
        "spotify:track:\(Fixture.id(1))": Fixture.track(seed: 1, name: "One"),
        "spotify:track:\(Fixture.id(2))": Fixture.track(seed: 2, name: "Two"),
        "spotify:album:\(Fixture.id(20))": Fixture.album(seed: 20, name: "Older", tracks: [2, 1], year: 2010),
        "spotify:album:\(Fixture.id(21))": Fixture.album(seed: 21, name: "Newer", tracks: [1], year: 2020),
        "spotify:album:\(Fixture.id(22))": Fixture.album(seed: 22, name: "Single", tracks: [2]),
        "spotify:artist:\(Fixture.id(30))": Fixture.artist(),
    ]

    static func server(_ extra: @escaping @Sendable (URLRequest) -> FakeServer.Reply? = { _ in nil }) -> RoutedServer {
        RoutedServer { request in
            if let reply = extra(request) ?? Fixture.account(request) { return reply }
            if request.url?.path == Metadata.path { return Fixture.metadataReply(request, songs) }
            return .init(status: 404)
        }
    }

    @Test func accountComesFromTheProfileQueryAndProductState() async throws {
        let server = Self.server()
        let client = server.client
        #expect(try await client.currentAccount() == SessionAccount(username: "tester", displayName: "Test Person", country: "RS"))
        #expect(try await client.profile() == UserProfile(id: "tester", display_name: "Test Person"))
        #expect(server.requests(to: "/pathfinder/v2/query").count == 1)
    }

    @Test func aRememberedAccountSurvivesAFailingProfileQuery() async throws {
        let server = RoutedServer { _ in .init(status: 412) }
        let client = server.client
        await #expect(throws: SpotifyError.self) { try await client.currentAccount() }
        await client.restore(account: SessionAccount(username: "kept", displayName: "Kept", country: "SE"))
        #expect(try await client.currentAccount(refresh: true).username == "kept")
    }

    @Test func tracksKeepTheAskedOrderAndAreFetchedOnce() async throws {
        let server = Self.server()
        let client = server.client
        let uris = ["spotify:track:\(Fixture.id(2))", "spotify:track:missing", "spotify:track:\(Fixture.id(1))"]
        #expect(try await client.tracks(uris: uris).map(\.name) == ["Two", "One"])
        #expect(try await client.tracks(uris: [uris[2]]).map(\.name) == ["One"])
        let requests = server.requests(to: Metadata.path)
        #expect(requests.count == 1)
        #expect(requests[0].httpMethod == "POST")
        #expect(requests[0].value(forHTTPHeaderField: "Content-Type") == "application/x-protobuf")
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer access")
        #expect(requests[0].url?.host == "sp.example")
    }

    @Test func playlistsPageThroughTheRootlist() async throws {
        let server = Self.server { request in
            guard request.url?.path == "/playlist/v2/user/tester/rootlist" else { return nil }
            let first = request.url?.query?.contains("from=0&") == true
            let body = first
                ? #"{"length":2,"contents":{"items":[{"uri":"spotify:playlist:a"}],"metaItems":[{"attributes":{"name":"A"},"ownerUsername":"tester","statusCode":200}]}}"#
                : #"{"length":2,"contents":{"items":[{"uri":"spotify:playlist:b"}],"metaItems":[{"attributes":{"name":"B"},"ownerUsername":"other","statusCode":200}]}}"#
            return .init(body: Data(body.utf8))
        }
        let playlists = try await server.client.playlists()
        #expect(playlists.map(\.name) == ["A", "B"])
        #expect(playlists.map(\.owner?.display_name) == ["Test Person", "other"])
        #expect(server.requests(to: "/playlist/v2/user/tester/rootlist").map { $0.url?.query?.contains("from=1&") } == [false, true])
    }

    @Test func playlistsPreserveFolderStackAcrossPages() async throws {
        let server = Self.server { request in
            guard request.url?.path == "/playlist/v2/user/tester/rootlist" else { return nil }
            let first = request.url?.query?.contains("from=0&") == true
            let body = first
                ? #"{"length":5,"contents":{"items":[{"uri":"spotify:start-group:g1:Road%20Trips"},{"uri":"spotify:playlist:a"}],"metaItems":[{},{"attributes":{"name":"A"},"ownerUsername":"tester","statusCode":200}]}}"#
                : #"{"length":5,"contents":{"items":[{"uri":"spotify:playlist:b"},{"uri":"spotify:end-group:g1"},{"uri":"spotify:playlist:c"}],"metaItems":[{"attributes":{"name":"B"},"ownerUsername":"tester","statusCode":200},{},{"attributes":{"name":"C"},"ownerUsername":"tester","statusCode":200}]}}"#
            return .init(body: Data(body.utf8))
        }
        let playlists = try await server.client.playlists()
        #expect(playlists.map(\.id) == ["a", "b", "c"])
        #expect(playlists.map(\.folderPath) == [["Road Trips"], ["Road Trips"], nil])
    }

    @Test func playlistTracksPageAndSkipWhatIsNotASong() async throws {
        let server = Self.server { request in
            guard request.url?.path == "/playlist/v2/playlist/p1" else { return nil }
            let first = request.url?.query?.contains("from=0&") == true
            let items = first
                ? #"{"uri":"spotify:track:\#(Fixture.id(1))"},{"uri":"spotify:episode:e"}"#
                : #"{"uri":"spotify:track:\#(Fixture.id(2))"}"#
            return .init(body: Data(#"{"length":3,"contents":{"items":[\#(items)]}}"#.utf8))
        }
        #expect(try await server.client.playlistTracks(id: "p1").map(\.name) == ["One", "Two"])
        #expect(server.requests(to: "/playlist/v2/playlist/p1").count == 2)
    }

    @Test func playlistDetailReadsMetadataAndPaginatedTracks() async throws {
        let server = Self.server { request in
            guard request.url?.path == "/playlist/v2/playlist/p1" else { return nil }
            let first = request.url?.query?.contains("from=0&") == true
            let body = first
                ? #"{"length":3,"ownerUsername":"tester","attributes":{"name":"Evening","description":"calm songs","pictureSize":[{"targetName":"small","url":"https://img.example/s"},{"targetName":"large","url":"https://img.example/l"}]},"contents":{"items":[{"uri":"spotify:track:\#(Fixture.id(1))"},{"uri":"spotify:episode:e"}]}}"#
                : #"{"length":3,"contents":{"items":[{"uri":"spotify:track:\#(Fixture.id(2))"}]}}"#
            return .init(body: Data(body.utf8))
        }
        let detail = try await server.client.playlistDetail(id: "p1")
        #expect(detail.playlist.id == "p1")
        #expect(detail.playlist.name == "Evening")
        #expect(detail.playlist.uri == "spotify:playlist:p1")
        #expect(detail.playlist.description == "calm songs")
        #expect(detail.playlist.owner == Playlist.Owner(id: "tester", display_name: "Test Person"))
        #expect(detail.playlist.images?.url(atLeast: 300)?.absoluteString == "https://img.example/l")
        #expect(detail.playlist.trackCount == 3)
        #expect(detail.tracks.map(\.name) == ["One", "Two"])
        #expect(server.requests(to: "/playlist/v2/playlist/p1").count == 2)

        let badServer = Self.server { request in
            request.url?.path == "/playlist/v2/playlist/bad" ? .init(body: Data(#"{"length":0,"contents":{"items":[]}}"#.utf8)) : nil
        }
        await #expect(throws: SpotifyError.decoding("playlist bad")) {
            _ = try await badServer.client.playlistDetail(id: "bad")
        }
    }

    static func collection(_ request: URLRequest) -> FakeServer.Reply? {
        guard request.url?.path == "/collection/v2/paging" else { return nil }
        let asked = (try? ProtoReader.fields(request.httpBody ?? Data())) ?? []
        var writer = ProtoWriter()
        switch (asked.first(2)?.string, asked.first(3)?.string) {
        case ("collection", nil):
            writer.message(1) { $0.string(1, "spotify:track:\(Fixture.id(1))"); $0.uint(2, 10) }
            writer.message(1) { $0.string(1, "spotify:album:\(Fixture.id(20))"); $0.uint(2, 5) }
            writer.string(2, "page-2")
        case ("collection", "page-2"):
            writer.message(1) { $0.string(1, "spotify:track:\(Fixture.id(2))"); $0.uint(2, 30) }
            writer.message(1) { $0.string(1, "spotify:track:removed"); $0.uint(2, 40); $0.bool(3, true) }
            writer.message(1) { $0.string(1, "spotify:album:\(Fixture.id(21))"); $0.uint(2, 50) }
        case ("artist", nil):
            writer.message(1) { $0.string(1, "spotify:artist:\(Fixture.id(30))"); $0.uint(2, 1) }
        default:
            return .init(status: 400)
        }
        return .init(body: writer.data)
    }

    @Test func likedSongsAndAlbumsComeNewestFirstFromOneCollectionRead() async throws {
        let server = Self.server(Self.collection)
        let client = server.client
        #expect(try await client.likedTracks().map(\.name) == ["Two", "One"])
        #expect(try await client.libraryAlbums(limit: 10).map(\.name) == ["Newer", "Older"])
        #expect(try await client.libraryAlbums(limit: 1).map(\.name) == ["Newer"])
        let pages = server.requests(to: "/collection/v2/paging")
        #expect(pages.count == 2)
        #expect(pages[0].value(forHTTPHeaderField: "Content-Type") == "application/vnd.collection-v2.spotify.proto")
        #expect(try ProtoReader.fields(pages[0].httpBody!).first(1)?.string == "tester")
        #expect(try ProtoReader.fields(pages[0].httpBody!).first(4)?.value == 500)
    }

    @Test func followedArtistsCarryNamesAndPictures() async throws {
        let artists = try await Self.server(Self.collection).client.libraryArtists()
        #expect(artists.map(\.name) == ["The Band"])
        #expect(artists.first?.images?.count == 2)
    }

    @Test func searchPostsThePersistedQuery() async throws {
        let server = Self.server { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            return body.contains("searchDesktop") ? .init(body: Data(LibraryParsing.search.utf8)) : nil
        }
        let results = try await server.client.find(#"say "hi""#)
        #expect(results.tracks?.items.map(\.name) == ["Song"])
        let body = try #require(server.requests(to: "/pathfinder/v2/query").first?.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let variables = try #require(json["variables"] as? [String: Any])
        #expect(variables["searchTerm"] as? String == #"say "hi""#)
        #expect(variables["limit"] as? Int == 30)
        #expect(json["operationName"] as? String == "searchDesktop")
    }

    @Test func searchFallsBackToResolvedSongsWhenTheQueryIsGone() async throws {
        let server = Self.server { request in
            if request.url?.host == "api-partner.spotify.com" { return .init(status: 412) }
            guard request.url?.path.hasPrefix("/context-resolve/v1/") == true else { return nil }
            return .init(body: Data(#"{"pages":[{"tracks":[{"uri":"spotify:track:\#(Fixture.id(2))"},{"uri":"spotify:track:\#(Fixture.id(2))"}]}]}"#.utf8))
        }
        let results = try await server.client.find("two words")
        #expect(results.tracks?.items.map(\.name) == ["Two"])
        #expect(results.albums?.items.isEmpty == true)
        #expect(server.requests.contains { $0.url?.absoluteString.hasSuffix("/context-resolve/v1/spotify:search:two+words") == true })
    }

    @Test func searchReportsTheFailureWhenNothingWorks() async {
        let server = RoutedServer { _ in .init(status: 412, body: Data("gone".utf8)) }
        await #expect(throws: SpotifyError.http(status: 412, message: "gone")) { try await server.client.find("x") }
    }

    @Test func newReleasesPostsWhatsNewQueryAndReturnsAlbums() async throws {
        let server = Self.server { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            return body.contains("queryWhatsNewFeed") ? .init(body: Data(LibraryParsing.whatsNew.utf8)) : nil
        }
        let albums = try await server.client.newReleases(limit: 10)
        #expect(albums.map(\.name) == ["Fresh Drop", "Year Only Single"])
        #expect(albums.first?.release_date == "2026-04-10")
        let request = try #require(server.requests(to: "/pathfinder/v2/query").first)
        #expect(request.httpMethod == "POST")
        let body = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["operationName"] as? String == "queryWhatsNewFeed")
        let variables = try #require(json["variables"] as? [String: Any])
        #expect(variables["includedContentTypes"] as? [String] == ["ALBUM"])
        #expect(variables["limit"] as? Int == 50)
    }

    @Test func newReleasesFallsBackToFollowedArtistsWhenPathfinderFails() async throws {
        let server = Self.server { request in
            if request.url?.host == "api-partner.spotify.com" { return .init(status: 412) }
            return Self.collection(request)
        }
        let client = server.client
        await client.restore(account: SessionAccount(username: "tester", displayName: "Test Person", country: "RS"))
        let albums = try await client.newReleases(limit: 20)
        #expect(albums.map(\.name) == ["Newer", "Single", "Older"])
        #expect(albums.map(\.release_date) == ["2020-05", "2013-05", "2010-05"])

        let limited = try await client.newReleases(limit: 2)
        #expect(limited.map(\.name) == ["Newer", "Single"])

        let failingServer = RoutedServer { _ in .init(status: 412, body: Data("gone".utf8)) }
        await #expect(throws: SpotifyError.http(status: 412, message: "gone")) {
            _ = try await failingServer.client.newReleases()
        }
    }

    @Test func albumDetailGivesEverySongTheFullAlbum() async throws {
        let detail = try await Self.server().client.albumDetail(id: Fixture.id(20))
        #expect(detail.album.name == "Older")
        #expect(detail.tracks.map(\.name) == ["Two", "One"])
        #expect(detail.tracks.allSatisfy { $0.album == detail.album })
        await #expect(throws: SpotifyError.self) { try await Self.server().client.albumDetail(id: "unknown") }
    }

    @Test func artistDetailHasPopularSongsAndNewestAlbumsFirst() async throws {
        let detail = try await Self.server().client.artistDetail(id: Fixture.id(30))
        #expect(detail.artist.name == "The Band")
        #expect(detail.popular.map(\.name) == ["Two", "One"])
        #expect(detail.albums.map(\.name) == ["Newer", "Older"])
        #expect(detail.singles.map(\.name) == ["Single"])
    }

    @Test func recentlyPlayedLooksUpTheSongs() async throws {
        let server = Self.server { request in
            guard request.url?.path == "/recently-played/v3/user/tester/recently-played" else { return nil }
            return .init(body: Data(#"{"playContexts":[{"uri":"spotify:album:x","lastPlayedTrackUri":"spotify:track:\#(Fixture.id(1))"}]}"#.utf8))
        }
        #expect(try await server.client.recentTracks().map(\.name) == ["One"])
    }

    @Test func containsAsksEachSetAndKeepsTheOrder() async throws {
        let server = Self.server { request in
            guard request.url?.path == "/collection/v2/contains" else { return nil }
            let asked = (try? ProtoReader.fields(request.httpBody ?? Data())) ?? []
            var writer = ProtoWriter()
            if asked.first(2)?.string == "artist" {
                writer.bytes(1, Data([1]))
            } else {
                writer.bytes(1, Data(asked.all(3).map { $0.fields.first(1)?.string == "spotify:track:yes" ? 1 : 0 }))
            }
            return .init(body: writer.data)
        }
        let answers = try await server.client.contains(uris: ["spotify:track:no", "spotify:artist:r", "spotify:track:yes", "spotify:show:s"])
        #expect(answers == [false, true, true, false])
        #expect(server.requests(to: "/collection/v2/contains").count == 2)
    }

    @Test func containsRejectsAShortAnswer() async {
        let server = Self.server { $0.url?.path == "/collection/v2/contains" ? .init() : nil }
        await #expect(throws: SpotifyError.self) { try await server.client.contains(uris: ["spotify:track:a"]) }
    }

    @Test func savingWritesTheCollectionAndForgetsTheCachedOne() async throws {
        let server = Self.server { request in
            request.url?.path == "/collection/v2/write" ? .init() : Self.collection(request)
        }
        let client = server.client
        _ = try await client.likedTracks()
        try await client.save(false, uris: ["spotify:track:a"])
        _ = try await client.likedTracks()
        let write = try #require(server.requests(to: "/collection/v2/write").first?.httpBody)
        #expect(try ProtoReader.fields(write).first(3)?.fields.first(3)?.value == 1)
        #expect(server.requests(to: "/collection/v2/paging").count == 4)
    }

    @Test func addingToAPlaylistPostsOneChange() async throws {
        let server = Self.server { $0.url?.path == "/playlist/v2/playlist/p1/changes" ? .init() : nil }
        try await server.client.add(uris: ["spotify:track:a"], toPlaylist: "p1")
        let request = try #require(server.requests(to: "/playlist/v2/playlist/p1/changes").first)
        #expect(request.httpMethod == "POST")
        let add = try ProtoReader.fields(request.httpBody!).first(2)?.fields.first(2)?.fields.first(2)?.fields
        #expect(add?.first(2)?.fields.first(1)?.string == "spotify:track:a")
        try await server.client.add(uris: [], toPlaylist: "p1")
        #expect(server.requests(to: "/playlist/v2/playlist/p1/changes").count == 1)
    }

    @Test func creatingAPlaylistSetsPermissionParsesReplyAndPrependsRootlist() async throws {
        var reply = ProtoWriter()
        reply.string(1, "spotify:playlist:created123")
        reply.bytes(2, Data([0x01, 0x02]))
        let replyData = reply.data
        let server = Self.server { request in
            if request.url?.path == "/playlist/v2/playlist" { return .init(body: replyData) }
            if request.url?.path == "/playlist/v2/user/tester/rootlist/changes" { return .init() }
            return nil
        }
        let client = server.client

        let privateList = try await client.createPlaylist(name: "Late Night", description: "chill", isPublic: false)
        #expect(privateList == Playlist(
            id: "created123", name: "Late Night", uri: "spotify:playlist:created123",
            owner: Playlist.Owner(id: "tester", display_name: "Test Person"),
            description: "chill", trackCount: 0
        ))
        _ = try await client.createPlaylist(name: "Public Mix", description: "", isPublic: true)

        let createRequests = server.requests(to: "/playlist/v2/playlist")
        #expect(createRequests.map { $0.url?.query } == ["base-permission=BLOCKED", "base-permission=VIEWER"])
        #expect(createRequests[0].value(forHTTPHeaderField: "Content-Type") == "application/x-protobuf")
        #expect(createRequests[0].value(forHTTPHeaderField: "Accept") == "application/x-protobuf")

        let privateOp = try #require(ProtoReader.fields(createRequests[0].httpBody!).first(1)?.fields)
        #expect(privateOp.first(1)?.value == 6)
        let privateValues = try #require(privateOp.first(6)?.fields.first(1)?.fields.first(1)?.fields)
        #expect(privateValues.first(1)?.string == "Late Night")
        #expect(privateValues.first(2)?.string == "chill")

        let publicState = try #require(ProtoReader.fields(createRequests[1].httpBody!).first(1)?.fields.first(6)?.fields.first(1)?.fields)
        #expect(publicState.first(1)?.fields.first(1)?.string == "Public Mix")
        #expect(publicState.first(1)?.fields.first(2) == nil)
        #expect(publicState.all(2).isEmpty)

        let rootlistChanges = server.requests(to: "/playlist/v2/user/tester/rootlist/changes")
        #expect(rootlistChanges.count == 2)
        let addOp = try #require(ProtoReader.fields(rootlistChanges[0].httpBody!).first(2)?.fields.first(2)?.fields)
        #expect(addOp.first(1)?.value == 2)
        #expect(addOp.first(2)?.fields.first(2)?.fields.first(1)?.string == "spotify:playlist:created123")
        #expect(addOp.first(2)?.fields.first(5)?.value == 1)
        #expect(addOp.first(2)?.fields.first(4) == nil)

        let badReplyServer = Self.server { $0.url?.path == "/playlist/v2/playlist" ? .init(body: Data()) : nil }
        await #expect(throws: SpotifyError.decoding("new playlist")) {
            _ = try await badReplyServer.client.createPlaylist(name: "Bad", description: "", isPublic: false)
        }
    }

    @Test func updatingAPlaylistSetsOrClearsDescription() async throws {
        let server = Self.server { $0.url?.path == "/playlist/v2/playlist/p1/changes" ? .init() : nil }
        let client = server.client
        try await client.updatePlaylist(id: "p1", name: "Updated", description: "notes")
        try await client.updatePlaylist(id: "p1", name: "Updated", description: "")

        let requests = server.requests(to: "/playlist/v2/playlist/p1/changes")
        #expect(requests.count == 2)

        let withDescOp = try #require(ProtoReader.fields(requests[0].httpBody!).first(2)?.fields.first(2)?.fields)
        #expect(withDescOp.first(1)?.value == 6)
        let withDescState = try #require(withDescOp.first(6)?.fields.first(1)?.fields)
        #expect(withDescState.first(1)?.fields.first(1)?.string == "Updated")
        #expect(withDescState.first(1)?.fields.first(2)?.string == "notes")
        #expect(withDescState.all(2).isEmpty)

        let clearedState = try #require(ProtoReader.fields(requests[1].httpBody!).first(2)?.fields.first(2)?.fields.first(6)?.fields.first(1)?.fields)
        #expect(clearedState.first(1)?.fields.first(1)?.string == "Updated")
        #expect(clearedState.first(1)?.fields.first(2) == nil)
        #expect(clearedState.all(2).map(\.value) == [2])
    }

    @Test func removingFromAPlaylistUsesItemsAsKeyAndChunks() async throws {
        let server = Self.server { $0.url?.path == "/playlist/v2/playlist/p1/changes" ? .init() : nil }
        let client = server.client
        try await client.remove(uris: [], fromPlaylist: "p1")
        let uris = (0..<102).map { "spotify:track:t\($0)" }
        try await client.remove(uris: uris, fromPlaylist: "p1")

        let requests = server.requests(to: "/playlist/v2/playlist/p1/changes")
        #expect(requests.count == 2)
        let firstOp = try #require(ProtoReader.fields(requests[0].httpBody!).first(2)?.fields.first(2)?.fields)
        #expect(firstOp.first(1)?.value == 3)
        let firstRem = try #require(firstOp.first(3)?.fields)
        #expect(firstRem.all(3).count == 100)
        #expect(firstRem.all(3).first?.fields.first(1)?.string == "spotify:track:t0")
        #expect(firstRem.first(7)?.value == 1)

        let secondRem = try #require(ProtoReader.fields(requests[1].httpBody!).first(2)?.fields.first(2)?.fields.first(3)?.fields)
        #expect(secondRem.all(3).map { $0.fields.first(1)?.string } == ["spotify:track:t100", "spotify:track:t101"])
    }

    @Test func reorderingAPlaylistEncodesZeroIndicesOnTheWire() async throws {
        let server = Self.server { $0.url?.path == "/playlist/v2/playlist/p1/changes" ? .init() : nil }
        let client = server.client
        try await client.reorderPlaylist(id: "p1", rangeStart: 0, insertBefore: 3, rangeLength: 0)
        try await client.reorderPlaylist(id: "p1", rangeStart: -1, insertBefore: 0, rangeLength: 1)
        try await client.reorderPlaylist(id: "p1", rangeStart: 0, insertBefore: 3, rangeLength: 2)
        try await client.reorderPlaylist(id: "p1", rangeStart: 4, insertBefore: 0, rangeLength: 1)

        let requests = server.requests(to: "/playlist/v2/playlist/p1/changes")
        #expect(requests.count == 2)

        let moveDownOp = try #require(ProtoReader.fields(requests[0].httpBody!).first(2)?.fields.first(2)?.fields)
        #expect(moveDownOp.first(1)?.value == 4)
        let moveDown = try #require(moveDownOp.first(4)?.fields)
        #expect(moveDown.first(1)?.value == 0)
        #expect(moveDown.first(2)?.value == 2)
        #expect(moveDown.first(3)?.value == 3)

        let moveUp = try #require(ProtoReader.fields(requests[1].httpBody!).first(2)?.fields.first(2)?.fields.first(4)?.fields)
        #expect(moveUp.first(1)?.value == 4)
        #expect(moveUp.first(2)?.value == 1)
        #expect(moveUp.first(3)?.value == 0)
    }

    @Test func savingAndCheckingPlaylistsUseTheRootlist() async throws {
        let server = Self.server { request in
            switch request.url?.path {
            case "/playlist/v2/user/tester/rootlist/changes":
                return .init()
            case "/playlist/v2/user/tester/rootlist":
                let body = #"{"length":1,"contents":{"items":[{"uri":"spotify:playlist:saved"}],"metaItems":[{"attributes":{"name":"Saved"},"ownerUsername":"other","statusCode":200}]}}"#
                return .init(body: Data(body.utf8))
            case "/collection/v2/contains":
                var writer = ProtoWriter()
                writer.bytes(1, Data([1]))
                return .init(body: writer.data)
            default:
                return nil
            }
        }
        let client = server.client

        try await client.save(true, uris: ["spotify:playlist:p1"])
        try await client.save(false, uris: ["spotify:playlist:p1"])
        let changes = server.requests(to: "/playlist/v2/user/tester/rootlist/changes")
        #expect(changes.count == 2)
        let followOp = try #require(ProtoReader.fields(changes[0].httpBody!).first(2)?.fields.first(2)?.fields)
        #expect(followOp.first(1)?.value == 2)
        #expect(followOp.first(2)?.fields.first(5)?.value == 1)
        #expect(followOp.first(2)?.fields.first(2)?.fields.first(1)?.string == "spotify:playlist:p1")

        let unfollowOp = try #require(ProtoReader.fields(changes[1].httpBody!).first(2)?.fields.first(2)?.fields)
        #expect(unfollowOp.first(1)?.value == 3)
        #expect(unfollowOp.first(3)?.fields.first(7)?.value == 1)
        #expect(unfollowOp.first(3)?.fields.first(3)?.fields.first(1)?.string == "spotify:playlist:p1")

        let flags = try await client.contains(uris: ["spotify:playlist:nope", "spotify:track:t1", "spotify:playlist:saved", "spotify:artist:a1"])
        #expect(flags == [false, true, true, true])
    }

    @Test func signOutClearsCachedAccountCollectionsAndTracks() async throws {
        let server = Self.server(Self.collection)
        let client = server.client
        _ = try await client.currentAccount()
        _ = try await client.likedTracks()
        await client.signOut()
        await #expect(throws: SpotifyError.notSignedIn) { try await client.currentAccount() }
        #expect(await client.account == nil)
        #expect(await client.collections.isEmpty)
        #expect(await client.trackCache.isEmpty)
    }
}
