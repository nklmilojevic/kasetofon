import Foundation
import Testing
@testable import LyricsKit

@Suite struct LRCParsing {
    @Test func parsesTimestampsAndSorts() {
        let lyrics = Lyrics(lrc: "[ar:Queen]\n[00:06.51] Caught in a landslide\n[00:00.05] Is this the real life?\n[01:02.5]\n", source: "t")
        #expect(lyrics.lines == [
            LyricLine(startMs: 50, text: "Is this the real life?"),
            LyricLine(startMs: 6510, text: "Caught in a landslide"),
            LyricLine(startMs: 62500, text: ""),
        ])
        #expect(lyrics.isSynced)
    }

    @Test func repeatedTimestampsExpand() {
        let lyrics = Lyrics(lrc: "[00:10.00][00:30.00]Chorus", source: "t")
        #expect(lyrics.lines.map(\.startMs) == [10000, 30000])
    }

    @Test func currentLineFollowsPosition() {
        let lyrics = Lyrics(lrc: "[00:05.00]a\n[00:10.00]b", source: "t")
        #expect(lyrics.lineIndex(atMs: 1000) == nil)
        #expect(lyrics.lineIndex(atMs: 5000) == 0)
        #expect(lyrics.lineIndex(atMs: 99000) == 1)
        #expect(Lyrics(plain: "a\nb", source: "t").lineIndex(atMs: 5000) == nil)
    }
}

final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [(String, Int)]
    private(set) var urls: [String] = []
    init(_ replies: [(String, Int)]) { self.replies = replies }
    var fetch: LRCLIBProvider.Fetch {
        { [self] request in
            lock.withLock {
                urls.append(request.url!.absoluteString)
                let reply = replies.isEmpty ? ("", 500) : replies.removeFirst()
                return (Data(reply.0.utf8), reply.1)
            }
        }
    }
}

let query = LyricsQuery(uri: "spotify:track:1", title: "Song", artist: "Band, Guest", album: "Album", durationMs: 200_400)

@Suite struct LRCLIB {
    @Test func exactMatchPrefersSyncedLyrics() async throws {
        let recorder = Recorder([(#"{"duration":200,"instrumental":false,"plainLyrics":"a","syncedLyrics":"[00:01.00]a"}"#, 200)])
        let lyrics = try await LRCLIBProvider(fetch: recorder.fetch).lyrics(for: query)
        #expect(lyrics?.isSynced == true)
        #expect(recorder.urls[0] == "https://lrclib.net/api/get?album_name=Album&artist_name=Band&duration=200&track_name=Song")
    }

    @Test func fallsBackToSearchWithinThreeSeconds() async throws {
        let recorder = Recorder([
            ("", 404),
            (#"[{"duration":260,"syncedLyrics":"[00:01.00]wrong"},{"duration":202,"plainLyrics":"right"}]"#, 200),
        ])
        let lyrics = try await LRCLIBProvider(fetch: recorder.fetch).lyrics(for: query)
        #expect(lyrics?.lines.map(\.text) == ["right"])
        #expect(lyrics?.isSynced == false)
    }

    @Test func instrumentalIsReported() async throws {
        let recorder = Recorder([(#"{"duration":200,"instrumental":true,"plainLyrics":null,"syncedLyrics":null}"#, 200)])
        #expect(try await LRCLIBProvider(fetch: recorder.fetch).lyrics(for: query)?.isInstrumental == true)
    }

    @Test func serviceCachesMissesButNotOutages() async {
        let down = Recorder([("", 503), ("", 404), ("[]", 200)])
        let service = LyricsService(providers: [LRCLIBProvider(fetch: down.fetch)])
        #expect(await service.lyrics(for: query) == nil)
        #expect(await service.lyrics(for: query) == nil)
        #expect(await service.lyrics(for: query) == nil)
        #expect(down.urls.count == 3)
    }

    @Test func clearMissesAllowsRetryAfterProviderBecomesAvailable() async {
        let recorder = Recorder([
            ("", 404), ("[]", 200),
            (#"{"duration":200,"instrumental":false,"plainLyrics":"hello","syncedLyrics":null}"#, 200),
        ])
        let service = LyricsService(providers: [LRCLIBProvider(fetch: recorder.fetch)])
        #expect(await service.lyrics(for: query) == nil)
        await service.clearMisses()
        #expect(await service.lyrics(for: query)?.lines.map(\.text) == ["hello"])
    }
}
