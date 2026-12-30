import Darwin
import Foundation

public struct SoloistConfiguration: Sendable, Equatable {
    public enum Normalization: String, Sendable, CaseIterable {
        case off, quiet, normal, loud, auto
    }

    public var executable: URL
    public var deviceName: String
    public var dataDirectory: URL
    public var cacheDirectory: URL
    public var integratorName: String? = "kasetofon"
    public var audioDeviceUID: String?
    public var exclusive = false
    public var normalization = Normalization.auto
    public var cacheSizeMB = 0
    public var initialVolume: Int?

    public init(executable: URL, deviceName: String, dataDirectory: URL, cacheDirectory: URL) {
        self.executable = executable
        self.deviceName = deviceName
        self.dataDirectory = dataDirectory
        self.cacheDirectory = cacheDirectory
    }

    public var arguments: [String] {
        var arguments = [
            "--device-name", deviceName,
            "--data-dir", dataDirectory.path,
            "--cache-dir", cacheDirectory.path,
            "--ws", "127.0.0.1:0",
            "--volume-normalization", normalization.rawValue,
        ]
        if let integratorName { arguments += ["--integrator-name", integratorName] }
        if let audioDeviceUID { arguments += ["--audio-device", audioDeviceUID] }
        if exclusive { arguments.append("--exclusive") }
        if let initialVolume { arguments += ["--initial-volume", String(min(100, max(0, initialVolume)))] }
        if cacheSizeMB > 0 { arguments += ["--cache-size", String(max(100, cacheSizeMB))] }
        return arguments
    }
}

public actor SoloistDaemon {
    public static let expiredExitCode: Int32 = 10

    public let configuration: SoloistConfiguration
    private var process: Process?
    private var exitContinuations: [CheckedContinuation<Int32, Never>] = []
    private var exitStatus: Int32?

    public init(configuration: SoloistConfiguration) {
        self.configuration = configuration
    }

    public var logFile: URL { configuration.dataDirectory.appending(path: "soloist-output.log") }
    private var portFile: URL { configuration.dataDirectory.appending(path: "ws.port") }
    private var pidFile: URL { configuration.dataDirectory.appending(path: "soloist.pid") }

    public static func saveAPIKey(_ key: String, executable: URL, dataDirectory: URL) async throws {
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let result = try await runSubprocess(
            executable, ["setup-api-key", "--data-dir", dataDirectory.path],
            stdin: key.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        )
        guard result.status == 0 else { throw SoloistError.apiKeyRejected(result.output) }
    }

    public func start(timeout: Duration = .seconds(20)) async throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: configuration.dataDirectory, withIntermediateDirectories: true)
        try files.createDirectory(at: configuration.cacheDirectory, withIntermediateDirectories: true)
        await terminateStaleProcess()
        try? files.removeItem(at: portFile)

        let previousLog = logFile.deletingPathExtension().appendingPathExtension("previous.log")
        try? files.removeItem(at: previousLog)
        try? files.moveItem(at: logFile, to: previousLog)
        files.createFile(atPath: logFile.path, contents: nil)
        let log = try FileHandle(forWritingTo: logFile)
        defer { try? log.close() }

        let process = Process()
        process.executableURL = configuration.executable
        process.arguments = configuration.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log
        process.standardError = log
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { await self?.didExit(status) }
        }
        exitStatus = nil
        try process.run()
        self.process = process

        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let exitStatus {
                if exitStatus == Self.expiredExitCode { throw SoloistError.expired }
                let tail = logTail()
                throw tail.contains("API key setup is incomplete")
                    ? SoloistError.apiKeyMissing : SoloistError.startFailed(tail)
            }
            if let port = readPort(), let url = URL(string: "ws://127.0.0.1:\(port)") {
                return url
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = await stopAndWait()
        throw SoloistError.startFailed("no WebSocket port after \(timeout). \(logTail())")
    }

    public func waitForExit() async -> Int32 {
        if let exitStatus { return exitStatus }
        return await withCheckedContinuation { exitContinuations.append($0) }
    }

    public func stop() {
        guard let process, process.isRunning else { return }
        process.terminate()
    }

    public func stopAndWait(timeout: Duration = .seconds(3)) async -> Int32 {
        if let exitStatus { return exitStatus }
        guard let process else { return 0 }
        let pid = process.processIdentifier
        if process.isRunning { process.terminate() }
        let killer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
        let status = await waitForExit()
        killer.cancel()
        return status
    }

    public func logTail(lines: Int = 12) -> String {
        guard let text = try? String(contentsOf: logFile, encoding: .utf8) else { return "" }
        return text.split(separator: "\n").suffix(lines).joined(separator: "\n")
    }

    private func didExit(_ status: Int32) {
        exitStatus = status
        process = nil
        for continuation in exitContinuations { continuation.resume(returning: status) }
        exitContinuations = []
    }

    private func readPort() -> Int? {
        guard let text = try? String(contentsOf: portFile, encoding: .utf8),
              let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65535).contains(port)
        else { return nil }
        return port
    }

    private func terminateStaleProcess() async {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 1
        else { return }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        guard URL(filePath: path).lastPathComponent == configuration.executable.lastPathComponent else { return }
        kill(pid, SIGTERM)
        for _ in 0..<40 where kill(pid, 0) == 0 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }
}
