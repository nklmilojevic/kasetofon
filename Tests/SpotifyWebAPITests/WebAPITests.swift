import Foundation
import Testing
@testable import SpotifyWebAPI

final class MemoryStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: SpotifyTokens?
    init(_ tokens: SpotifyTokens? = nil) { self.tokens = tokens }
    func load() -> SpotifyTokens? { lock.withLock { tokens } }
    func save(_ tokens: SpotifyTokens?) { lock.withLock { self.tokens = tokens } }
}

final class FakeServer: @unchecked Sendable {
    struct Reply { var status = 200; var body = "{}"; var headers: [String: String] = [:] }
    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    var transport: HTTPTransport {
        { [self] request in
            let reply = lock.withLock {
                requests.append(request)
                return replies.isEmpty ? Reply(status: 500) : replies.removeFirst()
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!
            return (Data(reply.body.utf8), response)
        }
    }

    func body(_ index: Int) -> String { String(decoding: requests[index].httpBody ?? Data(), as: UTF8.self) }
}

let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
func validTokens() -> SpotifyTokens {
    SpotifyTokens(accessToken: "access", refreshToken: "refresh", expiresAt: fixedNow.addingTimeInterval(3600))
}

@Suite struct Authorization {
    @Test func challengeMatchesRFC7636Vector() {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect((43...128).contains(PKCE.verifier().count))
    }

    @Test func signInExchangesCodeAndStoresTokens() async throws {
        let server = FakeServer([.init(body: #"{"access_token":"a1","expires_in":3600,"refresh_token":"r1"}"#)])
        let store = MemoryStore()
        let auth = SpotifyAuth(clientID: "cid", store: store, transport: server.transport, now: { fixedNow })
        let url = await auth.beginAuthorization()
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        #expect(url.host == "accounts.spotify.com")
        #expect(value("client_id") == "cid")
        #expect(value("redirect_uri") == "http://127.0.0.1:8989/login")
        #expect(value("code_challenge_method") == "S256")
        #expect(value("scope")?.contains("user-modify-playback-state") == true)

        try await auth.finishAuthorization(callback: URL(string: "http://127.0.0.1:8989/login?code=abc&state=\(value("state")!)")!)
        #expect(store.load() == SpotifyTokens(accessToken: "a1", refreshToken: "r1", expiresAt: fixedNow.addingTimeInterval(3600)))
        #expect(server.body(0).contains("grant_type=authorization_code"))
        #expect(server.body(0).contains("code=abc"))
        #expect(server.body(0).contains("code_verifier="))
    }

    @Test func clientIDShapeIsChecked() {
        #expect(SpotifyAuth.isPlausibleClientID("0123456789abcdef0123456789ABCDEF"))
        #expect(!SpotifyAuth.isPlausibleClientID("0123456789abcdef"))
        #expect(!SpotifyAuth.isPlausibleClientID("example_key_that_is_not_hex_at_all"))
        #expect(!SpotifyAuth.isPlausibleClientID("0123456789abcdef0123456789abcdeg"))
    }

    @Test func mismatchedStateIsRejected() async {
        let auth = SpotifyAuth(clientID: "cid", store: MemoryStore(), transport: FakeServer([]).transport)
        _ = await auth.beginAuthorization()
        await #expect(throws: SpotifyError.self) {
            try await auth.finishAuthorization(callback: URL(string: "http://127.0.0.1:8989/login?code=abc&state=forged")!)
        }
    }

    @Test func expiredTokenRefreshesAndKeepsOldRefreshToken() async throws {
        let server = FakeServer([.init(body: #"{"access_token":"a2","expires_in":3600}"#)])
        let store = MemoryStore(SpotifyTokens(accessToken: "old", refreshToken: "r1", expiresAt: fixedNow.addingTimeInterval(-5)))
        let auth = SpotifyAuth(clientID: "cid", store: store, transport: server.transport, now: { fixedNow })
        #expect(try await auth.accessToken() == "a2")
        #expect(store.load()?.refreshToken == "r1")
        #expect(server.body(0).contains("grant_type=refresh_token"))
    }

    @Test func revokedRefreshTokenSignsOut() async {
        let server = FakeServer([.init(status: 400, body: #"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#)])
        let store = MemoryStore(SpotifyTokens(accessToken: "old", refreshToken: "r1", expiresAt: fixedNow.addingTimeInterval(-5)))
        let auth = SpotifyAuth(clientID: "cid", store: store, transport: server.transport, now: { fixedNow })
        await #expect(throws: SpotifyError.signInFailed("Refresh token revoked")) { try await auth.accessToken() }
        #expect(store.load() == nil)
    }

    @Test func replacingStaleTokenSkipsDuplicateRefresh() async throws {
        let server = FakeServer([.init(body: #"{"access_token":"fresh","expires_in":3600}"#)])
        let store = MemoryStore(SpotifyTokens(accessToken: "stale", refreshToken: "r1", expiresAt: fixedNow.addingTimeInterval(3600)))
        let auth = SpotifyAuth(clientID: "cid", store: store, transport: server.transport, now: { fixedNow })
        #expect(try await auth.accessToken(replacing: "stale") == "fresh")
        #expect(try await auth.accessToken(replacing: "stale") == "fresh")
        #expect(server.requests.count == 1)
    }
}

@Suite struct Requests {
    func api(_ server: FakeServer) -> SpotifyAPI {
        let auth = SpotifyAuth(clientID: "cid", store: MemoryStore(validTokens()), transport: server.transport, now: { fixedNow })
        return SpotifyAPI(auth: auth, transport: server.transport, sleep: { _ in })
    }

    static let track = #"{"id":"t1","name":"Song","uri":"spotify:track:t1","duration_ms":1000,"explicit":false,"artists":[{"id":"a","name":"Band","uri":"spotify:artist:a"}],"album":{"id":"al","name":"Album","uri":"spotify:album:al","images":[{"url":"https://i.scdn.co/image/1","width":64,"height":64},{"url":"https://i.scdn.co/image/2","width":640,"height":640}]}}"#

    @Test func searchClampsLimitAndDecodes() async throws {
        let server = FakeServer([.init(body: #"{"tracks":{"items":[\#(Self.track),null],"total":1,"next":null}}"#)])
        let results = try await api(server).search("karnivool", limit: 50)
        #expect(results.tracks?.items.map(\.name) == ["Song"])
        #expect(results.tracks?.items.first?.album?.images?.url(atLeast: 300)?.lastPathComponent == "2")
        let url = server.requests[0].url!.absoluteString
        #expect(url.contains("limit=10"))
        #expect(url.contains("q=karnivool"))
        #expect(server.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer access")
    }

    @Test func playlistItemsAcceptNewAndDeprecatedFieldNames() async throws {
        let server = FakeServer([.init(body: #"{"items":[{"item":\#(Self.track)},{"track":\#(Self.track)},{"item":null}],"total":3}"#)])
        let page = try await api(server).playlistItems("p1")
        #expect(page.items.count == 2)
        #expect(server.requests[0].url!.path == "/v1/playlists/p1/items")
    }

    @Test func playlistCountReadsItemsThenTracks() throws {
        let new = try JSONDecoder().decode(Playlist.self, from: Data(#"{"id":"p","name":"P","uri":"u","items":{"total":7}}"#.utf8))
        let old = try JSONDecoder().decode(Playlist.self, from: Data(#"{"id":"p","name":"P","uri":"u","tracks":{"total":3}}"#.utf8))
        #expect(new.trackCount == 7)
        #expect(old.trackCount == 3)
    }

    @Test func unauthorizedRefreshesOnceThenSucceeds() async throws {
        let server = FakeServer([
            .init(status: 401, body: #"{"error":{"status":401,"message":"expired"}}"#),
            .init(body: #"{"access_token":"fresh","expires_in":3600}"#),
            .init(body: #"{"devices":[]}"#),
        ])
        #expect(try await api(server).devices().isEmpty)
        #expect(server.requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer fresh")
    }

    @Test func rateLimitRetriesButQuotaDoesNot() async throws {
        let limited = FakeServer([.init(status: 429, headers: ["Retry-After": "1"]), .init(body: #"{"devices":[]}"#)])
        #expect(try await api(limited).devices().isEmpty)
        #expect(limited.requests.count == 2)

        let quota = FakeServer([.init(status: 429, body: #"{"error":{"status":429,"message":"Too many requests","reason":"QUOTA_EXCEEDED"}}"#, headers: ["Retry-After": "7200"])])
        await #expect(throws: SpotifyError.quotaExceeded(retryAfter: 7200)) { try await api(quota).devices() }
        #expect(quota.requests.count == 1)
    }

    @Test func transferSendsSingleDeviceAndPlayFlag() async throws {
        let server = FakeServer([.init(status: 204, body: "")])
        try await api(server).transfer(to: "denon")
        #expect(server.requests[0].httpMethod == "PUT")
        #expect(server.requests[0].url!.path == "/v1/me/player")
        #expect(server.body(0) == #"{"device_ids":["denon"],"play":true}"#)
    }

    @Test func playInContextTargetsDeviceWithOffset() async throws {
        let server = FakeServer([.init(status: 204, body: "")])
        try await api(server).play(contextURI: "spotify:playlist:p", offsetURI: "spotify:track:t", deviceID: "mac")
        #expect(server.requests[0].url!.query == "device_id=mac")
        #expect(server.body(0) == #"{"context_uri":"spotify:playlist:p","offset":{"uri":"spotify:track:t"}}"#)
    }

    @Test func devicesDecodeRestrictedAndNullID() async throws {
        let server = FakeServer([.init(body: #"{"devices":[{"id":null,"is_active":false,"is_private_session":false,"is_restricted":true,"name":"Sonos","type":"Speaker","volume_percent":null,"supports_volume":false},{"id":"d1","is_active":true,"is_restricted":false,"name":"Denon","type":"AVR","volume_percent":40,"supports_volume":true}]}"#)])
        let devices = try await api(server).devices()
        #expect(devices.map(\.name) == ["Sonos", "Denon"])
        #expect(devices[0].is_restricted && devices[0].id == nil)
        #expect(devices[1].symbolName == "hifireceiver")
    }

    @Test func errorReasonIsSurfaced() async {
        let server = FakeServer([.init(status: 404, body: #"{"error":{"status":404,"message":"Player command failed: No active device found","reason":"NO_ACTIVE_DEVICE"}}"#)])
        await #expect(throws: SpotifyError.http(status: 404, message: "NO_ACTIVE_DEVICE")) { try await api(server).pause() }
    }

    @Test func pagingFollowsNextLinks() async throws {
        let server = FakeServer([.init(body: #"{"items":[\#(Self.track)],"next":null}"#)])
        let first = Paging<Track>(items: [], next: URL(string: "https://api.spotify.com/v1/albums/x/tracks?offset=50&limit=50"))
        #expect(try await api(server).all(first).count == 1)
        #expect(server.requests[0].url!.query == "offset=50&limit=50")
    }

    @Test func libraryContainsAndSetSavedChunkOverFortyURIs() async throws {
        let uris = (0..<45).map { "spotify:track:t\($0)" }
        let containsServer = FakeServer([
            .init(body: "[" + Array(repeating: "true", count: 40).joined(separator: ",") + "]"),
            .init(body: "[" + Array(repeating: "false", count: 5).joined(separator: ",") + "]"),
        ])
        let flags = try await api(containsServer).libraryContains(uris: uris)
        #expect(flags.count == 45)
        #expect(containsServer.requests.count == 2)

        let saveServer = FakeServer([.init(status: 200, body: ""), .init(status: 200, body: "")])
        try await api(saveServer).setSaved(true, uris: uris)
        #expect(saveServer.requests.count == 2)
    }

    @Test func createUpdateRemoveReorderAndAddChunkPlaylistItems() async throws {
        let createServer = FakeServer([
            .init(status: 201, body: #"{"id":"p9","name":"Road","uri":"spotify:playlist:p9","description":"trip","items":{"total":0}}"#),
        ])
        let playlist = try await api(createServer).createPlaylist(name: "Road", description: "trip", isPublic: true)
        #expect(playlist.id == "p9" && playlist.name == "Road" && playlist.description == "trip" && playlist.trackCount == 0)
        #expect(createServer.requests[0].httpMethod == "POST")
        #expect(createServer.requests[0].url?.path == "/v1/me/playlists")
        #expect(createServer.body(0) == #"{"description":"trip","name":"Road","public":true}"#)

        let updateServer = FakeServer([.init(status: 200, body: "")])
        try await api(updateServer).updatePlaylist("p9", name: "Renamed", description: "")
        #expect(updateServer.requests[0].httpMethod == "PUT")
        #expect(updateServer.requests[0].url?.path == "/v1/playlists/p9")
        #expect(updateServer.body(0) == #"{"description":"","name":"Renamed"}"#)

        let uris = (0..<105).map { "spotify:track:t\($0)" }
        let addServer = FakeServer([.init(status: 201, body: "{}"), .init(status: 201, body: "{}")])
        let addClient = api(addServer)
        try await addClient.addToPlaylist("p9", uris: [])
        try await addClient.addToPlaylist("p9", uris: uris)
        #expect(addServer.requests.count == 2)
        #expect(addServer.requests[0].httpMethod == "POST")
        #expect(addServer.requests[0].url?.path == "/v1/playlists/p9/items")
        let addFirst = try JSONSerialization.jsonObject(with: addServer.requests[0].httpBody!) as? [String: [String]]
        let addSecond = try JSONSerialization.jsonObject(with: addServer.requests[1].httpBody!) as? [String: [String]]
        #expect(addFirst?["uris"]?.count == 100)
        #expect(addSecond?["uris"]?.count == 5)

        let removeServer = FakeServer([.init(status: 200, body: "{}"), .init(status: 200, body: "{}")])
        let removeClient = api(removeServer)
        try await removeClient.removeFromPlaylist("p9", uris: [])
        try await removeClient.removeFromPlaylist("p9", uris: uris)
        #expect(removeServer.requests.count == 2)
        #expect(removeServer.requests[0].httpMethod == "DELETE")
        #expect(removeServer.requests[0].url?.path == "/v1/playlists/p9/items")
        let removeFirst = try JSONSerialization.jsonObject(with: removeServer.requests[0].httpBody!) as? [String: [[String: String]]]
        let removeSecond = try JSONSerialization.jsonObject(with: removeServer.requests[1].httpBody!) as? [String: [[String: String]]]
        #expect(removeFirst?["items"]?.count == 100)
        #expect(removeFirst?["items"]?.first == ["uri": "spotify:track:t0"])
        #expect(removeSecond?["items"]?.count == 5)

        let reorderServer = FakeServer([.init(status: 200, body: "{}")])
        let reorderClient = api(reorderServer)
        try await reorderClient.reorderPlaylist("p9", rangeStart: 0, insertBefore: 2, rangeLength: 0)
        try await reorderClient.reorderPlaylist("p9", rangeStart: 3, insertBefore: 0, rangeLength: 2)
        #expect(reorderServer.requests.count == 1)
        #expect(reorderServer.requests[0].httpMethod == "PUT")
        #expect(reorderServer.requests[0].url?.path == "/v1/playlists/p9/items")
        #expect(reorderServer.body(0) == #"{"insert_before":0,"range_length":2,"range_start":3}"#)
    }
}

final class MemoryCache: ResponseCache, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (Data, Date)] = [:]
    var stamp = fixedNow
    func read(_ key: String) -> (data: Data, storedAt: Date)? { lock.withLock { entries[key].map { ($0.0, $0.1) } } }
    func write(_ key: String, _ data: Data) { lock.withLock { entries[key] = (data, stamp) } }
    func clear() { lock.withLock { entries = [:] } }
}

@Suite struct Caching {
    func api(_ server: FakeServer, _ cache: MemoryCache, now: Date = fixedNow) -> SpotifyAPI {
        let auth = SpotifyAuth(clientID: "cid", store: MemoryStore(validTokens()), transport: server.transport, now: { fixedNow })
        return SpotifyAPI(auth: auth, transport: server.transport, cache: cache, now: { now }, sleep: { _ in })
    }

    static let playlists = #"{"items":[{"id":"p","name":"P","uri":"u"}],"next":null}"#

    @Test func freshResponsesAreReusedWithoutARequest() async throws {
        let server = FakeServer([.init(body: Self.playlists)])
        let cache = MemoryCache()
        #expect(try await api(server, cache).myPlaylists().items.count == 1)
        #expect(try await api(server, cache).myPlaylists().items.count == 1)
        #expect(server.requests.count == 1)
    }

    @Test func expiredResponsesAreFetchedAgain() async throws {
        let server = FakeServer([.init(body: Self.playlists), .init(body: Self.playlists)])
        let cache = MemoryCache()
        _ = try await api(server, cache).myPlaylists()
        _ = try await api(server, cache, now: fixedNow.addingTimeInterval(301)).myPlaylists()
        #expect(server.requests.count == 2)
    }

    @Test func writesClearTheCache() async throws {
        let server = FakeServer([
            .init(body: Self.playlists),
            .init(status: 200, body: ""),
            .init(body: Self.playlists),
            .init(status: 201, body: #"{"id":"p2","name":"New","uri":"spotify:playlist:p2"}"#),
            .init(body: Self.playlists),
            .init(status: 200, body: ""),
            .init(body: Self.playlists),
            .init(status: 200, body: ""),
            .init(body: Self.playlists),
            .init(status: 200, body: ""),
            .init(body: Self.playlists),
        ])
        let cache = MemoryCache()
        let client = api(server, cache)
        _ = try await client.myPlaylists()
        try await client.addToPlaylist("p", uris: ["spotify:track:t"])
        _ = try await client.myPlaylists()
        _ = try await client.createPlaylist(name: "New")
        _ = try await client.myPlaylists()
        try await client.updatePlaylist("p", name: "Renamed", description: "")
        _ = try await client.myPlaylists()
        try await client.removeFromPlaylist("p", uris: ["spotify:track:t"])
        _ = try await client.myPlaylists()
        try await client.reorderPlaylist("p", rangeStart: 0, insertBefore: 2, rangeLength: 1)
        _ = try await client.myPlaylists()
        #expect(server.requests.count == 11)
        #expect(server.requests[1].url?.path == "/v1/playlists/p/items")
        #expect(server.body(1) == #"{"uris":["spotify:track:t"]}"#)
    }

    @Test func playbackStateIsNeverCached() async throws {
        let server = FakeServer([.init(body: #"{"devices":[]}"#), .init(body: #"{"devices":[]}"#)])
        let cache = MemoryCache()
        _ = try await api(server, cache).devices()
        _ = try await api(server, cache).devices()
        #expect(server.requests.count == 2)
    }
}

@Suite struct Callback {
    @Test func parsesRequestLine() {
        let url = LoopbackCallback.requestURL(fromHTTP: "GET /login?code=abc&state=s1 HTTP/1.1\r\nHost: 127.0.0.1:8989\r\n\r\n", port: 8989)
        #expect(url?.absoluteString == "http://127.0.0.1:8989/login?code=abc&state=s1")
        #expect(LoopbackCallback.requestURL(fromHTTP: "POST /login HTTP/1.1\r\n\r\n", port: 8989) == nil)
    }

    @Test func listenerReturnsCallbackAndIgnoresOtherPaths() async throws {
        let port: UInt16 = 18989
        let ready = AsyncStream<Void>.makeStream()
        async let callback = LoopbackCallback.wait(port: port, timeout: .seconds(10)) {
            ready.continuation.yield()
            ready.continuation.finish()
        }
        for await _ in ready.stream {}
        let (_, miss) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/favicon.ico")!)
        #expect((miss as? HTTPURLResponse)?.statusCode == 404)
        let (body, hit) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/login?code=xyz&state=s")!)
        #expect((hit as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: body, as: UTF8.self).contains("Signed in"))
        #expect(try await callback.query == "code=xyz&state=s")
    }

    @Test func listenerShowsCancelledHeadingOnOAuthError() async throws {
        let port: UInt16 = 18990
        let ready = AsyncStream<Void>.makeStream()
        async let callback = LoopbackCallback.wait(port: port, timeout: .seconds(10)) {
            ready.continuation.yield()
            ready.continuation.finish()
        }
        for await _ in ready.stream {}
        let (body, hit) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/login?error=access_denied")!)
        #expect((hit as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: body, as: UTF8.self).contains("Sign-in cancelled"))
        #expect(try await callback.query == "error=access_denied")
    }
}
