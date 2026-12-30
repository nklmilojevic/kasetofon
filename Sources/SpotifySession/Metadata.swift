import Foundation
import SpotifyWebAPI

enum SpotifyID {
    private static let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)

    static func base62(_ gid: Data) -> String? {
        guard gid.count == 16 else { return nil }
        var value = gid.reduce(UInt128(0)) { $0 << 8 | UInt128($1) }
        var characters = [UInt8](repeating: alphabet[0], count: 22)
        for index in stride(from: 21, through: 0, by: -1) {
            characters[index] = alphabet[Int(value % 62)]
            value /= 62
        }
        return String(decoding: characters, as: UTF8.self)
    }

    static func gid(_ id: String) -> Data? {
        guard id.utf8.count == 22 else { return nil }
        var value = UInt128(0)
        for character in id.utf8 {
            guard let digit = alphabet.firstIndex(of: character) else { return nil }
            let (product, overflow) = value.multipliedReportingOverflow(by: 62)
            guard !overflow else { return nil }
            value = product + UInt128(digit)
        }
        return Data((0..<16).map { UInt8(truncatingIfNeeded: value >> (8 * UInt128(15 - $0))) })
    }

    static func id(ofURI uri: String) -> String {
        uri.split(separator: ":").last.map(String.init) ?? uri
    }
}

extension ProtoField {
    var signed: Int { Int(Int64(bitPattern: value >> 1) ^ -Int64(bitPattern: value & 1)) }
}

struct ArtistRecord: Equatable {
    var artist: ArtistRef
    var popular: [String] = []
    var albums: [String] = []
    var singles: [String] = []
}

struct AlbumRecord: Equatable {
    var album: AlbumRef
    var trackURIs: [String] = []
}

enum Metadata {
    static let path = "/extended-metadata/v0/extended-metadata"
    static let batchSize = 200

    static func kind(ofURI uri: String) -> UInt64? {
        let parts = uri.split(separator: ":")
        guard parts.count == 3, parts[0] == "spotify" else { return nil }
        switch parts[1] {
        case "artist": return 8
        case "album": return 9
        case "track": return 10
        default: return nil
        }
    }

    static func request(uris: [String]) -> Data {
        var writer = ProtoWriter()
        for uri in uris {
            guard let kind = kind(ofURI: uri) else { continue }
            writer.message(2) { entity in
                entity.string(1, uri)
                entity.message(2) { $0.uint(1, kind) }
            }
        }
        return writer.data
    }

    static func response(_ data: Data) -> [String: Data] {
        var found: [String: Data] = [:]
        for array in ((try? ProtoReader.fields(data)) ?? []).all(2) {
            for entity in array.fields.all(3) {
                let fields = entity.fields
                guard let uri = fields.first(2)?.string, let value = fields.first(3)?.fields.first(2)?.bytes, !value.isEmpty else { continue }
                found[uri] = value
            }
        }
        return found
    }

    static func images(_ group: [ProtoField]) -> [SpotifyImage]? {
        let images = group.all(1).compactMap { image -> SpotifyImage? in
            let fields = image.fields
            guard let id = fields.first(1)?.bytes, !id.isEmpty,
                  let url = URL(string: "https://i.scdn.co/image/" + id.map { String(format: "%02x", $0) }.joined())
            else { return nil }
            let width = fields.first(3)?.signed ?? 0
            let height = fields.first(4)?.signed ?? 0
            return SpotifyImage(url: url, width: width > 0 ? width : nil, height: height > 0 ? height : nil)
        }
        return images.isEmpty ? nil : images.sorted { ($0.width ?? 0) < ($1.width ?? 0) }
    }

    static func artistRef(_ fields: [ProtoField]) -> ArtistRef? {
        guard let id = fields.first(1).flatMap({ SpotifyID.base62($0.bytes) }) else { return nil }
        return ArtistRef(id: id, name: fields.first(2)?.string ?? "", uri: "spotify:artist:\(id)")
    }

    static func date(_ fields: [ProtoField]) -> String? {
        guard let year = fields.first(1)?.signed, year > 0 else { return nil }
        var text = String(format: "%04d", year)
        for number in [2, 3] {
            guard let part = fields.first(number)?.signed, part > 0 else { break }
            text += String(format: "-%02d", part)
        }
        return text
    }

    static func albumRef(_ fields: [ProtoField]) -> AlbumRef? {
        guard let id = fields.first(1).flatMap({ SpotifyID.base62($0.bytes) }) else { return nil }
        let artists = fields.all(3).compactMap { artistRef($0.fields) }
        let type: String? = switch fields.first(4)?.value {
        case 1: "album"
        case 2: "single"
        case 3: "compilation"
        case 4: "ep"
        default: nil
        }
        return AlbumRef(
            id: id, name: fields.first(2)?.string ?? "", uri: "spotify:album:\(id)",
            images: fields.first(17).flatMap { images($0.fields) }, artists: artists.isEmpty ? nil : artists,
            album_type: type, release_date: fields.first(6).flatMap { date($0.fields) }
        )
    }

    static func track(_ data: Data) -> Track? {
        guard let fields = try? ProtoReader.fields(data), let id = fields.first(1).flatMap({ SpotifyID.base62($0.bytes) }) else { return nil }
        return Track(
            id: id, name: fields.first(2)?.string ?? "", uri: "spotify:track:\(id)",
            duration_ms: max(0, fields.first(7)?.signed ?? 0), explicit: fields.first(9).map { $0.value != 0 },
            artists: fields.all(4).compactMap { artistRef($0.fields) }, album: fields.first(3).flatMap { albumRef($0.fields) },
            track_number: fields.first(5)?.signed
        )
    }

    static func album(_ data: Data) -> AlbumRecord? {
        guard let fields = try? ProtoReader.fields(data), var album = albumRef(fields) else { return nil }
        let tracks = fields.all(11).flatMap { disc in
            disc.fields.all(3).compactMap { $0.fields.first(1).flatMap { SpotifyID.base62($0.bytes) } }
        }
        album.total_tracks = tracks.count
        return AlbumRecord(album: album, trackURIs: tracks.map { "spotify:track:\($0)" })
    }

    private static func firstAlbums(_ groups: [ProtoField]) -> [String] {
        groups.compactMap { group in
            group.fields.first(1)?.fields.first(1).flatMap { SpotifyID.base62($0.bytes) }.map { "spotify:album:\($0)" }
        }
    }

    static func artist(_ data: Data, country: String) -> ArtistRecord? {
        guard let fields = try? ProtoReader.fields(data), var artist = artistRef(fields) else { return nil }
        artist.images = fields.first(17).flatMap { images($0.fields) }
            ?? images(fields.all(11).map { ProtoField(number: 1, value: 0, bytes: $0.bytes) })
        let charts = fields.all(4).map { chart -> (country: String, tracks: [String]) in
            let chartFields = chart.fields
            let tracks = chartFields.all(2).compactMap { $0.fields.first(1).flatMap { SpotifyID.base62($0.bytes) } }
            return (chartFields.first(1)?.string ?? "", tracks.map { "spotify:track:\($0)" })
        }
        let chart = charts.first { $0.country == country } ?? charts.first { $0.country == "ZZ" } ?? charts.first
        return ArtistRecord(
            artist: artist, popular: chart?.tracks ?? [],
            albums: firstAlbums(fields.all(5)), singles: firstAlbums(fields.all(6))
        )
    }
}
