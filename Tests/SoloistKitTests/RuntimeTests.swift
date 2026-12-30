import Foundation
import Network
import Testing
@testable import SoloistKit

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "kasetofon-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func fakeSoloist(in directory: URL, body: String) throws -> URL {
    let url = directory.appending(path: "soloist")
    let script = """
    #!/bin/sh
    while [ $# -gt 0 ]; do case "$1" in --data-dir) D="$2"; shift;; esac; shift; done
    \(body)
    """
    try script.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

@Suite struct BuildParsing {
    @Test func parsesVersionLine() throws {
        let build = try #require(SoloistBuild(
            versionOutput: "soloist 2.1.1.16 build 1798221707 (20261225) (gf827bc67b2) (macos/aarch64)\n"
        ))
        #expect(build.version == "2.1.1.16")
        #expect(build.builtAt == Date(timeIntervalSince1970: 1_798_221_707))
        #expect(build.expiresAt.timeIntervalSince(build.builtAt) == 90 * 86400)
        #expect(build.daysRemaining(now: build.builtAt.addingTimeInterval(86400 * 80.5)) == 9)
        #expect(build.daysRemaining(now: build.expiresAt.addingTimeInterval(10)) < 0)
    }

    @Test func rejectsGarbage() {
        #expect(SoloistBuild(versionOutput: "command not found") == nil)
    }
}

@Suite struct Signature {
    @Test func rejectsBinaryNotSignedBySpotify() {
        #expect(throws: SoloistError.self) {
            try SoloistSignature.verify(executable: URL(filePath: "/bin/ls"))
        }
    }
}

@Suite struct Configuration {
    @Test func argumentsCoverAudioOptions() {
        var configuration = SoloistConfiguration(
            executable: URL(filePath: "/x/soloist"), deviceName: "Mac",
            dataDirectory: URL(filePath: "/d"), cacheDirectory: URL(filePath: "/c")
        )
        configuration.audioDeviceUID = "BuiltInSpeakerDevice"
        configuration.exclusive = true
        configuration.normalization = .off
        configuration.cacheSizeMB = 50
        #expect(configuration.arguments == [
            "--device-name", "Mac", "--data-dir", "/d", "--cache-dir", "/c", "--ws", "127.0.0.1:0",
            "--volume-normalization", "off", "--integrator-name", "kasetofon",
            "--audio-device", "BuiltInSpeakerDevice", "--exclusive", "--cache-size", "100",
        ])
    }
}

@Suite struct Daemon {
    func configuration(body: String) throws -> SoloistConfiguration {
        let directory = try temporaryDirectory()
        return SoloistConfiguration(
            executable: try fakeSoloist(in: directory, body: body), deviceName: "Test",
            dataDirectory: directory.appending(path: "data"), cacheDirectory: directory.appending(path: "cache")
        )
    }

    @Test func startReturnsEndpointFromPortFile() async throws {
        let daemon = SoloistDaemon(configuration: try configuration(body: #"echo 45678 > "$D/ws.port"; exec sleep 30"#))
        let url = try await daemon.start()
        #expect(url.absoluteString == "ws://127.0.0.1:45678")
        await daemon.stop()
        #expect(await daemon.waitForExit() != 0)
    }

    @Test func expiredBuildIsReported() async throws {
        let daemon = SoloistDaemon(configuration: try configuration(body: "exit 10"))
        await #expect(throws: SoloistError.expired) { try await daemon.start() }
    }

    @Test func failedStartCarriesLogTail() async throws {
        let daemon = SoloistDaemon(configuration: try configuration(body: "echo 'no api key configured'; exit 1"))
        await #expect(throws: SoloistError.startFailed("no api key configured")) { try await daemon.start() }
    }

    @Test func missingAPIKeyIsDistinguished() async throws {
        let body = "echo 'Error: API key setup is incomplete. Run soloist setup-api-key'; exit 1"
        let daemon = SoloistDaemon(configuration: try configuration(body: body))
        await #expect(throws: SoloistError.apiKeyMissing) { try await daemon.start() }
    }

    @Test func sessionStopsWithoutRetryWhenKeyIsMissing() async throws {
        let body = "echo 'Error: API key setup is incomplete.'; exit 1"
        let session = SoloistSession(configuration: try configuration(body: body))
        var statuses: [SessionEvent] = []
        for await event in await session.start() { statuses.append(event) }
        #expect(statuses == [.status(.starting), .status(.needsAPIKey)])
    }

    @Test func apiKeyIsPipedOnStdin() async throws {
        let directory = try temporaryDirectory()
        let executable = try fakeSoloist(in: directory, body: #"read KEY; printf %s "$KEY" > "$D/key""#)
        let data = directory.appending(path: "data")
        try await SoloistDaemon.saveAPIKey("  secret-key\n", executable: executable, dataDirectory: data)
        #expect(try String(contentsOf: data.appending(path: "key"), encoding: .utf8) == "secret-key")
    }

    @Test func subprocessDrainsLargeOutputWithoutDeadlocking() async throws {
        let result = try await runSubprocess(URL(filePath: "/bin/sh"), ["-c", "dd if=/dev/zero bs=1024 count=160 2>/dev/null | tr '\\0' 'a'"])
        #expect(result.status == 0)
        #expect(result.output.count == 160 * 1024)
    }

    @Test func startIgnoresInvalidPortValuesUntilValid() async throws {
        let body = #"echo 99999 > "$D/ws.port"; sleep 0.15; echo 45679 > "$D/ws.port"; exec sleep 30"#
        let daemon = SoloistDaemon(configuration: try configuration(body: body))
        let url = try await daemon.start()
        #expect(url.absoluteString == "ws://127.0.0.1:45679")
        _ = await daemon.stopAndWait()
    }

    @Test func stopAndWaitEscalatesToSIGKILLWhenSIGTERMIsIgnored() async throws {
        let body = #"trap '' TERM; echo 45680 > "$D/ws.port"; exec sleep 30"#
        let daemon = SoloistDaemon(configuration: try configuration(body: body))
        _ = try await daemon.start()
        let status = await daemon.stopAndWait(timeout: .milliseconds(200))
        #expect(status != 0)
    }
}

final class FakeSoloistServer: @unchecked Sendable {
    let listener: NWListener
    private let queue = DispatchQueue(label: "fake-soloist")
    private let onText: @Sendable (String) -> [String]
    private let greeting: [String]

    init(greeting: [String], onText: @escaping @Sendable (String) -> [String]) throws {
        self.greeting = greeting
        self.onText = onText
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        listener = try NWListener(using: parameters, on: .any)
    }

    func start() async -> URL {
        await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state {
                    continuation.resume(returning: URL(string: "ws://127.0.0.1:\(listener.port!.rawValue)")!)
                }
            }
            listener.newConnectionHandler = { [self] connection in
                connection.start(queue: queue)
                greeting.forEach { send($0, on: connection) }
                receive(on: connection)
            }
            listener.start(queue: queue)
        }
    }

    private func send(_ text: String, on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(content: Data(text.utf8), contentContext: context, completion: .idempotent)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [self] data, _, _, error in
            guard error == nil, let data else { return }
            onText(String(decoding: data, as: UTF8.self)).forEach { send($0, on: connection) }
            receive(on: connection)
        }
    }
}

@Suite struct Client {
    @Test func receivesGreetingAndCommandResult() async throws {
        let server = try FakeSoloistServer(
            greeting: [#"{"type":"auth_state","logged_in":true,"is_active":false,"device_name":"Mac"}"#, "garbage"]
        ) { text in
            text.contains(#""command":"pause""#) ? [#"{"type":"command_result","command":"pause"}"#] : []
        }
        let client = SoloistClient(url: await server.start())
        defer { client.close(); server.listener.cancel() }

        var events = client.events().makeAsyncIterator()
        #expect(try await events.next() == .authState(AuthState(loggedIn: true, isActive: false, deviceName: "Mac")))
        try await client.send(.pause)
        #expect(try await events.next() == .commandResult(command: "pause"))
    }
}
