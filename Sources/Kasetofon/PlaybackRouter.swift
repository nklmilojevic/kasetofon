import AppKit
import Observation
import PlayerCore
import SoloistKit
import SpotifySession
import SpotifyWebAPI

struct NowPlaying: Equatable {
    var uri: String?
    var title: String?
    var artists = ""
    var album = ""
    var albumURI: String?
    var artistRefs: [ArtistRef] = []
    var artwork: URL?
    var largeArtwork: URL?
    var isPlaying = false
    var durationMs = 0.0
    var volume = 0.0
    var shuffle = false
    var repeatMode = RepeatMode.off
    var remoteDeviceName: String?
}

struct QueueRow: Equatable {
    var uri: String
    var title: String
    var subtitle: String
    var artwork: URL?
    var inContext = true
}

struct DeviceChoice {
    var name: String
    var symbol: String
    var isLocal: Bool
    var isActive: Bool
    var sessionID: String?
    var webID: String?
}

private struct RemoteSource {
    var deviceName: String
    var sessionDeviceID: String?
    var uri: String
    var track: Track?
    var isPlaying: Bool
    var durationMs: Double
    var volume: Double
    var shuffle: Bool
    var repeatMode: RepeatMode
    var position: (Date) -> Double
}

@MainActor
@Observable
final class PlaybackRouter {
    let model: AppModel
    let spotify: SpotifyModel
    let session: SessionModel
    @ObservationIgnored nonisolated(unsafe) private var poller: Timer?

    var player: PlayerStore { model.player }
    private var localName: String { model.settings.deviceName }

    init(model: AppModel, spotify: SpotifyModel, session: SessionModel) {
        self.model = model
        self.spotify = spotify
        self.session = session
        poller = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    deinit {
        poller?.invalidate()
    }

    private func poll() {
        guard spotify.isSignedIn, !session.isSignedIn, !player.state.isActive,
              NSApp.isActive || spotify.remote?.is_playing == true
        else { return }
        Task { await spotify.refreshRemote() }
    }

    private var remote: RemoteSource? {
        guard !player.state.isActive else { return nil }
        if session.isSignedIn {
            guard let device = session.cluster.activeDevice, device.name != localName, let playback = session.cluster.playback else { return nil }
            return RemoteSource(
                deviceName: device.name, sessionDeviceID: device.id, uri: playback.trackURI, track: session.remoteTrack,
                isPlaying: playback.isPlaying, durationMs: playback.durationMs, volume: Double(device.volumePercent),
                shuffle: playback.shuffle,
                repeatMode: playback.repeatTrack ? .track : (playback.repeatContext ? .context : .off),
                position: { playback.positionMs(atEpochMs: $0.timeIntervalSince1970 * 1000) }
            )
        }
        guard let playback = spotify.remote, let device = playback.device, device.name != localName, let track = playback.item else { return nil }
        let fetchedAt = spotify.remoteFetchedAt
        return RemoteSource(
            deviceName: device.name, sessionDeviceID: nil, uri: track.uri, track: track, isPlaying: playback.is_playing,
            durationMs: Double(track.duration_ms), volume: Double(device.volume_percent ?? 0),
            shuffle: playback.shuffle_state ?? false, repeatMode: RepeatMode(rawValue: playback.repeat_state ?? "off") ?? .off,
            position: { date in
                let elapsed = playback.is_playing ? date.timeIntervalSince(fetchedAt) * 1000 : 0
                return min(Double(playback.progress_ms ?? 0) + elapsed, Double(track.duration_ms))
            }
        )
    }

    var isRemote: Bool { remote != nil }

    private var targetDeviceID: String? {
        guard session.isSignedIn else { return nil }
        return remote?.sessionDeviceID ?? session.deviceID(named: localName)
    }

    private var currentContextURI: String? {
        let uri = isRemote ? session.cluster.playback?.contextURI : player.state.context?.uri
        return uri?.isEmpty == false ? uri : nil
    }

    var upcoming: [QueueRow] {
        if isRemote {
            return session.remoteQueue.map {
                QueueRow(uri: $0.uri, title: $0.name, subtitle: $0.artistNames, artwork: $0.album?.images?.url(atLeast: 64))
            }
        }
        return player.state.queue.upcoming.map {
            QueueRow(
                uri: $0.item.uri, title: $0.item.name ?? $0.item.uri, subtitle: $0.item.creatorNames,
                artwork: $0.item.cover(atLeast: .small) ?? $0.item.parent?.cover(atLeast: .small),
                inContext: $0.source == .context
            )
        }
    }

    func jump(to row: QueueRow) {
        if row.inContext, let device = targetDeviceID, let contextURI = currentContextURI {
            Task { await session.attempt { try await $0.command(.play(contextURI: contextURI, uris: [], trackURI: row.uri), to: device) } }
        } else {
            play(uri: row.uri)
        }
    }

    var nowPlaying: NowPlaying {
        if let remote {
            let track = remote.track
            return NowPlaying(
                uri: remote.uri, title: track?.name ?? "Loading…", artists: track?.artistNames ?? "", album: track?.album?.name ?? "",
                albumURI: track?.album?.uri, artistRefs: track?.artists ?? [],
                artwork: track?.album?.images?.url(atLeast: 120), largeArtwork: track?.album?.images?.url(atLeast: 600),
                isPlaying: remote.isPlaying, durationMs: remote.durationMs, volume: remote.volume,
                shuffle: remote.shuffle, repeatMode: remote.repeatMode, remoteDeviceName: remote.deviceName
            )
        }
        let state = player.state
        let item = state.item
        return NowPlaying(
            uri: item?.uri, title: item?.name, artists: item?.creatorNames ?? "", album: item?.parent?.name ?? "",
            albumURI: item?.parent.flatMap { $0.type == .album ? $0.uri : nil },
            artistRefs: (item?.creators ?? []).compactMap { creator in
                guard creator.type == .artist, let name = creator.name, let id = creator.uri.split(separator: ":").last else { return nil }
                return ArtistRef(id: String(id), name: name, uri: creator.uri)
            },
            artwork: item?.cover(atLeast: .default) ?? item?.parent?.cover(atLeast: .default),
            largeArtwork: item?.cover(atLeast: .xlarge) ?? item?.parent?.cover(atLeast: .xlarge),
            isPlaying: state.isPlaying, durationMs: state.durationMs, volume: state.volume,
            shuffle: state.options.shuffle, repeatMode: state.options.repeatMode
        )
    }

    func positionMs(at date: Date = Date()) -> Double {
        remote?.position(date) ?? player.state.positionMs(at: date)
    }

    var devices: [DeviceChoice] {
        let remoteName = remote?.deviceName
        var choices = [DeviceChoice(name: localName, symbol: "laptopcomputer", isLocal: true, isActive: remoteName == nil)]
        if session.isSignedIn {
            choices += session.cluster.devices.filter { $0.name != localName }.map {
                DeviceChoice(name: $0.name, symbol: $0.symbolName, isLocal: false, isActive: $0.name == remoteName, sessionID: $0.id)
            }
        } else {
            choices += spotify.devices.filter { $0.name != localName }.map {
                DeviceChoice(name: $0.name, symbol: $0.symbolName, isLocal: false, isActive: $0.name == remoteName, webID: $0.id)
            }
        }
        return choices
    }

    private func remotely(_ command: SessionCommand?, web: @escaping (SpotifyAPI) async throws -> Void) {
        if let command, let device = remote?.sessionDeviceID {
            Task { await session.attempt { try await $0.command(command, to: device) } }
            return
        }
        Task {
            await spotify.attempt(web)
            try? await Task.sleep(for: .milliseconds(400))
            await spotify.refreshRemote()
        }
    }

    func play() {
        guard isRemote else { return player.send(.play()) }
        remotely(.resume) { try await $0.play() }
    }

    func pause() {
        guard isRemote else { return player.send(.pause) }
        remotely(.pause) { try await $0.pause() }
    }

    func togglePlayPause() {
        guard let remote else { return player.togglePlayPause() }
        let playing = remote.isPlaying
        remotely(playing ? .pause : .resume) { playing ? try await $0.pause() : try await $0.play() }
    }

    func next() { isRemote ? remotely(.next) { try await $0.next() } : player.next() }
    func previous() { isRemote ? remotely(.previous) { try await $0.previous() } : player.previous() }

    func seek(toMs position: Double) {
        isRemote ? remotely(.seek(ms: Int(position))) { try await $0.seek(toMs: Int(position)) } : player.seek(toMs: position)
    }

    func setVolume(_ volume: Double) {
        guard let remote else { return player.setVolume(volume) }
        if let device = remote.sessionDeviceID {
            Task { await session.attempt { try await $0.setVolume(percent: Int(volume), on: device) } }
        } else {
            remotely(nil) { try await $0.setVolume(Int(volume)) }
        }
    }

    func toggleShuffle() {
        let enabled = !nowPlaying.shuffle
        isRemote ? remotely(.shuffle(enabled)) { try await $0.setShuffle(enabled) } : player.toggleShuffle()
    }

    func cycleRepeat() {
        guard isRemote else { return player.cycleRepeat() }
        let next: RepeatMode = switch nowPlaying.repeatMode {
        case .off: .context
        case .context: .track
        case .track: .off
        }
        remotely(.repeatMode(context: next == .context, track: next == .track)) { try await $0.setRepeat(next.rawValue) }
    }

    func addToQueue(uri: String) {
        isRemote ? remotely(.queue(uri: uri)) { try await $0.addToQueue(uri: uri) } : player.addToQueue(uri: uri)
    }

    func play(uri: String) {
        if isRemote, let device = remote?.sessionDeviceID {
            let isTrack = uri.hasPrefix("spotify:track:")
            let command = SessionCommand.play(contextURI: isTrack ? nil : uri, uris: isTrack ? [uri] : [], trackURI: nil)
            Task { await session.attempt { try await $0.command(command, to: device) } }
        } else if isRemote {
            let isTrack = uri.hasPrefix("spotify:track:")
            remotely(nil) { try await isTrack ? $0.play(uris: [uri]) : $0.play(contextURI: uri) }
        } else {
            player.play(uri: uri)
        }
    }

    func play(track: Track, in tracks: [Track], contextURI: String?) {
        let index = tracks.firstIndex { $0.uri == track.uri } ?? 0
        let uris = Array(tracks[index...].prefix(100).map(\.uri))
        let remote = isRemote
        if let device = targetDeviceID {
            let command = SessionCommand.play(contextURI: contextURI, uris: contextURI == nil ? uris : [], trackURI: contextURI == nil ? nil : track.uri)
            Task { await session.attempt { try await $0.command(command, to: device) } }
            return
        }
        Task {
            if spotify.isSignedIn, !remote, spotify.deviceID(named: localName) == nil { await spotify.refreshDevices() }
            let deviceID = remote ? nil : spotify.deviceID(named: localName)
            guard spotify.isSignedIn, remote || deviceID != nil else {
                player.play(uri: track.uri)
                return
            }
            await spotify.attempt { api in
                if let contextURI {
                    try await api.play(contextURI: contextURI, offsetURI: track.uri, deviceID: deviceID)
                } else {
                    try await api.play(uris: uris, deviceID: deviceID)
                }
            }
            if remote, !session.isSignedIn { await spotify.refreshRemote() }
        }
    }

    func transfer(to device: DeviceChoice) {
        if device.isLocal {
            player.activate()
            spotify.clearRemote()
        } else if let id = device.sessionID {
            Task { await session.attempt { try await $0.transfer(to: id) } }
        } else if let id = device.webID {
            Task {
                await spotify.attempt { try await $0.transfer(to: id) }
                try? await Task.sleep(for: .milliseconds(800))
                await spotify.refreshRemote()
                await spotify.refreshDevices()
            }
        }
    }
}
