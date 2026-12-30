import Foundation

public enum SoloistCommand: Sendable, Equatable {
    case getAuthState
    case getState
    case getQueue(limit: Int = 0)
    case play(uri: String? = nil)
    case pause
    case skipNext
    case skipPrev
    case seek(positionMs: Int)
    case setVolume(Int)
    case setShuffle(Bool)
    case setRepeatContext(Bool)
    case setRepeatTrack(Bool)
    case addToQueue(uri: String)
    case activate
    case deactivate

    public static func setRepeat(_ mode: RepeatMode) -> [SoloistCommand] {
        switch mode {
        case .off: [.setRepeatTrack(false), .setRepeatContext(false)]
        case .context: [.setRepeatTrack(false), .setRepeatContext(true)]
        case .track: [.setRepeatContext(false), .setRepeatTrack(true)]
        }
    }

    public var name: String {
        switch self {
        case .getAuthState: "get_auth_state"
        case .getState: "get_state"
        case .getQueue: "get_queue"
        case .play: "play"
        case .pause: "pause"
        case .skipNext: "skip_next"
        case .skipPrev: "skip_prev"
        case .seek: "seek"
        case .setVolume: "set_volume"
        case .setShuffle: "set_shuffle"
        case .setRepeatContext: "set_repeat_context"
        case .setRepeatTrack: "set_repeat_track"
        case .addToQueue: "add_to_queue"
        case .activate: "activate"
        case .deactivate: "deactivate"
        }
    }

    private var fields: [String: Any] {
        switch self {
        case .getQueue(let limit): limit > 0 ? ["limit": limit] : [:]
        case .play(let uri): uri.map { ["uri": $0] } ?? [:]
        case .seek(let positionMs): ["position_ms": max(0, positionMs)]
        case .setVolume(let volume): ["volume": min(100, max(0, volume))]
        case .setShuffle(let enabled), .setRepeatContext(let enabled), .setRepeatTrack(let enabled):
            ["enabled": enabled]
        case .addToQueue(let uri): ["uri": uri]
        default: [:]
        }
    }

    public var json: String {
        var object = fields
        object["type"] = "command"
        object["command"] = name
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}
