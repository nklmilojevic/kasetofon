import Foundation
import Testing
@testable import SpotifyWebAPI

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requests: [URLRequest] = []

    func record(_ request: URLRequest) {
        lock.withLock { requests.append(request) }
    }
}

@Suite struct SpotifyLinkTests {
    @Test func parsesOpenSpotifyWebURLsAndExposesProperties() {
        let track = SpotifyLink.parse("https://open.spotify.com/track/4u7EnebtmKWzUH433cf5Qv")
        #expect(track == .track(id: "4u7EnebtmKWzUH433cf5Qv"))
        #expect(track?.id == "4u7EnebtmKWzUH433cf5Qv")
        #expect(track?.uri == "spotify:track:4u7EnebtmKWzUH433cf5Qv")
        #expect(track?.webURL.absoluteString == "https://open.spotify.com/track/4u7EnebtmKWzUH433cf5Qv")

        let album = SpotifyLink.parse("https://open.spotify.com/album/4LH4d3cOWNNsVw41Gqt2kv")
        #expect(album == .album(id: "4LH4d3cOWNNsVw41Gqt2kv"))
        #expect(album?.uri == "spotify:album:4LH4d3cOWNNsVw41Gqt2kv")
        #expect(album?.webURL.absoluteString == "https://open.spotify.com/album/4LH4d3cOWNNsVw41Gqt2kv")

        let artist = SpotifyLink.parse("https://open.spotify.com/artist/0k17h0D3J5VfsdmQ1iZtE9")
        #expect(artist == .artist(id: "0k17h0D3J5VfsdmQ1iZtE9"))
        #expect(artist?.uri == "spotify:artist:0k17h0D3J5VfsdmQ1iZtE9")
        #expect(artist?.webURL.absoluteString == "https://open.spotify.com/artist/0k17h0D3J5VfsdmQ1iZtE9")

        let playlist = SpotifyLink.parse("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")
        #expect(playlist == .playlist(id: "37i9dQZF1DXcBWIGoYBM5M"))
        #expect(playlist?.uri == "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
        #expect(playlist?.webURL.absoluteString == "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")
    }

    @Test func parsesWebURLVariantsPrefixesHostsAndQueryStrings() {
        #expect(
            SpotifyLink.parse("https://open.spotify.com/intl-en/track/4u7EnebtmKWzUH433cf5Qv?si=abc123&utm_source=copy-link#top")
            == .track(id: "4u7EnebtmKWzUH433cf5Qv")
        )
        #expect(
            SpotifyLink.parse("https://open.spotify.com/intl-de/embed/album/4LH4d3cOWNNsVw41Gqt2kv?theme=0")
            == .album(id: "4LH4d3cOWNNsVw41Gqt2kv")
        )
        #expect(
            SpotifyLink.parse("https://open.spotify.com/embed/artist/0k17h0D3J5VfsdmQ1iZtE9")
            == .artist(id: "0k17h0D3J5VfsdmQ1iZtE9")
        )
        #expect(
            SpotifyLink.parse("https://open.spotify.com/embed-podcast/playlist/37i9dQZF1DXcBWIGoYBM5M")
            == .playlist(id: "37i9dQZF1DXcBWIGoYBM5M")
        )
        #expect(
            SpotifyLink.parse("https://open.spotify.com/user/spotify/playlist/37i9dQZF1DXcBWIGoYBM5M?si=xyz")
            == .playlist(id: "37i9dQZF1DXcBWIGoYBM5M")
        )
        #expect(
            SpotifyLink.parse("https://play.spotify.com/track/4u7EnebtmKWzUH433cf5Qv/")
            == .track(id: "4u7EnebtmKWzUH433cf5Qv")
        )
        #expect(
            SpotifyLink.parse("http://www.spotify.com/intl-fr/user/alice.1/playlist/37i9dQZF1DXcBWIGoYBM5M")
            == .playlist(id: "37i9dQZF1DXcBWIGoYBM5M")
        )
    }

    @Test func parsesSpotifyURIsAndWrappedInputs() {
        #expect(SpotifyLink.parse("spotify:track:4u7EnebtmKWzUH433cf5Qv") == .track(id: "4u7EnebtmKWzUH433cf5Qv"))
        #expect(SpotifyLink.parse("spotify:album:4LH4d3cOWNNsVw41Gqt2kv") == .album(id: "4LH4d3cOWNNsVw41Gqt2kv"))
        #expect(SpotifyLink.parse("spotify:artist:0k17h0D3J5VfsdmQ1iZtE9") == .artist(id: "0k17h0D3J5VfsdmQ1iZtE9"))
        #expect(SpotifyLink.parse("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M") == .playlist(id: "37i9dQZF1DXcBWIGoYBM5M"))
        #expect(SpotifyLink.parse("spotify:user:spotify:playlist:37i9dQZF1DXcBWIGoYBM5M") == .playlist(id: "37i9dQZF1DXcBWIGoYBM5M"))
        #expect(SpotifyLink.parse(URL(string: "spotify:track:4u7EnebtmKWzUH433cf5Qv")!) == .track(id: "4u7EnebtmKWzUH433cf5Qv"))

        #expect(
            SpotifyLink.parse("  <https://open.spotify.com/track/4u7EnebtmKWzUH433cf5Qv?si=1>\n")
            == .track(id: "4u7EnebtmKWzUH433cf5Qv")
        )
        #expect(
            SpotifyLink.parse("\n<spotify:album:4LH4d3cOWNNsVw41Gqt2kv>\t")
            == .album(id: "4LH4d3cOWNNsVw41Gqt2kv")
        )
    }

    @Test func parsesKasetofonURLsDirectAndEncodedQuery() {
        #expect(SpotifyLink.parse("kasetofon://track/4u7EnebtmKWzUH433cf5Qv") == .track(id: "4u7EnebtmKWzUH433cf5Qv"))
        #expect(SpotifyLink.parse("kasetofon://album/4LH4d3cOWNNsVw41Gqt2kv") == .album(id: "4LH4d3cOWNNsVw41Gqt2kv"))
        #expect(SpotifyLink.parse("kasetofon://artist/0k17h0D3J5VfsdmQ1iZtE9") == .artist(id: "0k17h0D3J5VfsdmQ1iZtE9"))
        #expect(SpotifyLink.parse("kasetofon://playlist/37i9dQZF1DXcBWIGoYBM5M") == .playlist(id: "37i9dQZF1DXcBWIGoYBM5M"))

        let encodedWeb = "kasetofon://open?url=https%3A%2F%2Fopen.spotify.com%2Fintl-en%2Ftrack%2F4u7EnebtmKWzUH433cf5Qv%3Fsi%3Dabc"
        #expect(SpotifyLink.parse(encodedWeb) == .track(id: "4u7EnebtmKWzUH433cf5Qv"))
        #expect(SpotifyLink.parse(URL(string: encodedWeb)!) == .track(id: "4u7EnebtmKWzUH433cf5Qv"))

        let encodedURI = "kasetofon://open?url=spotify%3Aplaylist%3A37i9dQZF1DXcBWIGoYBM5M"
        #expect(SpotifyLink.parse(encodedURI) == .playlist(id: "37i9dQZF1DXcBWIGoYBM5M"))
    }

    @Test func rejectsInvalidInputs() {
        let invalid = [
            "",
            "   \n\t ",
            "<>",
            "not a url",
            "https://example.com/track/4u7EnebtmKWzUH433cf5Qv",
            "https://open.spotify.com/",
            "https://open.spotify.com/episode/4u7EnebtmKWzUH433cf5Qv",
            "https://open.spotify.com/show/4u7EnebtmKWzUH433cf5Qv",
            "https://open.spotify.com/track/",
            "https://open.spotify.com/track/bad-id_123",
            "https://open.spotify.com/track/café123",
            "https://open.spotify.com/track/4u7EnebtmKWzUH433cf5Qv/extra",
            "https://open.spotify.com/user/alice/track/4u7EnebtmKWzUH433cf5Qv",
            "spotify:episode:4u7EnebtmKWzUH433cf5Qv",
            "spotify:track:",
            "spotify:track:bad-id",
            "spotify:user::playlist:37i9dQZF1DXcBWIGoYBM5M",
            "kasetofon://open",
            "kasetofon://open?url=https%3A%2F%2Fexample.com%2Ftrack%2Fabc",
            "kasetofon://track/4u7EnebtmKWzUH433cf5Qv/extra",
            "kasetofon://episode/4u7EnebtmKWzUH433cf5Qv",
            "kasetofon://open?url=kasetofon%3A%2F%2Fopen%3Furl%3Dkasetofon%253A%252F%252Fopen%253Furl%253Dkasetofon%25253A%25252F%25252Fopen%25253Furl%25253Dspotify%25253Atrack%25253Aabc",
        ]
        for input in invalid {
            #expect(SpotifyLink.parse(input) == nil, "Expected nil for \(input)")
        }
    }

    @Test func detectsShortLinks() {
        #expect(SpotifyLink.isShortLink(URL(string: "https://spotify.link/abc123")!))
        #expect(SpotifyLink.isShortLink(URL(string: "http://spoti.fi/xyz")!))
        #expect(SpotifyLink.isShortLink(URL(string: "https://SPOTIFY.LINK/abc")!))
        #expect(!SpotifyLink.isShortLink(URL(string: "https://open.spotify.com/track/abc")!))
        #expect(!SpotifyLink.isShortLink(URL(string: "https://example.com/abc")!))
        #expect(!SpotifyLink.isShortLink(URL(string: "spotify:track:abc")!))
    }

    @Test func resolveReturnsDirectParseWithoutNetworkCall() async {
        let counter = CallCounter()
        let link = await SpotifyLink.resolve("https://open.spotify.com/track/4u7EnebtmKWzUH433cf5Qv") { request in
            counter.record(request)
            throw SpotifyError.transport("should not be called")
        }
        #expect(link == .track(id: "4u7EnebtmKWzUH433cf5Qv"))
        #expect(counter.requests.isEmpty)

        let unknown = await SpotifyLink.resolve("https://example.com/not-spotify") { request in
            counter.record(request)
            throw SpotifyError.transport("should not be called")
        }
        #expect(unknown == nil)
        #expect(counter.requests.isEmpty)
    }

    @Test func resolveFollowsResponseURLRedirect() async {
        let counter = CallCounter()
        let link = await SpotifyLink.resolve("https://spotify.link/abc123") { request in
            counter.record(request)
            let finalURL = URL(string: "https://open.spotify.com/intl-en/track/4u7EnebtmKWzUH433cf5Qv?si=123")!
            let response = HTTPURLResponse(url: finalURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(), response)
        }
        #expect(link == .track(id: "4u7EnebtmKWzUH433cf5Qv"))
        #expect(counter.requests.count == 1)
        #expect(counter.requests[0].httpMethod == "GET")
        #expect(counter.requests[0].timeoutInterval == 10)
    }

    @Test func resolveUsesLocationHeaderWhenResponseURLIsStillShort() async {
        let link = await SpotifyLink.resolve("https://spoti.fi/abc123") { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 302, httpVersion: nil,
                headerFields: ["Location": "https://open.spotify.com/album/4LH4d3cOWNNsVw41Gqt2kv?si=abc"]
            )!
            return (Data(), response)
        }
        #expect(link == .album(id: "4LH4d3cOWNNsVw41Gqt2kv"))
    }

    @Test func resolveFallsBackToHTMLBodyLinksAndURIs() async {
        let ogHTML = """
        <html><head>
        <a href="https://open.spotify.com/">Spotify</a>
        <meta property="og:url" content="https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=xyz" />
        </head></html>
        """
        let fromOG = await SpotifyLink.resolve("<https://spotify.link/interstitial>") { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(ogHTML.utf8), response)
        }
        #expect(fromOG == .playlist(id: "37i9dQZF1DXcBWIGoYBM5M"))

        let uriHTML = #"<script>window.location="spotify:artist:0k17h0D3J5VfsdmQ1iZtE9";</script>"#
        let fromURI = await SpotifyLink.resolve("https://spotify.link/uri-fallback") { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(uriHTML.utf8), response)
        }
        #expect(fromURI == .artist(id: "0k17h0D3J5VfsdmQ1iZtE9"))
    }

    @Test func resolveUnwrapsKasetofonOpenShortLinkAndHandlesErrors() async {
        let counter = CallCounter()
        let wrapped = "kasetofon://open?url=https%3A%2F%2Fspotify.link%2Fshort1"
        let link = await SpotifyLink.resolve(wrapped) { request in
            counter.record(request)
            let finalURL = URL(string: "https://open.spotify.com/track/4u7EnebtmKWzUH433cf5Qv")!
            let response = HTTPURLResponse(url: finalURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(), response)
        }
        #expect(link == .track(id: "4u7EnebtmKWzUH433cf5Qv"))
        #expect(counter.requests.first?.url?.absoluteString == "https://spotify.link/short1")

        let failed = await SpotifyLink.resolve("https://spotify.link/broken") { _ in
            throw SpotifyError.transport("offline")
        }
        #expect(failed == nil)
    }
}
