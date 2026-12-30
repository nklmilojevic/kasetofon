import Foundation
import Testing
import SpotifyWebAPI
@testable import SpotifySession

final class MemoryStore: TokenStore, @unchecked Sendable {
    private var tokens: SpotifyTokens?
    init(_ tokens: SpotifyTokens?) { self.tokens = tokens }
    func load() -> SpotifyTokens? { tokens }
    func save(_ tokens: SpotifyTokens?) { self.tokens = tokens }
}

final class FakeServer: @unchecked Sendable {
    struct Reply { var status = 200; var body = Data() }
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
            return (reply.body, HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

let resolved = FakeServer.Reply(body: Data(#"{"dealer":["dealer.example:443"],"spclient":["sp.example:443"]}"#.utf8))

func client(_ server: FakeServer) -> SpotifySessionClient {
    let tokens = SpotifyTokens(accessToken: "access", refreshToken: "refresh", expiresAt: Date().addingTimeInterval(3600))
    return SpotifySessionClient(auth: SpotifySessionClient.makeAuth(store: MemoryStore(tokens), transport: server.transport), transport: server.transport)
}

@Suite struct ClusterParsing {
    static let plainPush = "ClgSBWRldi0xGjUI6AcSE3Nwb3RpZnk6cGxheWxpc3Q6cDE6EgoQc3BvdGlmeTp0cmFjazp0MVCIJ1jAmgxgASIYCgVkZXYtMRIPEP//AxoHQmVkcm9vbTgE"
    static let gzipPush = "H4sIAAAAAAAC/+OKEGJNSS3TNZQy5XjBLiRcXJBfkplWaVWQk1iZk1lcYlVgaCXEJQATLilKTM62KjEM6FCPODCLJ4FRSYILol+IX+D/f2YpdqfUlKL8/FwLFgAfM7f2WgAAAA=="

    @Test func readsDevicesActiveDeviceAndPlayback() throws {
        let update = try ProtoReader.fields(Data(base64Encoded: Self.plainPush)!)
        let cluster = try Cluster(data: update.first(1)!.bytes)
        #expect(cluster.devices == [SessionDevice(id: "dev-1", name: "Bedroom", kind: 4, volumePercent: 100)])
        #expect(cluster.activeDevice?.name == "Bedroom")
        #expect(cluster.playback?.trackURI == "spotify:track:t1")
        #expect(cluster.playback?.contextURI == "spotify:playlist:p1")
        #expect(cluster.playback?.isPlaying == true)
        #expect(cluster.playback?.positionMs(atEpochMs: 3000) == 7000)
        #expect(cluster.devices[0].symbolName == "hifispeaker")
    }

    @Test func dealerPushesDecodePlainAndGzip() {
        for (payload, encoding) in [(Self.plainPush, ""), (Self.gzipPush, #","Transfer-Encoding":"gzip""#)] {
            let json = #"{"type":"message","uri":"hm://connect-state/v1/cluster","headers":{"Content-Type":"application/octet-stream"\#(encoding)},"payloads":["\#(payload)"]}"#
            guard case .cluster(let cluster) = DealerMessage(json: json) else {
                Issue.record("expected a cluster push")
                continue
            }
            #expect(cluster.devices.map(\.name) == ["Bedroom"])
        }
    }

    @Test func dealerConnectionAndRequests() {
        #expect(DealerMessage(json: #"{"type":"message","uri":"hm://pusher/v1/connections/abc","headers":{"Spotify-Connection-Id":"conn-1"}}"#) == .connection(id: "conn-1"))
        #expect(DealerMessage(json: #"{"type":"request","key":"k1","payload":{}}"#) == .request(key: "k1"))
        #expect(DealerMessage(json: "garbage") == .other)
    }

    @Test func observerStateIsHiddenAndCarriesDeviceID() throws {
        let fields = try ProtoReader.fields(ConnectState.observerState(deviceID: "abc123", sessionID: "s", messageID: 7, nowMs: 99))
        let info = fields.first(2)!.fields.first(1)!.fields
        #expect(info.first(10)?.string == "abc123")
        #expect(info.first(4)!.fields.first(12)?.value == 1)
        #expect(info.first(4)!.fields.first(2) == nil)
        #expect(fields.first(6)?.value == 7)
        #expect(fields.first(12)?.value == 99)
    }

    @Test func commandBodiesMatchTheWireFormat() throws {
        let body = ConnectState.commandBody(.seek(ms: 1500), deviceID: "me", commandID: "cid", nowMs: 5)
        let json = try JSONSerialization.jsonObject(with: body) as! [String: [String: Any]]
        #expect(json["command"]?["endpoint"] as? String == "seek_to")
        #expect(json["command"]?["value"] as? Int == 1500)
        #expect((json["command"]?["logging_params"] as? [String: Any])?["device_identifier"] as? String == "me")
        #expect(SessionCommand.next.fields["endpoint"] as? String == "skip_next")
    }
}

@Suite struct SessionRequests {
    static let home = #"{"data":{"homeSections":{"sections":[{"sectionItems":{"totalCount":3,"items":[{"content":{"data":{"__typename":"Playlist","name":"Discover Weekly","description":"Hidden gems","uri":"spotify:playlist:dw","images":{"items":[{"sources":[{"url":"https://img.example/dw"}]}]}}}},{"content":{"data":{"__typename":"NotFound"}}},{"content":{"data":{"__typename":"Playlist","name":"DJ","uri":"spotify:playlist:37i9dQZF1EYkqdzj48dyYq"}}}]}}]}}}"#

    @Test func madeForYouSkipsMissingItemsAndTheDJ() {
        let playlists = SessionParsing.madeForYou(Data(Self.home.utf8))
        #expect(playlists == [SessionPlaylist(uri: "spotify:playlist:dw", name: "Discover Weekly", description: "Hidden gems", image: URL(string: "https://img.example/dw"))])
        #expect(playlists?.first?.id == "dw")
    }

    @Test func madeForYouFallsBackToTheSecondQueryHash() async throws {
        let server = FakeServer([.init(status: 412, body: Data("PersistedQueryNotFound".utf8)), .init(body: Data(Self.home.utf8))])
        let playlists = try await client(server).madeForYou(country: "RS")
        #expect(playlists.map(\.name) == ["Discover Weekly"])
        #expect(server.requests.count == 2)
        #expect(server.requests[0].url?.absoluteString == "https://api-partner.spotify.com/pathfinder/v2/query")
        #expect(server.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer access")
        let first = String(decoding: server.requests[0].httpBody!, as: UTF8.self)
        let second = String(decoding: server.requests[1].httpBody!, as: UTF8.self)
        #expect(first.contains("eb3fba2d") && second.contains("b1580163"))
    }

    @Test func playlistReadsTrackURIsOnly() async throws {
        let body = #"{"attributes":{"name":"Release Radar"},"contents":{"items":[{"uri":"spotify:track:a"},{"uri":"spotify:episode:e"},{"uri":"spotify:track:b"}]}}"#
        let server = FakeServer([resolved, .init(body: Data(body.utf8))])
        let contents = try await client(server).playlist(id: "rr")
        #expect(contents == SessionPlaylistContents(name: "Release Radar", trackURIs: ["spotify:track:a", "spotify:track:b"]))
        #expect(server.requests[1].url?.path == "/playlist/v2/playlist/rr")
        #expect(server.requests[1].url?.host == "sp.example")
    }

    @Test func transferNamesTheTargetTwice() async throws {
        let server = FakeServer([resolved, .init()])
        try await client(server).transfer(to: "sonos-1")
        #expect(server.requests[1].httpMethod == "POST")
        #expect(server.requests[1].url?.path == "/connect-state/v1/connect/transfer/from/sonos-1/to/sonos-1")
    }

    @Test func volumeIsScaledTo16Bits() async throws {
        let server = FakeServer([resolved, .init()])
        try await client(server).setVolume(percent: 50, on: "sonos-1")
        #expect(String(decoding: server.requests[1].httpBody!, as: UTF8.self) == #"{"volume":32767}"#)
        #expect(server.requests[1].url?.path.hasSuffix("/to/sonos-1") == true)
    }

    @Test func failuresCarryTheStatus() async {
        let server = FakeServer([resolved, .init(status: 403, body: Data("forbidden".utf8))])
        await #expect(throws: SpotifyError.http(status: 403, message: "forbidden")) { try await client(server).transfer(to: "x") }
    }

    @Test func lyricsParseSyncedLinesAndBlankNotes() {
        let body = #"{"lyrics":{"syncType":"LINE_SYNCED","providerDisplayName":"Musixmatch","lines":[{"startTimeMs":"1200","words":"First"},{"startTimeMs":"5000","words":"♪"}]}}"#
        let lyrics = SessionParsing.lyrics(Data(body.utf8))
        #expect(lyrics?.isSynced == true)
        #expect(lyrics?.lines == [.init(startMs: 1200, text: "First"), .init(startMs: 5000, text: "")])
    }

    @Test func missingLyricsAreNotAnError() async throws {
        let server = FakeServer([resolved, .init(status: 404)])
        #expect(try await client(server).lyrics(trackID: "t1") == nil)
        #expect(server.requests[1].url?.path == "/color-lyrics/v2/track/t1")
    }

    @Test func qualityIsWrittenForOneDevice() async throws {
        let server = FakeServer([resolved, .init()])
        try await client(server).setQuality(level: 4, on: "dev-1")
        #expect(String(decoding: server.requests[1].httpBody!, as: UTF8.self) == #"{"device_descriptor":{"device_id":"dev-1"},"field":[{"id":"AUDIO_QUALITY","value":{"int_value":4}}]}"#)
    }

    @Test func playCommandCarriesContextAndSkipTarget() throws {
        let inContext = SessionCommand.play(contextURI: "spotify:playlist:p", uris: [], trackURI: "spotify:track:t").fields
        #expect((inContext["context"] as? [String: Any])?["url"] as? String == "context://spotify:playlist:p")
        #expect(((inContext["options"] as? [String: Any])?["skip_to"] as? [String: String])?["track_uri"] == "spotify:track:t")
        let loose = SessionCommand.play(contextURI: nil, uris: ["spotify:track:a", "spotify:track:b"], trackURI: nil).fields
        let pages = (loose["context"] as? [String: Any])?["pages"] as? [[String: [[String: String]]]]
        #expect(pages?.first?["tracks"]?.map { $0["uri"] } == ["spotify:track:a", "spotify:track:b"])
    }

    @Test func gzipRejectsGarbage() {
        #expect(Gzip.inflate(Data([1, 2, 3])) == nil)
    }
}
