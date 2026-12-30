import Foundation
import Testing
@testable import SoloistKit

@Suite struct CommandEncoding {
    @Test func plainCommand() {
        #expect(SoloistCommand.pause.json == #"{"command":"pause","type":"command"}"#)
    }

    @Test func playWithURI() {
        #expect(
            SoloistCommand.play(uri: "spotify:track:abc").json
                == #"{"command":"play","type":"command","uri":"spotify:track:abc"}"#
        )
    }

    @Test func resumeOmitsURI() {
        #expect(SoloistCommand.play().json == #"{"command":"play","type":"command"}"#)
    }

    @Test func seekAndVolumeAreClamped() {
        #expect(SoloistCommand.seek(positionMs: -5).json == #"{"command":"seek","position_ms":0,"type":"command"}"#)
        #expect(SoloistCommand.setVolume(140).json == #"{"command":"set_volume","type":"command","volume":100}"#)
    }

    @Test func repeatModeExpandsToTwoCommandsInDocumentedOrder() {
        #expect(SoloistCommand.setRepeat(.off) == [.setRepeatTrack(false), .setRepeatContext(false)])
        #expect(SoloistCommand.setRepeat(.context) == [.setRepeatTrack(false), .setRepeatContext(true)])
        #expect(SoloistCommand.setRepeat(.track) == [.setRepeatContext(false), .setRepeatTrack(true)])
    }

    @Test func queueLimitOmittedWhenZero() {
        #expect(SoloistCommand.getQueue().json == #"{"command":"get_queue","type":"command"}"#)
        #expect(SoloistCommand.getQueue(limit: 10).json == #"{"command":"get_queue","limit":10,"type":"command"}"#)
    }
}

@Suite struct EventDecoding {
    static let track = """
    {"uri":"spotify:track:t1","entity_type":"track","decorations":{
      "identity":{"name":"Song"},
      "visual_identity":{"cover":[
        {"url":"https://i.scdn.co/image/s","size":"small"},
        {"url":"https://i.scdn.co/image/x","size":"xlarge"}]},
      "parent":{"entity":{"uri":"spotify:album:a1","entity_type":"album","decorations":{"identity":{"name":"Album"}}}},
      "creators":[{"entity":{"uri":"spotify:artist:r1","entity_type":"artist","decorations":{"identity":{"name":"One"}}}},
                  {"uri":"spotify:artist:r2","entity_type":"artist","decorations":{"identity":{"name":"Two"}}}],
      "playback":{"duration_ms":215000,"content_ratings":["explicit"]}}}
    """

    @Test func authState() throws {
        let event = try SoloistEvent(json: #"{"type":"auth_state","logged_in":true,"is_active":false,"device_name":"Mac"}"#)
        #expect(event == .authState(AuthState(loggedIn: true, isActive: false, deviceName: "Mac")))
    }

    @Test func playbackStateWithLosslessQuality() throws {
        let json = """
        {"type":"playback_state","status":"playing",
         "audio_quality":{"tier":"lossless","source_bit_depth":24},
         "item":\(Self.track),
         "context":{"uri":"spotify:playlist:p1","entity_type":"playlist","decorations":{}},
         "position":{"position_ms":1000,"timestamp_ms":1700000000000,"speed":1.0},
         "volume":42,"is_active":true,
         "options":{"shuffle":true,"repeat":"context","playback_speed":1.0,"modes":{"context_enhancement":"NONE"}},
         "available_actions":{"pause":{},"seek":{},"seek_forward":{"step_ms":15000}}}
        """
        guard case .playbackState(let state) = try SoloistEvent(json: json) else {
            Issue.record("expected playback_state")
            return
        }
        #expect(state.status == .playing)
        #expect(state.audioQuality == AudioQuality(tier: .lossless, sourceBitDepth: 24))
        #expect(state.item?.name == "Song")
        #expect(state.item?.parent?.name == "Album")
        #expect(state.item?.creatorNames == "One, Two")
        #expect(state.item?.durationMs == 215000)
        #expect(state.item?.isExplicit == true)
        #expect(state.context?.type == .playlist)
        #expect(state.volume == 42)
        #expect(state.options == PlaybackOptions(shuffle: true, repeatMode: .context))
        #expect(state.availableActions == ["pause", "seek", "seek_forward"])
    }

    @Test func idleStateHasNoItem() throws {
        let json = #"{"type":"playback_state","status":"idle","audio_quality":{"tier":"unknown","source_bit_depth":null},"item":{"uri":"","entity_type":"","decorations":{}},"volume":40}"#
        guard case .playbackState(let state) = try SoloistEvent(json: json) else {
            Issue.record("expected playback_state")
            return
        }
        #expect(state.item == nil)
        #expect(state.audioQuality.sourceBitDepth == nil)
    }

    @Test func coverPicksSmallestAtLeastRequestedSize() throws {
        let entity = try JSONDecoder().decode(Entity.self, from: Data(Self.track.utf8))
        #expect(entity.cover(atLeast: .small)?.lastPathComponent == "s")
        #expect(entity.cover(atLeast: .large)?.lastPathComponent == "x")
    }

    @Test func positionInterpolates() throws {
        guard case .positionSync(let position) = try SoloistEvent(
            json: #"{"type":"position_sync","position":{"position_ms":5000,"timestamp_ms":1000,"speed":1.0}}"#
        ) else {
            Issue.record("expected position_sync")
            return
        }
        #expect(position.positionMs(atEpochMs: 3500) == 7500)
        let paused = PlaybackPosition(positionMs: 5000, timestampMs: 1000, speed: 0)
        #expect(paused.positionMs(atEpochMs: 99999) == 5000)
    }

    @Test func queue() throws {
        let json = """
        {"type":"queue_changed","previous":[],
         "upcoming":[{"uid":"u1","source":"queue","item":\(Self.track)},
                     {"uid":"u2","source":"autoplay","item":\(Self.track)}]}
        """
        guard case .queueChanged(let queue) = try SoloistEvent(json: json) else {
            Issue.record("expected queue_changed")
            return
        }
        #expect(queue.previous.isEmpty)
        #expect(queue.upcoming.map(\.source) == [.queue, .autoplay])
    }

    @Test func smallEvents() throws {
        #expect(try SoloistEvent(json: #"{"type":"playback_changed","status":"paused"}"#) == .playbackChanged(.paused))
        #expect(try SoloistEvent(json: #"{"type":"volume_changed","volume":42}"#) == .volumeChanged(42))
        #expect(
            try SoloistEvent(json: #"{"type":"device_changed","is_active":true,"device_name":"Mac"}"#)
                == .deviceChanged(isActive: true, deviceName: "Mac")
        )
        #expect(try SoloistEvent(json: #"{"type":"command_result","command":"pause"}"#) == .commandResult(command: "pause"))
        #expect(
            try SoloistEvent(json: #"{"type":"error","message":"command requires authentication"}"#)
                == .error(message: "command requires authentication")
        )
    }

    @Test func unknownTypesAndEnumValuesDoNotThrow() throws {
        #expect(try SoloistEvent(json: #"{"type":"something_new","x":1}"#) == .unknown(type: "something_new"))
        #expect(try SoloistEvent(json: #"{"type":"playback_changed","status":"warping"}"#) == .playbackChanged(.idle))
    }

    @Test func malformedFrameThrows() {
        #expect(throws: (any Error).self) { try SoloistEvent(json: "not json") }
        #expect(throws: (any Error).self) { try SoloistEvent(json: #"{"no_type":1}"#) }
    }
}
