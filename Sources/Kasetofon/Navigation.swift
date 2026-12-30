import AppKit
import Observation
import PlayerCore
import LyricsKit
import SpotifySession
import SpotifyWebAPI

enum Route: Equatable {
    case home, search, liked, albums, artists, recent, madeForYou, clientID
    case sessionPlaylist(SessionPlaylist)
    case playlist(Playlist)
    case album(AlbumRef)
    case artist(ArtistRef)
}

@MainActor
@Observable
final class Navigator {
    private(set) var current = Route.home
    private(set) var history: [Route] = []
    private(set) var forwardHistory: [Route] = []
    var query = ""
    var pendingLink: String?
    var panelTab = UserDefaults.standard.integer(forKey: "panelTab") {
        didSet { UserDefaults.standard.set(panelTab, forKey: "panelTab") }
    }
    var panelRequests = 0
    var shelfRows = max(1, min(3, UserDefaults.standard.object(forKey: "shelfRows") as? Int ?? 2)) {
        didSet { UserDefaults.standard.set(shelfRows, forKey: "shelfRows") }
    }

    func showPanel(tab: Int) {
        panelTab = tab
        panelRequests += 1
    }

    var canGoBack: Bool { !history.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }

    func go(_ route: Route) {
        guard route != current else { return }
        history.append(current)
        if history.count > 50 { history.removeFirst() }
        forwardHistory.removeAll()
        current = route
    }

    func back() {
        guard let previous = history.popLast() else { return }
        forwardHistory.append(current)
        if forwardHistory.count > 50 { forwardHistory.removeFirst() }
        current = previous
    }

    func forward() {
        guard let next = forwardHistory.popLast() else { return }
        history.append(current)
        if history.count > 50 { history.removeFirst() }
        current = next
    }

    func removePlaylist(id: String) {
        removePlaylists(ids: [id])
    }

    func removePlaylists(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        history.removeAll { if case .playlist(let playlist) = $0 { ids.contains(playlist.id) } else { false } }
        forwardHistory.removeAll { if case .playlist(let playlist) = $0 { ids.contains(playlist.id) } else { false } }
        if case .playlist(let playlist) = current, ids.contains(playlist.id) {
            current = history.popLast() ?? .home
        }
    }

    func replacePlaylist(_ updated: Playlist) {
        for index in history.indices {
            if case .playlist(let playlist) = history[index], playlist.id == updated.id {
                history[index] = .playlist(updated)
            }
        }
        for index in forwardHistory.indices {
            if case .playlist(let playlist) = forwardHistory[index], playlist.id == updated.id {
                forwardHistory[index] = .playlist(updated)
            }
        }
        if case .playlist(let playlist) = current, playlist.id == updated.id {
            current = .playlist(updated)
        }
    }
}

@MainActor
struct AppContext {
    let model: AppModel
    let spotify: SpotifyModel
    let session: SessionModel
    let library: LibraryModel
    let router: PlaybackRouter
    let navigator: Navigator
    let lyrics: LyricsService
}

extension AppContext {
    func show(artists: [ArtistRef], from view: NSView) {
        guard library.isSignedIn, !artists.isEmpty else { return }
        if artists.count == 1 { return navigator.go(.artist(artists[0])) }
        let menu = NSMenu()
        for artist in artists { menu.addAction(artist.name) { [navigator] in navigator.go(.artist(artist)) } }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    func show(album: AlbumRef?) {
        guard library.isSignedIn, let album else { return }
        navigator.go(.album(album))
    }

    func showCurrentAlbum() {
        let playing = router.nowPlaying
        guard library.isSignedIn, let uri = playing.albumURI, let id = uri.split(separator: ":").last else { return }
        navigator.go(.album(AlbumRef(id: String(id), name: playing.album, uri: uri, artists: playing.artistRefs)))
    }

    func copySpotifyLink(forURI uri: String) {
        guard let url = spotifyWebURL(forURI: uri) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        library.reportNotice("Link copied.")
    }

    func openSpotifyLink(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard model.phase == .ready, library.isSignedIn else {
            navigator.pendingLink = trimmed
            return
        }
        Task {
            guard let link = await SpotifyLink.resolve(trimmed) else {
                library.reportError("That doesn’t look like a Spotify link.")
                return
            }
            switch link {
            case .album(let id):
                navigator.go(.album(AlbumRef(id: id, name: "", uri: "spotify:album:\(id)")))
            case .artist(let id):
                navigator.go(.artist(ArtistRef(id: id, name: "", uri: "spotify:artist:\(id)")))
            case .playlist(let id):
                let existing = library.playlist(id: id) ?? Playlist(id: id, name: "", uri: "spotify:playlist:\(id)")
                navigator.go(.playlist(existing))
            case .track(let id):
                let uri = "spotify:track:\(id)"
                if let track = try? await library.source?.tracks(uris: [uri]).first {
                    router.play(track: track, in: [track], contextURI: nil)
                    if let album = track.album {
                        navigator.go(.album(album))
                    }
                } else {
                    router.play(uri: uri)
                }
            }
        }
    }
}

func spotifyWebURL(forURI uri: String) -> URL? {
    let parts = uri.split(separator: ":")
    guard parts.count == 3, parts[0] == "spotify" else { return nil }
    return URL(string: "https://open.spotify.com/\(parts[1])/\(parts[2])")
}
