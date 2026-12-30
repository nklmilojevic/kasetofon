import Foundation

public enum PlaybackStatus: String, Sendable, UnknownFallback {
    case idle, playing, paused, buffering
    static let fallback = PlaybackStatus.idle
}

public enum RepeatMode: String, Sendable, UnknownFallback {
    case off, context, track
    static let fallback = RepeatMode.off
}

public struct AudioQuality: Decodable, Sendable, Equatable {
    public enum Tier: String, Sendable, UnknownFallback {
        case low, normal, high, veryHigh = "very_high", lossless, unknown
        static let fallback = Tier.unknown
    }

    public var tier: Tier
    public var sourceBitDepth: Int?

    public init(tier: Tier, sourceBitDepth: Int? = nil) {
        self.tier = tier
        self.sourceBitDepth = sourceBitDepth
    }

    private enum Keys: String, CodingKey { case tier, source_bit_depth }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        tier = try container.decodeIfPresent(Tier.self, forKey: .tier) ?? .unknown
        sourceBitDepth = try container.decodeIfPresent(Int.self, forKey: .source_bit_depth)
    }
}

public struct PlaybackPosition: Decodable, Sendable, Equatable {
    public var positionMs: Double
    public var timestampMs: Double
    public var speed: Double

    public init(positionMs: Double, timestampMs: Double, speed: Double) {
        self.positionMs = positionMs
        self.timestampMs = timestampMs
        self.speed = speed
    }

    public func positionMs(atEpochMs now: Double) -> Double {
        max(0, positionMs + (now - timestampMs) * speed)
    }

    private enum Keys: String, CodingKey { case position_ms, timestamp_ms, speed }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        positionMs = try container.decodeIfPresent(Double.self, forKey: .position_ms) ?? 0
        timestampMs = try container.decodeIfPresent(Double.self, forKey: .timestamp_ms) ?? 0
        speed = try container.decodeIfPresent(Double.self, forKey: .speed) ?? 0
    }
}

public struct PlaybackOptions: Decodable, Sendable, Equatable {
    public var shuffle: Bool
    public var repeatMode: RepeatMode

    public init(shuffle: Bool = false, repeatMode: RepeatMode = .off) {
        self.shuffle = shuffle
        self.repeatMode = repeatMode
    }

    private enum Keys: String, CodingKey { case shuffle, `repeat` }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        shuffle = try container.decodeIfPresent(Bool.self, forKey: .shuffle) ?? false
        repeatMode = try container.decodeIfPresent(RepeatMode.self, forKey: .repeat) ?? .off
    }
}

public struct AuthState: Decodable, Sendable, Equatable {
    public var loggedIn: Bool
    public var isActive: Bool
    public var deviceName: String

    public init(loggedIn: Bool, isActive: Bool, deviceName: String) {
        self.loggedIn = loggedIn
        self.isActive = isActive
        self.deviceName = deviceName
    }

    private enum Keys: String, CodingKey { case logged_in, is_active, device_name }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        loggedIn = try container.decodeIfPresent(Bool.self, forKey: .logged_in) ?? false
        isActive = try container.decodeIfPresent(Bool.self, forKey: .is_active) ?? false
        deviceName = try container.decodeIfPresent(String.self, forKey: .device_name) ?? ""
    }
}

public struct PlaybackState: Decodable, Sendable, Equatable {
    public var status: PlaybackStatus
    public var audioQuality: AudioQuality
    public var item: Entity?
    public var context: Entity?
    public var position: PlaybackPosition
    public var volume: Double
    public var isActive: Bool
    public var options: PlaybackOptions
    public var availableActions: Set<String>

    private enum Keys: String, CodingKey {
        case status, audio_quality, item, context, position, volume, is_active, options, available_actions
    }

    private struct Ignored: Decodable {
        init(from decoder: Decoder) throws {}
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        status = try container.decodeIfPresent(PlaybackStatus.self, forKey: .status) ?? .idle
        audioQuality = try container.decodeIfPresent(AudioQuality.self, forKey: .audio_quality)
            ?? AudioQuality(tier: .unknown)
        item = try container.decodeIfPresent(Entity.self, forKey: .item).flatMap { $0.uri.isEmpty ? nil : $0 }
        context = try container.decodeIfPresent(Entity.self, forKey: .context).flatMap { $0.uri.isEmpty ? nil : $0 }
        position = try container.decodeIfPresent(PlaybackPosition.self, forKey: .position)
            ?? PlaybackPosition(positionMs: 0, timestampMs: 0, speed: 0)
        volume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 0
        isActive = try container.decodeIfPresent(Bool.self, forKey: .is_active) ?? false
        options = try container.decodeIfPresent(PlaybackOptions.self, forKey: .options) ?? PlaybackOptions()
        let actions = try container.decodeIfPresent([String: Ignored].self, forKey: .available_actions) ?? [:]
        availableActions = Set(actions.keys)
    }
}

public struct QueueEntry: Decodable, Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable, UnknownFallback {
        case context, queue, autoplay
        static let fallback = Source.context
    }

    public var uid: String
    public var source: Source
    public var item: Entity
    public var id: String { uid }

    public init(uid: String, source: Source, item: Entity) {
        self.uid = uid
        self.source = source
        self.item = item
    }
}

public struct PlaybackQueue: Decodable, Sendable, Equatable {
    public var previous: [QueueEntry]
    public var upcoming: [QueueEntry]

    public init(previous: [QueueEntry] = [], upcoming: [QueueEntry] = []) {
        self.previous = previous
        self.upcoming = upcoming
    }

    private enum Keys: String, CodingKey { case previous, upcoming }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        previous = try container.decodeIfPresent([QueueEntry].self, forKey: .previous) ?? []
        upcoming = try container.decodeIfPresent([QueueEntry].self, forKey: .upcoming) ?? []
    }
}

public enum SoloistEvent: Sendable, Equatable {
    case authState(AuthState)
    case playbackState(PlaybackState)
    case positionSync(PlaybackPosition)
    case queueChanged(PlaybackQueue)
    case trackChanged(Entity?)
    case playbackChanged(PlaybackStatus)
    case volumeChanged(Double)
    case deviceChanged(isActive: Bool, deviceName: String)
    case contextChanged(Entity?)
    case optionsChanged(PlaybackOptions)
    case commandResult(command: String)
    case error(message: String)
    case unknown(type: String)

    public init(json: String) throws {
        self = try JSONDecoder().decode(Frame.self, from: Data(json.utf8)).event
    }

    private struct Frame: Decodable {
        var event: SoloistEvent

        private enum Keys: String, CodingKey {
            case type, position, item, status, volume, is_active, device_name, context, options, command, message
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            let type = try container.decode(String.self, forKey: .type)
            func entity(_ key: Keys) throws -> Entity? {
                try container.decodeIfPresent(Entity.self, forKey: key).flatMap { $0.uri.isEmpty ? nil : $0 }
            }
            switch type {
            case "auth_state":
                event = .authState(try AuthState(from: decoder))
            case "playback_state":
                event = .playbackState(try PlaybackState(from: decoder))
            case "position_sync":
                event = .positionSync(try container.decode(PlaybackPosition.self, forKey: .position))
            case "queue_changed":
                event = .queueChanged(try PlaybackQueue(from: decoder))
            case "track_changed":
                event = .trackChanged(try entity(.item))
            case "playback_changed":
                event = .playbackChanged(try container.decode(PlaybackStatus.self, forKey: .status))
            case "volume_changed":
                event = .volumeChanged(try container.decode(Double.self, forKey: .volume))
            case "device_changed":
                event = .deviceChanged(
                    isActive: try container.decodeIfPresent(Bool.self, forKey: .is_active) ?? false,
                    deviceName: try container.decodeIfPresent(String.self, forKey: .device_name) ?? ""
                )
            case "context_changed":
                event = .contextChanged(try entity(.context))
            case "options_changed":
                event = .optionsChanged(try container.decode(PlaybackOptions.self, forKey: .options))
            case "command_result":
                event = .commandResult(command: try container.decodeIfPresent(String.self, forKey: .command) ?? "")
            case "error":
                event = .error(message: try container.decodeIfPresent(String.self, forKey: .message) ?? "")
            default:
                event = .unknown(type: type)
            }
        }
    }
}
