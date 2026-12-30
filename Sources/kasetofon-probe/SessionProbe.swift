import AppKit
import Foundation
import SpotifySession
import SpotifyWebAPI

enum SessionProbe {
    static func run(_ arguments: [String]) async {
        let store = KeychainTokenStore(service: "dev.nkl.kasetofon.probe", account: "spotify-session")
        let client = SpotifySessionClient(auth: SpotifySessionClient.makeAuth(store: store))
        do {
            switch arguments.first {
            case "login":
                async let callback = LoopbackCallback.wait(port: SpotifySessionClient.callbackPort, path: "/login", timeout: .seconds(180))
                try await Task.sleep(for: .milliseconds(300))
                NSWorkspace.shared.open(await client.auth.beginAuthorization())
                print("browser opened; waiting for approval")
                try await client.auth.finishAuthorization(callback: try await callback)
                print("signed in; tokens saved in the Keychain for the probe")
            case "get" where arguments.count >= 2:
                show(try await client.raw("GET", arguments[1], accept: arguments.count > 2 ? arguments[2] : "application/json"))
            case "send" where arguments.count >= 5:
                show(try await client.raw(arguments[1], arguments[2], accept: "application/json", contentType: arguments[3], body: Data(arguments[4].utf8)))
            case "graph" where arguments.count >= 4:
                show(try await client.graph(operation: arguments[1], hash: arguments[2], variablesJSON: arguments[3]))
            case "me":
                let account = try await client.currentAccount()
                print("user set: \(!account.username.isEmpty), name set: \(!account.displayName.isEmpty), country: \(account.country)")
            case "playlists":
                let found = try await client.playlists()
                let me = try await client.profile().id
                print("\(found.count) playlists, \(found.filter { $0.owner?.id == me }.count) own, \(found.filter { $0.images?.isEmpty == false }.count) with a picture")
            case "playlist" where arguments.count >= 2:
                list(try await client.playlistTracks(id: arguments[1]))
            case "tracks" where arguments.count >= 2:
                list(try await client.tracks(uris: Array(arguments.dropFirst())))
            case "liked":
                list(try await client.likedTracks())
            case "albums":
                let found = try await client.libraryAlbums(limit: 500)
                print("\(found.count) albums; first: \(found.first.map { "\($0.name) · \($0.artistNames) · \($0.year ?? "-") · \($0.images?.count ?? 0) images" } ?? "-")")
            case "artists":
                let found = try await client.libraryArtists()
                print("\(found.count) artists; first: \(found.first.map { "\($0.name) · \($0.images?.count ?? 0) images" } ?? "-")")
            case "recent":
                list(try await client.recentTracks())
            case "search" where arguments.count >= 2:
                let found = try await client.find(arguments[1])
                print("\(found.tracks?.items.count ?? 0) tracks, \(found.albums?.items.count ?? 0) albums, \(found.artists?.items.count ?? 0) artists, \(found.playlists?.items.count ?? 0) playlists")
                list(found.tracks?.items ?? [])
                print("album: \(found.albums?.items.first.map { "\($0.name) · \($0.artistNames) · \($0.year ?? "-") · \($0.uri)" } ?? "-")")
                print("artist: \(found.artists?.items.first.map { "\($0.name) · \($0.uri) · \($0.images?.count ?? 0) images" } ?? "-")")
                print("playlist: \(found.playlists?.items.first.map { "\($0.name) · \($0.owner?.display_name ?? "-") · \($0.images?.count ?? 0) images" } ?? "-")")
            case "album" where arguments.count >= 2:
                let detail = try await client.albumDetail(id: arguments[1])
                print("\(detail.album.name) · \(detail.album.artistNames) · \(detail.album.release_date ?? "-") · \(detail.album.album_type ?? "-") · \(detail.album.images?.count ?? 0) images")
                list(detail.tracks)
            case "artist" where arguments.count >= 2:
                let detail = try await client.artistDetail(id: arguments[1])
                print("\(detail.artist.name) · \(detail.artist.images?.count ?? 0) images · \(detail.albums.count) albums · \(detail.singles.count) singles")
                print("albums: \(detail.albums.prefix(4).map { "\($0.name) (\($0.year ?? "-"))" }.joined(separator: ", "))")
                list(detail.popular)
            case "contains" where arguments.count >= 2:
                print(try await client.contains(uris: Array(arguments.dropFirst())))
            case "save" where arguments.count >= 3:
                try await client.save(arguments[1] == "on", uris: Array(arguments.dropFirst(2)))
                print("written; now \(try await client.contains(uris: Array(arguments.dropFirst(2))))")
            case "scratch-add" where arguments.count >= 2:
                var name = ProtoWriter()
                name.message(1) { operation in
                    operation.uint(1, 6)
                    operation.message(6) { $0.message(1) { $0.message(1) { $0.string(1, "Kasetofon probe scratch") } } }
                }
                let created = try await client.raw(
                    "POST", "/playlist/v2/playlist?base-permission=BLOCKED", accept: "application/x-protobuf",
                    contentType: "application/x-protobuf", body: name.data
                )
                guard let uri = try ProtoReader.fields(created).first(1)?.string, let id = uri.split(separator: ":").last.map(String.init) else {
                    print("could not create a scratch playlist")
                    exit(1)
                }
                print("created an unlisted private playlist (not in the library)")
                try await client.add(uris: Array(arguments.dropFirst()), toPlaylist: id)
                list(try await client.playlistTracks(id: id))
            default:
                print("usage: session login | get <path-or-url> [accept] | send <METHOD> <path-or-url> <content-type> <body> | graph <operation> <sha256> <variables-json>")
            }
        } catch {
            print("error: \(error.localizedDescription)")
            exit(1)
        }
    }

    static func list(_ tracks: [Track]) {
        print("\(tracks.count) tracks")
        for track in tracks.prefix(3) {
            print("  \(track.name) · \(track.artistNames) · \(track.album?.name ?? "-") · \(track.duration_ms) ms · \(track.album?.images?.count ?? 0) images · \(track.uri)")
        }
    }

    static func show(_ data: Data) {
        if let out = ProcessInfo.processInfo.environment["OUT"] { try? data.write(to: URL(fileURLWithPath: out)) }
        print("\(data.count) bytes")
        if let text = String(data: data.prefix(1500), encoding: .utf8) {
            print(text)
        } else {
            print("binary; top-level proto fields: \(((try? ProtoReader.fields(data)) ?? []).prefix(20).map { String($0.number) }.joined(separator: ","))")
        }
    }
}
