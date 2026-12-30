import AppKit
import Observation
import SpotifyWebAPI

@MainActor
@Observable
final class SpotifyModel {
    private let clientIDKey = "spotifyClientID"
    private let keychainService = "dev.nkl.kasetofon"

    private(set) var clientID: String
    private(set) var api: SpotifyAPI?
    private(set) var isSignedIn = false
    private(set) var isSigningIn = false
    private(set) var isRestoring = true
    private(set) var error: String?
    private(set) var profile: UserProfile?
    private(set) var devices: [ConnectDevice] = []
    private(set) var remote: RemotePlayback?
    private(set) var remoteFetchedAt = Date()
    private var signInTask: Task<Void, Never>?
    private var signInGeneration = 0

    init() {
        clientID = UserDefaults.standard.string(forKey: clientIDKey) ?? ""
    }

    private func makeAPI() -> SpotifyAPI {
        let auth = SpotifyAuth(clientID: clientID, store: KeychainTokenStore(service: keychainService))
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "kasetofon/api")
        return SpotifyAPI(auth: auth, cache: DiskResponseCache(directory: caches))
    }

    func restore() async {
        defer { isRestoring = false }
        guard !clientID.isEmpty else { return }
        let api = makeAPI()
        guard await api.auth.isSignedIn else { return }
        self.api = api
        isSignedIn = true
        await loadAccount()
    }

    func signIn(clientID newID: String) {
        let trimmed = newID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSigningIn else { return }
        clientID = trimmed
        UserDefaults.standard.set(trimmed, forKey: clientIDKey)
        signInGeneration += 1
        let generation = signInGeneration
        isSigningIn = true
        error = nil
        let api = makeAPI()
        signInTask = Task {
            defer { if signInGeneration == generation { isSigningIn = false } }
            do {
                try Task.checkCancellation()
                let authURL = await api.auth.beginAuthorization()
                let callback = try await LoopbackCallback.wait {
                    Task { @MainActor in NSWorkspace.shared.open(authURL) }
                }
                try await api.auth.finishAuthorization(callback: callback)
                self.api = api
                isSignedIn = true
                NSApp.activate()
                await loadAccount()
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
        if let api {
            Task {
                await api.clearCache()
                await api.auth.signOut()
            }
        }
        api = nil
        isSignedIn = false
        profile = nil
        devices = []
        remote = nil
    }

    private func loadAccount() async {
        await attempt { self.profile = try await $0.profile() }
        await refreshDevices()
    }

    func attempt(_ work: (SpotifyAPI) async throws -> Void) async {
        guard let api else {
            error = SpotifyError.notSignedIn.localizedDescription
            return
        }
        do {
            try await work(api)
            error = nil
        } catch SpotifyError.signInFailed(let reason) {
            signOut()
            error = "Signed out: \(reason)"
        } catch {
            self.error = error.localizedDescription
        }
    }

    func refreshDevices() async {
        await attempt { self.devices = try await $0.devices() }
    }

    func refreshRemote() async {
        guard let api else { return }
        if let playback = try? await api.playback() {
            remote = playback
        } else {
            remote = nil
        }
        remoteFetchedAt = Date()
    }

    func clearRemote() { remote = nil }

    func deviceID(named name: String) -> String? {
        devices.first { $0.name == name }?.id
    }
}
