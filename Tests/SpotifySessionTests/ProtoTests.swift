import Foundation
import Testing
@testable import SpotifySession

@Suite struct Proto {
    @Test func encodesKnownVector() {
        var writer = ProtoWriter()
        writer.uint(1, 150)
        writer.string(2, "testing")
        #expect([UInt8](writer.data) == [0x08, 0x96, 0x01, 0x12, 0x07, 0x74, 0x65, 0x73, 0x74, 0x69, 0x6E, 0x67])
    }

    @Test func defaultsAreOmittedButMessagesAreKept() {
        var writer = ProtoWriter()
        writer.bool(1, false)
        writer.uint(2, 0)
        writer.string(3, "")
        writer.message(4) { _ in }
        #expect([UInt8](writer.data) == [0x22, 0x00])
    }

    @Test func explicitZeroIsEncodedWhenRequested() throws {
        var writer = ProtoWriter()
        writer.uint(1, 0, omitZero: false)
        writer.uint(3, 0, omitZero: false)
        #expect([UInt8](writer.data) == [0x08, 0x00, 0x18, 0x00])
        let fields = try ProtoReader.fields(writer.data)
        #expect(fields.first(1)?.value == 0)
        #expect(fields.first(3)?.value == 0)
    }

    @Test func roundTripsNestedMessages() throws {
        var writer = ProtoWriter()
        writer.string(2, "active-id")
        writer.message(4) { entry in
            entry.string(1, "device-1")
            entry.message(2) { info in
                info.uint(2, 32768)
                info.string(3, "Sonos Move")
                info.int(7, 4)
            }
        }
        writer.double(9, 1.0)
        let fields = try ProtoReader.fields(writer.data)
        #expect(fields.first(2)?.string == "active-id")
        let info = fields.first(4)?.fields.first(2)?.fields
        #expect(info?.first(3)?.string == "Sonos Move")
        #expect(info?.first(2)?.value == 32768)
        #expect(info?.first(7)?.value == 4)
        #expect(fields.first(9)?.value == (1.0).bitPattern)
    }

    @Test func truncatedInputThrows() {
        #expect(throws: ProtoError.truncated) { try ProtoReader.fields(Data([0x12, 0x07, 0x74])) }
    }

    @Test func oversizedLengthVarintThrowsInsteadOfTrapping() {
        let hugeLength = Data([0x0A, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01])
        #expect(throws: ProtoError.truncated) { try ProtoReader.fields(hugeLength) }
    }
}
