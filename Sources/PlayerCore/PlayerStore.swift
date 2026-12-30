import Foundation
import Observation
import SoloistKit

@MainActor
@Observable
public final class PlayerStore {
    public private(set) var state = PlayerState()
    private var session: SoloistSession?
    private var pump: Task<Void, Never>?
    public var onEvent: ((SessionEvent) -> Void)?

    public init() {}

    public func start(configuration: SoloistConfiguration) {
        stop()
        let session = SoloistSession(configuration: configuration)
        self.session = session
        pump = Task { [weak self] in
            for await event in await session.start() {
                self?.state.apply(event)
                self?.onEvent?(event)
            }
        }
    }

    public func stop() {
        pump?.cancel()
        pump = nil
        if let session { Task { await session.stop() } }
        session = nil
        state.apply(.status(.stopped))
    }

    public func stopAndWait() async {
        pump?.cancel()
        pump = nil
        await session?.stop()
        session = nil
        state.apply(.status(.stopped))
    }

    public func send(_ commands: SoloistCommand...) {
        send(commands)
    }

    public func send(_ commands: [SoloistCommand]) {
        guard let session else { return }
        Task { [weak self] in
            do {
                try await session.send(commands)
            } catch {
                self?.state.lastError = error.localizedDescription
            }
        }
    }

    public func togglePlayPause() { send(state.isPlaying ? .pause : .play()) }
    public func play(uri: String) { send(.play(uri: uri)) }
    public func next() { send(.skipNext) }
    public func previous() { send(.skipPrev) }
    public func seek(toMs position: Double) { send(.seek(positionMs: Int(position))) }
    public func setVolume(_ volume: Double) { send(.setVolume(Int(volume.rounded()))) }
    public func toggleShuffle() { send(.setShuffle(!state.options.shuffle)) }
    public func addToQueue(uri: String) { send(.addToQueue(uri: uri)) }
    public func activate() { send(.activate) }

    public func cycleRepeat() {
        let next: RepeatMode = switch state.options.repeatMode {
        case .off: .context
        case .context: .track
        case .track: .off
        }
        send(SoloistCommand.setRepeat(next))
    }
}
