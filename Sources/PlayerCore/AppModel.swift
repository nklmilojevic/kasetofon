import Foundation
import Observation
import SoloistKit

public enum AppPhase: Equatable, Sendable {
    case installing
    case needsAPIKey
    case starting
    case needsPairing(deviceName: String)
    case ready
    case failed(String)

    public var setupStep: Int? {
        switch self {
        case .installing: 0
        case .needsAPIKey: 1
        case .needsPairing: 2
        case .starting, .ready, .failed: nil
        }
    }

    public init(isInstalling: Bool, installError: String?, player: PlayerState) {
        if isInstalling || player.session == .expired {
            self = .installing
        } else if let installError {
            self = .failed(installError)
        } else {
            switch player.session {
            case .needsAPIKey: self = .needsAPIKey
            case .failed(let reason): self = .failed(reason)
            case .stopped, .starting, .restarting, .expired: self = .starting
            case .running:
                guard let auth = player.auth else {
                    self = .starting
                    return
                }
                self = auth.loggedIn ? .ready : .needsPairing(deviceName: auth.deviceName)
            }
        }
    }
}

public struct PlaybackSettings: Codable, Equatable, Sendable {
    public static let defaultDeviceName = "Kasetofon"

    public var deviceName: String
    public var audioDeviceUID: String?
    public var exclusive = false
    public var normalization = "auto"

    public init(deviceName: String = PlaybackSettings.defaultDeviceName) {
        self.deviceName = deviceName
    }
}

@MainActor
@Observable
public final class AppModel {
    public static let updateWindowDays = 30
    private static let updateCheckInterval: TimeInterval = 24 * 60 * 60
    private static let settingsKey = "playbackSettings"
    private static let volumeKey = "lastVolume"
    private static let lastUpdateCheckKey = "lastSoloistUpdateCheck"
    private var didRestoreVolume = false

    public let player = PlayerStore()
    public private(set) var installed: InstalledSoloist?
    public private(set) var isInstalling = false
    public private(set) var installError: String?
    public private(set) var keyError: String?
    public private(set) var notice: String?
    public private(set) var settings: PlaybackSettings

    private let installer: SoloistInstaller
    private let support: URL
    private let caches: URL
    private let defaults: UserDefaults
    private let isOutputDeviceAvailable: @Sendable (String) -> Bool

    public var phase: AppPhase {
        AppPhase(isInstalling: isInstalling, installError: installError, player: player.state)
    }

    public var logFile: URL { dataDirectory.appending(path: "soloist-output.log") }

    public init(
        appName: String = "kasetofon",
        defaults: UserDefaults = .standard,
        isOutputDeviceAvailable: @escaping @Sendable (String) -> Bool = { _ in true }
    ) {
        let files = FileManager.default
        support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "\(appName)/soloist")
        caches = files.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "\(appName)/soloist")
        installer = SoloistInstaller(root: support)
        self.defaults = defaults
        self.isOutputDeviceAvailable = isOutputDeviceAvailable
        if let data = defaults.data(forKey: Self.settingsKey),
           var saved = try? JSONDecoder().decode(PlaybackSettings.self, from: data) {
            saved.deviceName = PlaybackSettings.defaultDeviceName
            settings = saved
        } else {
            settings = PlaybackSettings()
        }
        player.onEvent = { [weak self] event in self?.handle(event) }
    }

    private var savedVolume: Double? {
        defaults.object(forKey: Self.volumeKey) as? Double
    }

    private func handle(_ event: SessionEvent) {
        switch event {
        case .status(.expired):
            let expiredVersion = installed?.build.version
            Task { await update(expiredVersion: expiredVersion) }
        case .status(.starting):
            didRestoreVolume = false
        case .soloist(.playbackState(let state)) where !didRestoreVolume:
            didRestoreVolume = true
            if let savedVolume, abs(savedVolume - state.volume) >= 1 { player.setVolume(savedVolume) }
        case .soloist(.volumeChanged(let volume)) where didRestoreVolume:
            defaults.set(volume, forKey: Self.volumeKey)
        default:
            break
        }
    }

    private var dataDirectory: URL { support.appending(path: "data") }

    public func launch() async {
        installed = installer.current()
        if let installed {
            let days = installed.build.daysRemaining()
            if days > Self.updateWindowDays {
                startPlayer()
                return
            }
            if days >= 0,
               let checkedAt = defaults.object(forKey: Self.lastUpdateCheckKey) as? Date,
               Date().timeIntervalSince(checkedAt) < Self.updateCheckInterval {
                startPlayer()
                return
            }
        }
        await update()
    }

    public func update(expiredVersion: String? = nil) async {
        guard !isInstalling else { return }
        isInstalling = true
        installError = nil
        await player.stopAndWait()
        defaults.set(Date(), forKey: Self.lastUpdateCheckKey)
        do {
            let updated = try await installer.installLatest()
            installed = updated
            if let expiredVersion, updated.build.version == expiredVersion {
                installError = SoloistError.expired.localizedDescription
            }
        } catch {
            if installed == nil || (installed?.build.daysRemaining() ?? -1) < 0 || expiredVersion != nil {
                installError = error.localizedDescription
            }
        }
        isInstalling = false
        if installError == nil { startPlayer() }
    }

    public func submitAPIKey(_ key: String) async {
        guard let installed else { return }
        do {
            try await SoloistDaemon.saveAPIKey(key, executable: installed.executable, dataDirectory: dataDirectory)
            keyError = nil
            await player.stopAndWait()
            startPlayer()
        } catch {
            keyError = error.localizedDescription
        }
    }

    public func apply(_ settings: PlaybackSettings) {
        var settings = settings
        settings.deviceName = PlaybackSettings.defaultDeviceName
        guard settings != self.settings else { return }
        self.settings = settings
        defaults.set(try? JSONEncoder().encode(settings), forKey: Self.settingsKey)
        Task {
            await player.stopAndWait()
            startPlayer()
        }
    }

    public func retry() {
        Task { await launch() }
    }

    public func shutdown() async {
        await player.stopAndWait()
    }

    @discardableResult
    public func resolvedOutputDeviceUID() -> String? {
        guard let uid = settings.audioDeviceUID else {
            notice = nil
            return nil
        }
        if isOutputDeviceAvailable(uid) {
            notice = nil
            return uid
        }
        notice = "Saved audio output is disconnected. Using System Default."
        return nil
    }

    private func startPlayer() {
        guard let installed else { return }
        var configuration = SoloistConfiguration(
            executable: installed.executable, deviceName: settings.deviceName,
            dataDirectory: dataDirectory, cacheDirectory: caches
        )
        configuration.audioDeviceUID = resolvedOutputDeviceUID()
        configuration.exclusive = settings.exclusive
        configuration.initialVolume = savedVolume.map { Int($0.rounded()) }
        configuration.normalization = SoloistConfiguration.Normalization(rawValue: settings.normalization) ?? .auto
        player.start(configuration: configuration)
    }
}
