import Foundation
import SoloistKit

public struct PlayerState: Equatable, Sendable {
    public var session = SessionStatus.stopped
    public var auth: AuthState?
    public var status = PlaybackStatus.idle
    public var item: Entity?
    public var context: Entity?
    public var quality = AudioQuality(tier: .unknown)
    public var position = PlaybackPosition(positionMs: 0, timestampMs: 0, speed: 0)
    public var volume = 0.0
    public var isActive = false
    public var options = PlaybackOptions()
    public var availableActions: Set<String> = []
    public var queue = PlaybackQueue()
    public var lastError: String?

    public init() {}

    public var isPaired: Bool { auth?.loggedIn ?? false }
    public var isPlaying: Bool { status == .playing || status == .buffering }
    public var durationMs: Double { item?.durationMs ?? 0 }

    public func positionMs(at date: Date = Date()) -> Double {
        let live = position.positionMs(atEpochMs: date.timeIntervalSince1970 * 1000)
        return durationMs > 0 ? min(live, durationMs) : live
    }

    public var qualityLabel: String? {
        guard item != nil else { return nil }
        switch quality.tier {
        case .lossless: return quality.sourceBitDepth.map { "Lossless \($0)-bit" } ?? "Lossless"
        case .veryHigh: return "Very high"
        case .high: return "High"
        case .normal: return "Normal"
        case .low: return "Low"
        case .unknown: return nil
        }
    }

    public mutating func apply(_ event: SessionEvent) {
        switch event {
        case .status(let status):
            session = status
            if status != .running {
                self.status = .idle
                position.speed = 0
                auth = nil
            }
        case .soloist(let event):
            apply(event)
        }
    }

    private mutating func apply(_ event: SoloistEvent) {
        switch event {
        case .authState(let auth):
            self.auth = auth
            isActive = auth.isActive
            if !auth.loggedIn {
                item = nil
                context = nil
                status = .idle
                queue = PlaybackQueue()
            }
        case .playbackState(let state):
            status = state.status
            item = state.item
            context = state.context
            quality = state.audioQuality
            position = state.position
            volume = state.volume
            isActive = state.isActive
            options = state.options
            availableActions = state.availableActions
        case .positionSync(let position):
            self.position = position
        case .queueChanged(let queue):
            self.queue = queue
        case .trackChanged(let item):
            if item?.uri != self.item?.uri { quality = AudioQuality(tier: .unknown) }
            self.item = item
        case .playbackChanged(let status):
            self.status = status
        case .volumeChanged(let volume):
            self.volume = volume
        case .deviceChanged(let isActive, let deviceName):
            self.isActive = isActive
            auth?.isActive = isActive
            auth?.deviceName = deviceName
        case .contextChanged(let context):
            self.context = context
        case .optionsChanged(let options):
            self.options = options
        case .error(let message):
            lastError = message
        case .commandResult:
            lastError = nil
        case .unknown:
            break
        }
    }
}
