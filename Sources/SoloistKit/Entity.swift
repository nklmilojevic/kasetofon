import Foundation

protocol UnknownFallback: RawRepresentable, Decodable where RawValue == String {
    static var fallback: Self { get }
}

extension UnknownFallback {
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? Self.fallback
    }
}

public enum EntityType: String, Sendable, UnknownFallback {
    case track, episode, artist, album, playlist, show, ad, unknown
    static let fallback = EntityType.unknown
}

public struct Cover: Decodable, Sendable, Equatable {
    public enum Size: String, Sendable, UnknownFallback, Comparable {
        case small, `default`, large, xlarge
        static let fallback = Size.default

        private var rank: Int {
            switch self {
            case .small: 0
            case .default: 1
            case .large: 2
            case .xlarge: 3
            }
        }

        public static func < (lhs: Size, rhs: Size) -> Bool { lhs.rank < rhs.rank }
    }

    public var url: URL
    public var size: Size
}

public struct Entity: Decodable, Sendable, Equatable {
    public var uri: String
    public var type: EntityType
    public var name: String?
    public var covers: [Cover]
    public var creators: [Entity]
    public var durationMs: Double?
    public var contentRatings: [String]
    private var parentStorage: [Entity]

    public var parent: Entity? { parentStorage.first }
    public var isExplicit: Bool { contentRatings.contains("explicit") }
    public var creatorNames: String { creators.compactMap(\.name).joined(separator: ", ") }

    public func cover(atLeast size: Cover.Size) -> URL? {
        let sorted = covers.sorted { $0.size < $1.size }
        return (sorted.first { $0.size >= size } ?? sorted.last)?.url
    }

    public init(
        uri: String,
        type: EntityType,
        name: String? = nil,
        covers: [Cover] = [],
        parent: Entity? = nil,
        creators: [Entity] = [],
        durationMs: Double? = nil,
        contentRatings: [String] = []
    ) {
        self.uri = uri
        self.type = type
        self.name = name
        self.covers = covers
        self.parentStorage = parent.map { [$0] } ?? []
        self.creators = creators
        self.durationMs = durationMs
        self.contentRatings = contentRatings
    }

    private enum Keys: String, CodingKey { case uri, entity_type, decorations }
    private enum DecorationKeys: String, CodingKey { case identity, visual_identity, parent, creators, playback }

    private struct Identity: Decodable { var name: String? }
    private struct VisualIdentity: Decodable { var cover: [Cover]? }
    private struct Playback: Decodable {
        var duration_ms: Double?
        var content_ratings: [String]?
    }

    private struct Wrapped: Decodable {
        var entity: Entity
        private enum Keys: String, CodingKey { case entity }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            entity = container.contains(.entity)
                ? try container.decode(Entity.self, forKey: .entity)
                : try Entity(from: decoder)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        uri = try container.decodeIfPresent(String.self, forKey: .uri) ?? ""
        type = try container.decodeIfPresent(EntityType.self, forKey: .entity_type) ?? .unknown
        name = nil
        covers = []
        creators = []
        durationMs = nil
        contentRatings = []
        parentStorage = []
        guard container.contains(.decorations) else { return }

        let decorations = try container.nestedContainer(keyedBy: DecorationKeys.self, forKey: .decorations)
        name = try decorations.decodeIfPresent(Identity.self, forKey: .identity)?.name
        covers = try decorations.decodeIfPresent(VisualIdentity.self, forKey: .visual_identity)?.cover ?? []
        if let parent = try decorations.decodeIfPresent(Wrapped.self, forKey: .parent) {
            parentStorage = [parent.entity]
        }
        creators = try decorations.decodeIfPresent([Wrapped].self, forKey: .creators)?.map(\.entity) ?? []
        let playback = try decorations.decodeIfPresent(Playback.self, forKey: .playback)
        durationMs = playback?.duration_ms
        contentRatings = playback?.content_ratings ?? []
    }
}
