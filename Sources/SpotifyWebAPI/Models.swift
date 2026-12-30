import Foundation

public struct SpotifyImage: Decodable, Sendable, Equatable {
    public var url: URL
    public var width: Int?
    public var height: Int?

    public init(url: URL, width: Int? = nil, height: Int? = nil) {
        self.url = url
        self.width = width
        self.height = height
    }
}

extension [SpotifyImage] {
    public func url(atLeast side: Int) -> URL? {
        let sorted = sorted { ($0.width ?? 0) < ($1.width ?? 0) }
        return (sorted.first { ($0.width ?? 0) >= side } ?? sorted.last)?.url
    }
}

public struct Paging<Item: Decodable & Sendable>: Decodable, Sendable {
    public var items: [Item]
    public var total: Int?
    public var next: URL?

    private enum Keys: String, CodingKey { case items, total, next }

    public init(items: [Item] = [], total: Int? = nil, next: URL? = nil) {
        self.items = items
        self.total = total
        self.next = next
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        items = try container.decodeIfPresent([Lossy<Item>].self, forKey: .items)?.compactMap(\.value) ?? []
        total = try container.decodeIfPresent(Int.self, forKey: .total)
        next = try? container.decodeIfPresent(URL.self, forKey: .next)
    }
}

struct Lossy<Value: Decodable & Sendable>: Decodable, Sendable {
    var value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

public struct ArtistRef: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var uri: String
    public var images: [SpotifyImage]?

    public init(id: String, name: String, uri: String, images: [SpotifyImage]? = nil) {
        self.id = id
        self.name = name
        self.uri = uri
        self.images = images
    }
}

public struct AlbumRef: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var uri: String
    public var images: [SpotifyImage]?
    public var artists: [ArtistRef]?
    public var album_type: String?
    public var release_date: String?
    public var total_tracks: Int?

    public init(
        id: String, name: String, uri: String, images: [SpotifyImage]? = nil, artists: [ArtistRef]? = nil,
        album_type: String? = nil, release_date: String? = nil, total_tracks: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.uri = uri
        self.images = images
        self.artists = artists
        self.album_type = album_type
        self.release_date = release_date
        self.total_tracks = total_tracks
    }

    public var year: String? { release_date.map { String($0.prefix(4)) } }
    public var artistNames: String { (artists ?? []).map(\.name).joined(separator: ", ") }
}

public struct Track: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var uri: String
    public var duration_ms: Int
    public var explicit: Bool?
    public var artists: [ArtistRef]
    public var album: AlbumRef?
    public var track_number: Int?
    public var is_local: Bool?

    public init(
        id: String, name: String, uri: String, duration_ms: Int, explicit: Bool? = nil, artists: [ArtistRef] = [],
        album: AlbumRef? = nil, track_number: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.uri = uri
        self.duration_ms = duration_ms
        self.explicit = explicit
        self.artists = artists
        self.album = album
        self.track_number = track_number
    }

    public var artistNames: String { artists.map(\.name).joined(separator: ", ") }
}

public struct Playlist: Decodable, Sendable, Equatable, Identifiable {
    public struct Owner: Decodable, Sendable, Equatable {
        public var id: String
        public var display_name: String?

        public init(id: String, display_name: String? = nil) {
            self.id = id
            self.display_name = display_name
        }
    }

    public var id: String
    public var name: String
    public var uri: String
    public var images: [SpotifyImage]?
    public var owner: Owner?
    public var description: String?
    public var trackCount: Int?
    public var folderPath: [String]?

    private enum Keys: String, CodingKey { case id, name, uri, images, owner, description, items, tracks }
    private struct Count: Decodable { var total: Int? }

    public init(
        id: String, name: String, uri: String, images: [SpotifyImage]? = nil, owner: Owner? = nil,
        description: String? = nil, trackCount: Int? = nil, folderPath: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.uri = uri
        self.images = images
        self.owner = owner
        self.description = description
        self.trackCount = trackCount
        self.folderPath = folderPath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        uri = try container.decode(String.self, forKey: .uri)
        images = try? container.decodeIfPresent([SpotifyImage].self, forKey: .images)
        owner = try? container.decodeIfPresent(Owner.self, forKey: .owner)
        description = try? container.decodeIfPresent(String.self, forKey: .description)
        let items = try? container.decodeIfPresent(Count.self, forKey: .items)
        let tracks = try? container.decodeIfPresent(Count.self, forKey: .tracks)
        trackCount = items?.total ?? tracks?.total
        folderPath = nil
    }
}

public struct PlaylistItem: Decodable, Sendable, Equatable {
    public var track: Track

    private enum Keys: String, CodingKey { case item, track }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        if let item = try? container.decodeIfPresent(Track.self, forKey: .item) {
            track = item
        } else {
            track = try container.decode(Track.self, forKey: .track)
        }
    }
}

public struct SavedTrack: Decodable, Sendable, Equatable {
    public var track: Track
}

public struct SavedAlbum: Decodable, Sendable, Equatable {
    public var album: AlbumRef
}

public struct SearchResults: Decodable, Sendable {
    public var tracks: Paging<Track>?
    public var albums: Paging<AlbumRef>?
    public var artists: Paging<ArtistRef>?
    public var playlists: Paging<Playlist>?

    public init(tracks: [Track] = [], albums: [AlbumRef] = [], artists: [ArtistRef] = [], playlists: [Playlist] = []) {
        self.tracks = Paging(items: tracks)
        self.albums = Paging(items: albums)
        self.artists = Paging(items: artists)
        self.playlists = Paging(items: playlists)
    }
}

public struct ConnectDevice: Decodable, Sendable, Equatable, Identifiable {
    public var id: String?
    public var name: String
    public var type: String
    public var is_active: Bool
    public var is_restricted: Bool
    public var volume_percent: Int?
    public var supports_volume: Bool?

    public init(id: String?, name: String, type: String, is_active: Bool, is_restricted: Bool) {
        self.id = id
        self.name = name
        self.type = type
        self.is_active = is_active
        self.is_restricted = is_restricted
    }

    public var symbolName: String {
        switch type.lowercased() {
        case "computer": "laptopcomputer"
        case "smartphone": "iphone"
        case "tablet": "ipad"
        case "tv": "tv"
        case "avr", "stb", "audiodongle": "hifireceiver"
        case "castaudio", "castvideo": "airplayaudio"
        case "automobile": "car"
        default: "hifispeaker"
        }
    }
}

public struct RemotePlayback: Decodable, Sendable, Equatable {
    public var device: ConnectDevice?
    public var is_playing: Bool
    public var progress_ms: Int?
    public var item: Track?
    public var shuffle_state: Bool?
    public var repeat_state: String?
}

public struct UserProfile: Decodable, Sendable, Equatable {
    public var id: String
    public var display_name: String?
    public var images: [SpotifyImage]?

    public init(id: String, display_name: String? = nil, images: [SpotifyImage]? = nil) {
        self.id = id
        self.display_name = display_name
        self.images = images
    }
}

struct DevicesResponse: Decodable { var devices: [ConnectDevice] }
struct TracksResponse: Decodable { var tracks: [Lossy<Track>] }
struct FollowedArtistsResponse: Decodable { var artists: Paging<ArtistRef> }
