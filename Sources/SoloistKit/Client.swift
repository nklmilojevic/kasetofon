import Foundation

public final class SoloistClient: Sendable {
    private let task: URLSessionWebSocketTask

    public init(url: URL) {
        task = URLSession.shared.webSocketTask(with: url)
        task.maximumMessageSize = 16 * 1024 * 1024
        task.resume()
    }

    public func send(_ command: SoloistCommand) async throws {
        try await task.send(.string(command.json))
    }

    public func events() -> AsyncThrowingStream<SoloistEvent, Error> {
        AsyncThrowingStream { continuation in
            let reader = Task { [task] in
                do {
                    while !Task.isCancelled {
                        let text: String
                        switch try await task.receive() {
                        case .string(let string): text = string
                        case .data(let data): text = String(decoding: data, as: UTF8.self)
                        @unknown default: continue
                        }
                        if let event = try? SoloistEvent(json: text) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }

    public func close() {
        task.cancel(with: .goingAway, reason: nil)
    }
}
