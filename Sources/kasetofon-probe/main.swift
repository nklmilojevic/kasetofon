import Foundation
import SoloistKit

let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appending(path: "kasetofon/soloist")
let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "kasetofon/soloist")
let installer = SoloistInstaller(root: support)
let arguments = CommandLine.arguments.dropFirst()

if arguments.first == "session" {
    await SessionProbe.run(Array(arguments.dropFirst()))
    exit(0)
}

do {
    var installed = installer.current()
    if installed == nil || arguments.contains("update") {
        print("downloading \(SoloistInstaller.archiveURL.absoluteString)")
        installed = try await installer.installLatest()
    }
    guard let installed else { throw SoloistError.notInstalled }
    print("soloist \(installed.build.version), \(installed.build.daysRemaining()) days until expiry")
    print(installed.executable.path)

    if arguments.contains("tier") {
        var configuration = SoloistConfiguration(
            executable: installed.executable,
            deviceName: "Kasetofon",
            dataDirectory: support.appending(path: "data"),
            cacheDirectory: caches
        )
        configuration.initialVolume = 0
        let session = SoloistSession(configuration: configuration)
        let deadline = Task {
            try await Task.sleep(for: .seconds(40))
            print("tier=timeout")
            await session.stop()
            exit(2)
        }
        var asked = false
        for await event in await session.start() {
            switch event {
            case .soloist(.authState(let auth)) where auth.loggedIn && !asked:
                asked = true
                try await session.send([.setVolume(0), .activate, .play()])
            case .soloist(.playbackState(let state)) where state.status == .playing && state.audioQuality.tier != .unknown:
                print("tier=\(state.audioQuality.tier.rawValue) depth=\(state.audioQuality.sourceBitDepth.map(String.init) ?? "-") volume=\(Int(state.volume))")
                try await session.send(.pause)
                try await Task.sleep(for: .milliseconds(600))
                deadline.cancel()
                await session.stop()
                exit(0)
            case .status(let status) where status != .starting && status != .running:
                print("status=\(status)")
            default:
                break
            }
        }
    }

    if arguments.contains("run") {
        let configuration = SoloistConfiguration(
            executable: installed.executable,
            deviceName: "Kasetofon",
            dataDirectory: support.appending(path: "data"),
            cacheDirectory: caches
        )
        let session = SoloistSession(configuration: configuration)
        for await event in await session.start() {
            print(event)
        }
    }
} catch {
    print("error: \(error.localizedDescription)")
    exit(1)
}
