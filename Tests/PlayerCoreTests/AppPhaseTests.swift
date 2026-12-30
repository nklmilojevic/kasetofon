import Foundation
import os
import Testing
import SoloistKit
@testable import PlayerCore

@Suite struct AppPhaseDerivation {
    func phase(_ session: SessionStatus, auth: AuthState? = nil, installing: Bool = false, error: String? = nil) -> AppPhase {
        var state = PlayerState()
        state.session = session
        state.auth = auth
        return AppPhase(isInstalling: installing, installError: error, player: state)
    }

    @Test func walksThroughFirstRun() {
        #expect(phase(.stopped, installing: true) == .installing)
        #expect(phase(.needsAPIKey) == .needsAPIKey)
        #expect(phase(.starting) == .starting)
        #expect(phase(.running) == .starting)
        #expect(
            phase(.running, auth: AuthState(loggedIn: false, isActive: false, deviceName: "Mac"))
                == .needsPairing(deviceName: "Mac")
        )
        #expect(phase(.running, auth: AuthState(loggedIn: true, isActive: false, deviceName: "Mac")) == .ready)
    }

    @Test func setupStepsAreOrderedAndStartingKeepsThePreviousOne() {
        #expect(AppPhase.installing.setupStep == 0)
        #expect(AppPhase.needsAPIKey.setupStep == 1)
        #expect(AppPhase.needsPairing(deviceName: "Mac").setupStep == 2)
        #expect(AppPhase.starting.setupStep == nil)
        #expect(AppPhase.ready.setupStep == nil)
    }

    @Test func expiredBuildShowsInstalling() {
        #expect(phase(.expired) == .installing)
    }

    @Test func failuresSurface() {
        #expect(phase(.stopped, error: "offline") == .failed("offline"))
        #expect(phase(.failed("crashed")) == .failed("crashed"))
        #expect(phase(.restarting(afterSeconds: 2)) == .starting)
    }

    @MainActor
    @Test func deviceNameAlwaysDefaultsToKasetofon() throws {
        let suite = "kasetofon-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(PlaybackSettings(deviceName: "Old Mac Name")), forKey: "playbackSettings")
        let model = AppModel(defaults: defaults)
        #expect(model.settings.deviceName == "Kasetofon")
        var updated = model.settings
        updated.deviceName = "Something Else"
        updated.exclusive = true
        model.apply(updated)
        #expect(model.settings.deviceName == "Kasetofon")
        #expect(model.settings.exclusive == true)
    }

    @MainActor
    @Test func disconnectedAudioOutputFallsBackWithNoticeAndPreservesSavedUID() throws {
        let suite = "kasetofon-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var saved = PlaybackSettings()
        saved.audioDeviceUID = "usb-dac-uid"
        defaults.set(try JSONEncoder().encode(saved), forKey: "playbackSettings")

        let connected = OSAllocatedUnfairLock(initialState: false)
        let model = AppModel(defaults: defaults) { uid in
            uid == "usb-dac-uid" && connected.withLock { $0 }
        }

        #expect(model.resolvedOutputDeviceUID() == nil)
        #expect(model.notice == "Saved audio output is disconnected. Using System Default.")
        #expect(model.settings.audioDeviceUID == "usb-dac-uid")

        connected.withLock { $0 = true }
        #expect(model.resolvedOutputDeviceUID() == "usb-dac-uid")
        #expect(model.notice == nil)
        #expect(model.settings.audioDeviceUID == "usb-dac-uid")

        connected.withLock { $0 = false }
        #expect(model.resolvedOutputDeviceUID() == nil)
        #expect(model.notice != nil)

        var systemDefault = model.settings
        systemDefault.audioDeviceUID = nil
        model.apply(systemDefault)
        #expect(model.resolvedOutputDeviceUID() == nil)
        #expect(model.notice == nil)
    }
}
