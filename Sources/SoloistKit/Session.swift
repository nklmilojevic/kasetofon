import Foundation

public enum SessionStatus: Sendable, Equatable {
    case stopped
    case starting
    case running
    case restarting(afterSeconds: Int)
    case expired
    case needsAPIKey
    case failed(String)
}

public enum SessionEvent: Sendable, Equatable {
    case status(SessionStatus)
    case soloist(SoloistEvent)
}

public actor SoloistSession {
    public static let restartDelays = [2, 10, 30]
    static let healthyRuntime: Duration = .seconds(60)

    private let configuration: SoloistConfiguration
    private var daemon: SoloistDaemon?
    private var client: SoloistClient?
    private var runner: Task<Void, Never>?

    public init(configuration: SoloistConfiguration) {
        self.configuration = configuration
    }

    public func send(_ command: SoloistCommand) async throws {
        guard let client else { throw SoloistError.notConnected }
        try await client.send(command)
    }

    public func send(_ commands: [SoloistCommand]) async throws {
        for command in commands { try await send(command) }
    }

    public func start() -> AsyncStream<SessionEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: SessionEvent.self)
        runner?.cancel()
        runner = Task { await run(continuation) }
        continuation.onTermination = { [weak self] _ in Task { await self?.stop() } }
        return stream
    }

    public func stop() async {
        let running = runner
        runner = nil
        running?.cancel()
        client?.close()
        client = nil
        if let daemon { _ = await daemon.stopAndWait() }
        daemon = nil
        await running?.value
    }

    private func run(_ output: AsyncStream<SessionEvent>.Continuation) async {
        var failures = 0
        while !Task.isCancelled {
            output.yield(.status(.starting))
            let started = ContinuousClock.now
            var failure = "Soloist stopped."
            let daemon = SoloistDaemon(configuration: configuration)
            self.daemon = daemon
            do {
                let url = try await daemon.start()
                let client = SoloistClient(url: url)
                self.client = client
                output.yield(.status(.running))
                try await client.send(.getQueue())
                for try await event in client.events() {
                    output.yield(.soloist(event))
                }
            } catch SoloistError.expired {
                output.yield(.status(.expired))
                break
            } catch SoloistError.apiKeyMissing {
                output.yield(.status(.needsAPIKey))
                break
            } catch is CancellationError {
                break
            } catch {
                failure = error.localizedDescription
            }
            client?.close()
            client = nil
            if Task.isCancelled {
                _ = await daemon.stopAndWait()
                break
            }

            if await daemon.stopAndWait() == SoloistDaemon.expiredExitCode {
                output.yield(.status(.expired))
                break
            }
            if ContinuousClock.now - started > Self.healthyRuntime { failures = 0 }
            guard failures < Self.restartDelays.count else {
                output.yield(.status(.failed(failure)))
                break
            }
            let delay = Self.restartDelays[failures]
            failures += 1
            output.yield(.status(.restarting(afterSeconds: delay)))
            try? await Task.sleep(for: .seconds(delay))
        }
        output.finish()
    }
}
