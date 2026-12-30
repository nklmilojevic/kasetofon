# Kasetofon

Kasetofon is a native macOS Spotify player written in Swift and AppKit. It plays audio through [Spotify Soloist](https://developer.spotify.com/dashboard/soloist), Spotify's local playback daemon. Playback options include lossless output, CoreAudio device selection, exclusive mode, and Spotify Connect control.

Kasetofon is free software under the [MIT License](LICENSE).

![Kasetofon Home view with Made for You, New Releases, the floating player bar, and live synced lyrics](docs/screenshots/home.png)

## Why Kasetofon exists

The official Spotify desktop app runs inside Chromium. It does not offer CoreAudio exclusive mode for external DACs, and its interface does not use native macOS controls.

Kasetofon pairs an AppKit window directly with Spotify's `soloist` binary. The app supports macOS Liquid Glass on macOS 27, macOS Now Playing and media keys, and untouched audio output to external DACs.

## What Kasetofon does

### Audio and playback

Kasetofon streams Normal, High, Very High, and Lossless audio through `soloist`. You can select any CoreAudio output device and adjust volume levelling in **Settings**. Turn on exclusive mode so other apps stay silent while music plays. If an external output device disconnects, Kasetofon falls back to the system default device.

The player bar controls both local playback and remote Spotify Connect speakers. Playback state syncs with macOS Now Playing, Control Center, and hardware media keys.

### Library and playlists

Home displays Made for You mixes, personalized New Releases, and Recently Played shelves. The sidebar gives access to Liked Songs, saved Albums, followed Artists, and collapsible Spotify playlist folders.

You can create, rename, edit, reorder, and delete playlists inside the app. The sidebar supports multi-select for bulk deletion. Track lists support inline filtering, multi-track selection, and drag-and-drop reordering.

### Lyrics, queue, and links

The right-hand inspector shows the playback queue and live synced lyrics. Lyrics load from Spotify first and fall back to LRCLIB when Spotify has no lyrics for a track.

Kasetofon opens `open.spotify.com`, `spotify.link`, `spoti.fi`, `spotify:`, and `kasetofon://` links.

### Updates

Signed releases check for app updates through Sparkle. Kasetofon also downloads fresh `soloist` builds automatically before Spotify's 90-day build expiry.

## Screenshots

| Album view | Artist view |
|---|---|
| ![Album track list with filter, duration summary, and Now Playing inspector](docs/screenshots/album.png) | ![Artist page with popular tracks, albums, singles, and the floating glass player bar](docs/screenshots/artist.png) |

## Requirements

Kasetofon requires the following setup:

- An Apple silicon Mac (`arm64`)
- macOS 15.0 or later
- A Spotify Premium account
- A personal Soloist API key from the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard/soloist)

## Install

Install Kasetofon from the signed disk image:

1. Download and open [Kasetofon.dmg](https://github.com/nklmilojevic/kasetofon/releases/latest/download/Kasetofon.dmg), or choose a release from [GitHub releases](https://github.com/nklmilojevic/kasetofon/releases).
2. Drag `Kasetofon.app` into `/Applications`.
3. Open Kasetofon.

## First launch

Complete these steps the first time you open Kasetofon:

1. Paste your Soloist API key when Kasetofon asks for it.
2. Wait for Kasetofon to download `soloist_release_osx_arm64.tar.gz` and verify Spotify's signature (`com.spotify.soloist`, team ID `2FNC3A47ZF`).
3. Sign in to Spotify in the browser sheet to load your library, playlists, synced lyrics, and Connect speakers.

If you want a second catalog backend for search and your library, add an official Spotify Web API Client ID in **Settings**.

## Open Spotify links

You can open shared Spotify links in four ways:

- Press `Cmd+Shift+O`, or choose **Open Spotify Link** from the **File** menu, then paste a URL or URI.
- Paste a Spotify link into the sidebar **Search** field and press Return.
- Select a Spotify URL in any macOS app and choose **Open in Kasetofon** from the **Services** menu.
- Open a `spotify:` or `kasetofon://` URL from a browser or terminal.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| `Cmd+N` | Create a new playlist |
| `Cmd+Shift+O` | Open a Spotify link |
| `Cmd+F` | Focus the search field |
| `Cmd+[` | Navigate back |
| `Cmd+]` | Navigate forward |
| `Cmd+R` | Reload the current view |
| `Cmd+I` | Show or hide the Now Playing inspector |
| `Cmd+Left` | Play the previous track |
| `Cmd+Right` | Play the next track |
| `Cmd+Up` | Increase volume |
| `Cmd+Down` | Decrease volume |
| `Cmd+Shift+L` | Like or unlike the current song |
| `Cmd+,` | Open **Settings** |

## Build from source

You need Xcode command-line tools with Swift 6.0 or later on Apple silicon to build Kasetofon from source.

Run the test suite and build a debug app bundle at `build/Kasetofon.app`:

```sh
swift test
./scripts/bundle.sh
```

To build a signed and notarized release disk image at `build/Kasetofon-<version>.dmg`, set your Developer ID identity and notary profile:

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
	NOTARY_PROFILE="your-notary-profile" \
	./scripts/dmg.sh
```

To build a signed local DMG without notarization, pass `SKIP_NOTARIZE=1` instead of `NOTARY_PROFILE`.

## Project layout

| Path | Contents |
|---|---|
| `Sources/Kasetofon` | AppKit interface, CoreAudio device picker, Now Playing integration, and Sparkle updater |
| `Sources/PlayerCore` | Playback state store, output device fallback, playlist reorder logic, and track summary helpers |
| `Sources/SoloistKit` | `soloist` downloader, signature verifier, daemon supervisor, and WebSocket client |
| `Sources/SpotifySession` | Browser sign-in session, internal protobuf playlist mutations, Home feed, and Connect state |
| `Sources/SpotifyWebAPI` | Official Spotify Web API client, OAuth flow, response cache, and Spotify link parser |
| `Sources/LyricsKit` | Synced lyrics models, LRC parser, and LRCLIB fallback client |
| `Sources/kasetofon-probe` | Command-line probe for testing Spotify session and Soloist endpoints |
| `scripts/` | App bundler, icon generator, DMG packager, and CI release scripts |
| `Tests/` | Unit tests for `SoloistKit`, `SpotifyWebAPI`, `LyricsKit`, `SpotifySession`, and `PlayerCore` |

## Notes

Kasetofon does not ship Spotify's `soloist` binary. On first launch, Kasetofon downloads the arm64 archive into `~/Library/Application Support/kasetofon/soloist/builds/` and verifies Spotify's code signature before launching the daemon.

The primary browser sign-in relies on Spotify's internal endpoints for Made for You, New Releases, playlist folders, playlist edits, synced lyrics, and Connect speaker discovery. Spotify may change those endpoints without notice.

## License

Copyright 2026 Nikola Milojević.

Kasetofon is licensed under the [MIT License](LICENSE).
