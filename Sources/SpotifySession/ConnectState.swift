import Compression
import Foundation

public struct SessionDevice: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var kind: Int
    public var volumePercent: Int

    public init(id: String, name: String, kind: Int, volumePercent: Int) {
        self.id = id
        self.name = name
        self.kind = kind
        self.volumePercent = volumePercent
    }

    public var symbolName: String {
        switch kind {
        case 1: "laptopcomputer"
        case 2: "ipad"
        case 3: "iphone"
        case 5: "tv"
        case 6: "hifireceiver"
        case 10, 11: "airplayaudio"
        case 12: "car"
        case 13: "applewatch"
        default: "hifispeaker"
        }
    }
}

public struct ClusterPlayback: Sendable, Equatable {
    public var trackURI = ""
    public var contextURI = ""
    public var isPlaying = false
    public var positionMs = 0.0
    public var timestampMs = 0.0
    public var durationMs = 0.0
    public var shuffle = false
    public var repeatContext = false
    public var repeatTrack = false
    public var nextURIs: [String] = []

    public func positionMs(atEpochMs now: Double) -> Double {
        let live = isPlaying ? positionMs + max(0, now - timestampMs) : positionMs
        return durationMs > 0 ? min(live, durationMs) : live
    }
}

public struct Cluster: Sendable, Equatable {
    public var activeDeviceID = ""
    public var devices: [SessionDevice] = []
    public var playback: ClusterPlayback?

    public init() {}

    public var activeDevice: SessionDevice? { devices.first { $0.id == activeDeviceID } }

    public init(data: Data) throws {
        for field in try ProtoReader.fields(data) {
            switch field.number {
            case 2:
                activeDeviceID = field.string
            case 3:
                playback = Self.playback(field.fields)
            case 4:
                let entry = field.fields
                let info = entry.first(2)?.fields ?? []
                guard let id = entry.first(1)?.string, let name = info.first(3)?.string, !name.isEmpty else { continue }
                devices.append(SessionDevice(
                    id: id, name: name, kind: Int(info.first(7)?.value ?? 0),
                    volumePercent: Int(((info.first(2)?.value ?? 0) * 100 + 32767) / 65535)
                ))
            default:
                break
            }
        }
    }

    private static func playback(_ fields: [ProtoField]) -> ClusterPlayback? {
        var playback = ClusterPlayback()
        var paused = false
        for field in fields {
            switch field.number {
            case 1: playback.timestampMs = Double(field.value)
            case 2: playback.contextURI = field.string
            case 7: playback.trackURI = field.fields.first(1)?.string ?? ""
            case 10: playback.positionMs = Double(field.value)
            case 11: playback.durationMs = Double(field.value)
            case 12: playback.isPlaying = field.value != 0
            case 13: paused = field.value != 0
            case 20:
                if let uri = field.fields.first(1)?.string, !uri.isEmpty { playback.nextURIs.append(uri) }
            case 16:
                let options = field.fields
                playback.shuffle = options.first(1)?.value == 1
                playback.repeatContext = options.first(2)?.value == 1
                playback.repeatTrack = options.first(3)?.value == 1
            default: break
            }
        }
        if paused { playback.isPlaying = false }
        return playback.trackURI.isEmpty ? nil : playback
    }
}

public enum SessionCommand: Sendable, Equatable {
    case pause, resume, next, previous
    case seek(ms: Int)
    case shuffle(Bool)
    case repeatMode(context: Bool, track: Bool)
    case queue(uri: String)
    case play(contextURI: String?, uris: [String], trackURI: String?)

    var fields: [String: Any] {
        switch self {
        case .pause: ["endpoint": "pause"]
        case .resume: ["endpoint": "resume"]
        case .next: ["endpoint": "skip_next"]
        case .previous: ["endpoint": "skip_prev"]
        case .seek(let ms): ["endpoint": "seek_to", "value": ms, "position": ms]
        case .shuffle(let on): ["endpoint": "set_shuffling_context", "value": on]
        case .repeatMode(let context, let track): ["endpoint": "set_options", "repeating_context": context, "repeating_track": track]
        case .queue(let uri): ["endpoint": "add_to_queue", "track": ["uri": uri]]
        case .play(let contextURI, let uris, let trackURI):
            [
                "endpoint": "play",
                "context": contextURI.map { ["uri": $0, "url": "context://\($0)", "metadata": [String: String]()] as [String: Any] }
                    ?? ["pages": [["tracks": uris.map { ["uri": $0] }]], "metadata": [String: String]()],
                "play_origin": ["feature_identifier": "kasetofon"],
                "options": [
                    "license": "on-demand", "skip_to": trackURI.map { ["track_uri": $0] } ?? [String: String](),
                    "player_options_override": [String: String](),
                ] as [String: Any],
            ]
        }
    }
}

enum ConnectState {
    static let clientID = "65b708073fc0480ea92a077233ca87bd"

    static func observerState(deviceID: String, sessionID: String, messageID: UInt64, nowMs: UInt64) -> Data {
        var writer = ProtoWriter()
        writer.message(2) { device in
            device.message(1) { info in
                info.string(3, "Kasetofon")
                info.message(4) { can in
                    can.bool(5, true)
                    can.bool(7, true)
                    can.int(8, 64)
                    can.bool(10, true)
                    can.bool(12, true)
                    can.bool(15, true)
                    can.bool(22, true)
                    can.bool(23, true)
                    can.int(30, 4)
                }
                info.string(6, "0.8.0")
                info.int(7, 1)
                info.string(9, "3.2.6")
                info.string(10, deviceID)
                info.string(13, clientID)
            }
            device.message(2) { player in
                player.message(5) { _ in }
                player.double(9, 1.0)
                player.bool(15, true)
                player.message(16) { _ in }
                player.message(18) { _ in }
                player.string(23, sessionID)
            }
        }
        writer.int(3, 2)
        writer.int(5, 3)
        writer.uint(6, messageID)
        writer.uint(12, nowMs)
        return writer.data
    }

    static func commandBody(_ command: SessionCommand, deviceID: String, commandID: String, nowMs: UInt64) -> Data {
        var fields = command.fields
        fields["logging_params"] = [
            "command_id": commandID, "device_identifier": deviceID, "command_initiated_time": nowMs,
            "interaction_ids": [String](), "page_instance_ids": [String](),
        ] as [String: Any]
        return (try? JSONSerialization.data(withJSONObject: ["command": fields], options: [.sortedKeys])) ?? Data()
    }
}

public enum DealerMessage: Equatable, Sendable {
    case connection(id: String)
    case cluster(Cluster)
    case request(key: String)
    case other

    public init(json text: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            self = .other
            return
        }
        let headers = object["headers"] as? [String: Any] ?? [:]
        if object["type"] as? String == "request", let key = object["key"] as? String {
            self = .request(key: key)
            return
        }
        let uri = object["uri"] as? String ?? ""
        if uri.hasPrefix("hm://pusher/v1/connections/"), let id = headers["Spotify-Connection-Id"] as? String {
            self = .connection(id: id)
        } else if uri.hasPrefix("hm://connect-state/v1/cluster"),
                  let payload = (object["payloads"] as? [Any])?.first as? String,
                  var data = Data(base64Encoded: payload) {
            if headers["Transfer-Encoding"] as? String == "gzip" { data = Gzip.inflate(data) ?? Data() }
            let update = (try? ProtoReader.fields(data)) ?? []
            self = (update.first(1).flatMap { try? Cluster(data: $0.bytes) }).map(DealerMessage.cluster) ?? .other
        } else {
            self = .other
        }
    }
}

public enum Gzip {
    public static func inflate(_ data: Data, limit: Int = 16_000_000) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var offset = 10
        if flags & 0x04 != 0 {
            guard offset + 2 <= bytes.count else { return nil }
            offset += 2 + Int(bytes[offset]) + Int(bytes[offset + 1]) << 8
        }
        for bit in [UInt8(0x08), 0x10] where flags & bit != 0 {
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { offset += 2 }
        guard offset < bytes.count - 8 else { return nil }
        let size = bytes.suffix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard size > 0, size <= limit else { return size == 0 ? Data() : nil }
        var output = [UInt8](repeating: 0, count: size)
        let written = bytes[offset..<bytes.count - 8].withUnsafeBufferPointer { source in
            compression_decode_buffer(&output, size, source.baseAddress!, source.count, nil, COMPRESSION_ZLIB)
        }
        return written == size ? Data(output) : nil
    }
}
