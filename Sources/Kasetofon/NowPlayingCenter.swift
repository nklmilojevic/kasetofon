import AppKit
import MediaPlayer

@MainActor
final class NowPlayingCenter {
    private let router: PlaybackRouter
    private var artworkURL: URL?
    private var artwork: MPMediaItemArtwork?

    init(router: PlaybackRouter) {
        self.router = router
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [router] _ in
            MainActor.assumeIsolated { router.play() }
            return .success
        }
        commands.pauseCommand.addTarget { [router] _ in
            MainActor.assumeIsolated { router.pause() }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [router] _ in
            MainActor.assumeIsolated { router.togglePlayPause() }
            return .success
        }
        commands.nextTrackCommand.addTarget { [router] _ in
            MainActor.assumeIsolated { router.next() }
            return .success
        }
        commands.previousTrackCommand.addTarget { [router] _ in
            MainActor.assumeIsolated { router.previous() }
            return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [router] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { router.seek(toMs: event.positionTime * 1000) }
            return .success
        }
        track { [weak self] in self?.publish() }
    }

    private func publish() {
        let playing = router.nowPlaying
        let center = MPNowPlayingInfoCenter.default()
        guard playing.uri != nil else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        let speed = router.isRemote ? 1.0 : router.player.state.position.speed
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: playing.title ?? "",
            MPMediaItemPropertyArtist: playing.artists,
            MPMediaItemPropertyAlbumTitle: playing.album,
            MPMediaItemPropertyPlaybackDuration: playing.durationMs / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: router.positionMs() / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: playing.isPlaying ? speed : 0,
        ]
        let url = playing.largeArtwork ?? playing.artwork
        if url == artworkURL, let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        } else {
            artworkURL = url
            artwork = nil
            if let url { loadArtwork(url) }
        }
        center.nowPlayingInfo = info
        center.playbackState = playing.isPlaying ? .playing : .paused
    }

    private nonisolated static func makeArtwork(cgImage: CGImage, size: NSSize) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: size) { _ in NSImage(cgImage: cgImage, size: size) }
    }

    private func loadArtwork(_ url: URL) {
        Task { [weak self] in
            guard let image = await ArtworkLoader.shared.image(for: url),
                  let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let self, self.artworkURL == url
            else { return }
            self.artwork = Self.makeArtwork(cgImage: cgImage, size: image.size)
            self.publish()
        }
    }
}
