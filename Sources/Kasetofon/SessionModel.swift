import AppKit
import Observation
import SpotifySession
import SpotifyWebAPI

@MainActor
@Observable
final class SessionModel {
    private(set) var isSignedIn = false
    private(set) var isSigningIn = false
    private(set) var isRestoring = true
    private(set) var isLoadingMadeForYou = false
    private(set) var error: String?
    private(set) var madeForYou: [SessionPlaylist] = []
    private(set) var newReleases: [AlbumRef] = []
    private(set) var cluster = Cluster()
    private(set) var remoteTrack: Track?
    private(set) var remoteQueue: [Track] = []
    private var queueKey = ""
    private(set) var account: SessionAccount?
    private let client: SpotifySessionClient
    private let accountKey = "sessionAccount"
    private var signInTask: Task<Void, Never>?
    private var signInGeneration = 0
    private var listener: Task<Void, Never>?
    private var metadataURI = ""
    var onSignIn: (() -> Void)?

    var catalog: (any MusicCatalog)? { isSignedIn ? client : nil }

    init() {
        client = SpotifySessionClient(auth: SpotifySessionClient.makeAuth(store: KeychainTokenStore(service: "dev.nkl.kasetofon", account: "spotify-session")))
    }

    func restore() async {
        defer { isRestoring = false }
        guard await client.auth.isSignedIn else { return }
        await didSignIn(fresh: false)
    }

    func signIn() {
        guard !isSigningIn else { return }
        signInGeneration += 1
        let generation = signInGeneration
        isSigningIn = true
        error = nil
        signInTask = Task {
            defer { if signInGeneration == generation { isSigningIn = false } }
            do {
                let authURL = await client.auth.beginAuthorization()
                let callback = try await LoopbackCallback.wait(port: SpotifySessionClient.callbackPort, path: "/login") {
                    Task { @MainActor in NSWorkspace.shared.open(authURL) }
                }
                try await client.auth.finishAuthorization(callback: callback)
                NSApp.activate()
                await didSignIn(fresh: true)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled, signInGeneration == generation { self.error = error.localizedDescription }
            }
        }
    }

    func cancelSignIn() {
        signInGeneration += 1
        isSigningIn = false
        signInTask?.cancel()
    }

    func signOut() {
        listener?.cancel()
        listener = nil
        Task { [client] in
            await client.signOut()
        }
        isSignedIn = false
        isLoadingMadeForYou = false
        madeForYou = []
        newReleases = []
        cluster = Cluster()
        remoteTrack = nil
        remoteQueue = []
        queueKey = ""
        metadataURI = ""
        account = nil
        UserDefaults.standard.removeObject(forKey: accountKey)
    }

    private func didSignIn(fresh: Bool) async {
        let known = fresh ? nil : UserDefaults.standard.data(forKey: accountKey).flatMap { try? JSONDecoder().decode(SessionAccount.self, from: $0) }
        if let known {
            account = known
            await client.restore(account: known)
        }
        isSignedIn = true
        onSignIn?()
        Task {
            if let current = try? await client.currentAccount(refresh: true) {
                account = current
                UserDefaults.standard.set(try? JSONEncoder().encode(current), forKey: accountKey)
            }
            async let made: Void = loadMadeForYou()
            async let releases: Void = loadNewReleases()
            _ = await (made, releases)
        }
        listener?.cancel()
        listener = Task { [weak self, client] in
            for await cluster in await client.clusterUpdates() {
                self?.received(cluster)
            }
            guard !Task.isCancelled, let self, self.isSignedIn else { return }
            if !(await client.auth.isSignedIn) {
                self.signOut()
                self.error = "Your Spotify session expired. Please sign in again."
            }
        }
    }

    private func received(_ cluster: Cluster) {
        self.cluster = cluster
        refreshRemoteQueue()
        let uri = cluster.playback?.trackURI ?? ""
        guard uri != metadataURI else { return }
        metadataURI = uri
        remoteTrack = nil
        guard uri.hasPrefix("spotify:track:") else { return }
        Task {
            let track = try? await client.tracks(uris: [uri]).first
            if metadataURI == uri { remoteTrack = track }
        }
    }

    private func refreshRemoteQueue() {
        let uris = Array((cluster.playback?.nextURIs ?? []).filter { $0.hasPrefix("spotify:track:") }.prefix(20))
        let key = uris.joined(separator: ",")
        guard key != queueKey else { return }
        queueKey = key
        guard !uris.isEmpty else {
            remoteQueue = []
            return
        }
        Task {
            let tracks = (try? await client.tracks(uris: uris)) ?? []
            if queueKey == key { remoteQueue = tracks }
        }
    }

    func deviceID(named name: String) -> String? {
        cluster.devices.first { $0.name == name }?.id
    }

    func lyrics(trackID: String) async throws -> SessionLyrics? {
        guard isSignedIn else { return nil }
        return try await client.lyrics(trackID: trackID)
    }

    func setQuality(level: Int, deviceName: String) async -> Bool {
        guard let device = deviceID(named: deviceName) else {
            error = "Kasetofon is not in Spotify's device list yet. Play something first."
            return false
        }
        await attempt { try await $0.setQuality(level: level, on: device) }
        return error == nil
    }

    func loadMadeForYou() async {
        guard isSignedIn else { return }
        isLoadingMadeForYou = true
        defer { isLoadingMadeForYou = false }
        let country = (account?.country.isEmpty == false ? account?.country : nil)
            ?? Locale.current.region?.identifier
            ?? "US"
        await attempt { self.madeForYou = try await $0.madeForYou(country: country) }
    }

    func loadNewReleases() async {
        guard isSignedIn else { return }
        do {
            let releases = try await client.newReleases(limit: 20)
            guard isSignedIn else { return }
            newReleases = releases
        } catch SpotifyError.signInFailed(let reason) {
            signOut()
            error = "Signed out: \(reason)"
        } catch {
            // Keep existing releases and avoid overwriting unrelated errors on Home.
        }
    }

    func attempt(_ work: (SpotifySessionClient) async throws -> Void) async {
        do {
            try await work(client)
            error = nil
        } catch SpotifyError.signInFailed(let reason) {
            signOut()
            error = "Signed out: \(reason)"
        } catch {
            self.error = error.localizedDescription
        }
    }
}
