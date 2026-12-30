import AppKit
import Observation
import PlayerCore
import SpotifyWebAPI

@MainActor
@Observable
final class LibraryModel {
    private let spotify: SpotifyModel
    private let session: SessionModel
    private(set) var profile: UserProfile?
    private(set) var playlists: [Playlist] = []
    private(set) var saved: [String: Bool] = [:]
    private(set) var error: String?
    private(set) var notice: String?
    private(set) var noticeID = 0
    private var loadedState: String?
    private var checking: Set<String> = []

    init(spotify: SpotifyModel, session: SessionModel) {
        self.spotify = spotify
        self.session = session
        track { [weak self] in self?.sourceChanged() }
    }

    var isSignedIn: Bool { spotify.isSignedIn || session.isSignedIn }
    var isRestoring: Bool { spotify.isRestoring || session.isRestoring }
    var isSigningIn: Bool { spotify.isSigningIn || session.isSigningIn }
    var profileImageURL: URL? { profile?.images?.url(atLeast: 64) ?? session.account?.avatarURL }

    var source: (any MusicCatalog)? {
        switch (session.catalog, spotify.isSignedIn ? spotify.api : nil) {
        case let (primary?, secondary?): FallbackCatalog(primary: primary, secondary: secondary)
        case let (primary?, nil): primary
        case let (nil, secondary?): secondary
        default: nil
        }
    }

    var ownPlaylists: [Playlist] {
        playlists.filter(isOwned)
    }

    func isOwned(_ playlist: Playlist) -> Bool {
        guard let ownerID = playlist.owner?.id, let userID = profile?.id else { return false }
        return ownerID == userID
    }

    func isPlaylistSaved(uri: String) -> Bool {
        playlists.contains { $0.uri == uri }
    }

    func playlist(id: String) -> Playlist? {
        playlists.first { $0.id == id }
    }

    private func sourceChanged() {
        let state = "\(session.isSignedIn)-\(spotify.isSignedIn)"
        guard state != loadedState else { return }
        loadedState = state
        saved = [:]
        checking = []
        guard source != nil else {
            profile = nil
            playlists = []
            return
        }
        Task { await reload() }
    }

    func reload() async {
        await attempt { source in
            let profile = try? await source.profile()
            let playlists = try await source.playlists()
            self.profile = profile
            self.playlists = playlists
        }
    }

    func signOut() {
        if session.isSignedIn { session.signOut() }
        if spotify.isSignedIn { spotify.signOut() }
    }

    func reportError(_ message: String) {
        error = message
    }

    func reportNotice(_ message: String) {
        notice = message
        noticeID += 1
    }

    @discardableResult
    func attempt(_ work: (any MusicCatalog) async throws -> Void) async -> Bool {
        guard let source else {
            error = SpotifyError.notSignedIn.localizedDescription
            return false
        }
        do {
            try await work(source)
            error = nil
            return true
        } catch is CancellationError {
            return false
        } catch SpotifyError.signInFailed(let reason) {
            if session.isSignedIn { session.signOut() } else { spotify.signOut() }
            error = "Signed out: \(reason)"
            return false
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func markSaved(_ uris: [String]) {
        for uri in uris { saved[uri] = true }
    }

    func checkSaved(_ uri: String) {
        checkSaved([uri])
    }

    func checkSaved(_ uris: [String]) {
        guard let source else { return }
        var seen = Set<String>()
        let needed = uris.filter { uri in
            (uri.hasPrefix("spotify:track:") || uri.hasPrefix("spotify:album:") || uri.hasPrefix("spotify:artist:"))
                && saved[uri] == nil
                && !checking.contains(uri)
                && seen.insert(uri).inserted
        }
        guard !needed.isEmpty else { return }
        for uri in needed { checking.insert(uri) }
        Task {
            defer { for uri in needed { checking.remove(uri) } }
            for start in stride(from: 0, to: needed.count, by: 100) {
                let batch = Array(needed[start..<min(start + 100, needed.count)])
                if let results = try? await source.contains(uris: batch) {
                    for (uri, value) in zip(batch, results) { saved[uri] = value }
                }
            }
        }
    }

    func setSaved(_ target: Bool, uri: String) {
        setSaved(target, uris: [uri])
    }

    func setSaved(_ target: Bool, uris: [String]) {
        var seen = Set<String>()
        let unique = uris.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { return }

        let playlistURIs = unique.filter { $0.hasPrefix("spotify:playlist:") }
        let libraryURIs = unique.filter { !$0.hasPrefix("spotify:playlist:") }

        if !libraryURIs.isEmpty {
            let previous = Dictionary(uniqueKeysWithValues: libraryURIs.map { ($0, saved[$0]) })
            for uri in libraryURIs { saved[uri] = target }
            Task {
                let ok = await attempt { try await $0.save(target, uris: libraryURIs) }
                if !ok {
                    for (uri, value) in previous { saved[uri] = value }
                }
            }
        }

        if !playlistURIs.isEmpty {
            if !target {
                let previous = playlists
                let removing = Set(playlistURIs)
                playlists.removeAll { removing.contains($0.uri) }
                Task {
                    let ok = await attempt { try await $0.save(false, uris: playlistURIs) }
                    if !ok { playlists = previous }
                }
            } else {
                Task {
                    await attempt { source in
                        try await source.save(true, uris: playlistURIs)
                        self.playlists = try await source.playlists()
                    }
                }
            }
        }
    }

    func toggleSaved(_ uri: String) {
        setSaved(!(saved[uri] ?? false), uri: uri)
    }

    func createPlaylist(name: String, description: String, isPublic: Bool) async -> Playlist? {
        var created: Playlist?
        let ok = await attempt { source in
            created = try await source.createPlaylist(name: name, description: description, isPublic: isPublic)
        }
        guard ok, let created else { return nil }
        playlists.insert(created, at: 0)
        return created
    }

    func updatePlaylist(_ playlist: Playlist, name: String, description: String) async -> Playlist? {
        let ok = await attempt { source in
            try await source.updatePlaylist(id: playlist.id, name: name, description: description)
        }
        guard ok else { return nil }
        if let index = playlists.firstIndex(where: { $0.id == playlist.id }) {
            playlists[index].name = name
            playlists[index].description = description
            return playlists[index]
        }
        var updated = playlist
        updated.name = name
        updated.description = description
        return updated
    }

    func deletePlaylist(_ playlist: Playlist) async -> Bool {
        await deletePlaylists([playlist])
    }

    func deletePlaylists(_ targets: [Playlist]) async -> Bool {
        guard !targets.isEmpty else { return true }
        var seen = Set<String>()
        let uris = targets.map(\.uri).filter { seen.insert($0).inserted }
        let ids = Set(targets.map(\.id))
        let previous = playlists
        playlists.removeAll { ids.contains($0.id) }
        let ok = await attempt { try await $0.save(false, uris: uris) }
        if !ok { playlists = previous }
        return ok
    }

    func add(_ uri: String, to playlist: Playlist) {
        add([uri], to: playlist)
    }

    func add(_ uris: [String], to playlist: Playlist) {
        guard !uris.isEmpty else { return }
        Task {
            let ok = await attempt { try await $0.add(uris: uris, toPlaylist: playlist.id) }
            if ok, let index = playlists.firstIndex(where: { $0.id == playlist.id }), let count = playlists[index].trackCount {
                playlists[index].trackCount = count + uris.count
            }
        }
    }

    func remove(_ uris: [String], from playlist: Playlist) async -> Bool {
        guard !uris.isEmpty else { return true }
        let ok = await attempt { try await $0.remove(uris: uris, fromPlaylist: playlist.id) }
        if ok, let index = playlists.firstIndex(where: { $0.id == playlist.id }), let count = playlists[index].trackCount {
            playlists[index].trackCount = max(0, count - uris.count)
        }
        return ok
    }

    func reorder(_ playlist: Playlist, moves: [ReorderMove]) async -> Bool {
        guard !moves.isEmpty else { return true }
        return await attempt { source in
            for move in moves {
                try await source.reorderPlaylist(
                    id: playlist.id,
                    rangeStart: move.rangeStart,
                    insertBefore: move.insertBefore,
                    rangeLength: move.rangeLength
                )
            }
        }
    }
}
