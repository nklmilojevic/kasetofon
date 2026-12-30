import Foundation
import Testing
import SoloistKit
@testable import PlayerCore

@Suite struct PlayerStateReducer {
    func playing(_ quality: String = #"{"tier":"lossless","source_bit_depth":24}"#) throws -> SessionEvent {
        .soloist(try SoloistEvent(json: """
        {"type":"playback_state","status":"playing","audio_quality":\(quality),
         "item":{"uri":"spotify:track:t1","entity_type":"track","decorations":{"identity":{"name":"Song"},"playback":{"duration_ms":10000}}},
         "position":{"position_ms":2000,"timestamp_ms":1000000,"speed":1.0},"volume":55,"is_active":true,
         "options":{"shuffle":false,"repeat":"off"}}
        """))
    }

    @Test func playbackStatePopulatesEverything() throws {
        var state = PlayerState()
        state.apply(try playing())
        #expect(state.isPlaying)
        #expect(state.item?.name == "Song")
        #expect(state.volume == 55)
        #expect(state.qualityLabel == "Lossless 24-bit")
    }

    @Test func positionAdvancesAndClampsToDuration() throws {
        var state = PlayerState()
        state.apply(try playing())
        #expect(state.positionMs(at: Date(timeIntervalSince1970: 1003)) == 5000)
        #expect(state.positionMs(at: Date(timeIntervalSince1970: 5000)) == 10000)
    }

    @Test func newTrackClearsQualityUntilReported() throws {
        var state = PlayerState()
        state.apply(try playing())
        state.apply(.soloist(.trackChanged(Entity(uri: "spotify:track:t2", type: .track, name: "Next"))))
        #expect(state.qualityLabel == nil)
        state.apply(.soloist(.trackChanged(Entity(uri: "spotify:track:t2", type: .track, name: "Next"))))
        state.apply(try playing(#"{"tier":"very_high","source_bit_depth":null}"#))
        #expect(state.qualityLabel == "Very high")
    }

    @Test func logoutClearsPlayback() throws {
        var state = PlayerState()
        state.apply(.soloist(.authState(AuthState(loggedIn: true, isActive: true, deviceName: "Mac"))))
        state.apply(try playing())
        state.apply(.soloist(.authState(AuthState(loggedIn: false, isActive: false, deviceName: "Mac"))))
        #expect(!state.isPaired)
        #expect(state.item == nil)
        #expect(!state.isPlaying)
    }

    @Test func daemonRestartFreezesPosition() throws {
        var state = PlayerState()
        state.apply(.status(.running))
        state.apply(try playing())
        state.apply(.status(.restarting(afterSeconds: 2)))
        #expect(!state.isPlaying)
        #expect(state.position.speed == 0)
        #expect(state.session == .restarting(afterSeconds: 2))
    }

    @Test func errorsAreKeptUntilNextSuccess() {
        var state = PlayerState()
        state.apply(.soloist(.error(message: "command requires authentication")))
        #expect(state.lastError == "command requires authentication")
        state.apply(.soloist(.commandResult(command: "pause")))
        #expect(state.lastError == nil)
    }
}
