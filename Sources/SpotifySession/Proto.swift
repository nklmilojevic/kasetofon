import Foundation

public struct ProtoWriter {
    public private(set) var data = Data()

    public init() {}

    private mutating func varint(_ value: UInt64) {
        var value = value
        while value >= 0x80 {
            data.append(UInt8(value & 0x7F) | 0x80)
            value >>= 7
        }
        data.append(UInt8(value))
    }

    private mutating func tag(_ field: Int, _ wireType: UInt64) {
        varint(UInt64(field) << 3 | wireType)
    }

    public mutating func uint(_ field: Int, _ value: UInt64, omitZero: Bool = true) {
        guard !omitZero || value != 0 else { return }
        tag(field, 0)
        varint(value)
    }

    public mutating func int(_ field: Int, _ value: Int64) {
        uint(field, UInt64(bitPattern: value))
    }

    public mutating func bool(_ field: Int, _ value: Bool) {
        uint(field, value ? 1 : 0)
    }

    public mutating func double(_ field: Int, _ value: Double) {
        tag(field, 1)
        withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
    }

    public mutating func bytes(_ field: Int, _ value: Data) {
        tag(field, 2)
        varint(UInt64(value.count))
        data.append(value)
    }

    public mutating func string(_ field: Int, _ value: String) {
        guard !value.isEmpty else { return }
        bytes(field, Data(value.utf8))
    }

    public mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
        var nested = ProtoWriter()
        build(&nested)
        bytes(field, nested.data)
    }
}

public struct ProtoField: Equatable, Sendable {
    public var number: Int
    public var value: UInt64
    public var bytes: Data

    public var string: String { String(decoding: bytes, as: UTF8.self) }
    public var fields: [ProtoField] { (try? ProtoReader.fields(bytes)) ?? [] }
}

public enum ProtoError: Error, Equatable {
    case truncated
    case unsupportedWireType(UInt64)
}

public enum ProtoReader {
    public static func fields(_ data: Data) throws -> [ProtoField] {
        let bytes = [UInt8](data)
        var index = 0
        func varint() throws -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                guard index < bytes.count, shift < 64 else { throw ProtoError.truncated }
                let byte = bytes[index]
                index += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
        }
        func take(_ count: Int) throws -> Data {
            guard count >= 0, index + count <= bytes.count else { throw ProtoError.truncated }
            defer { index += count }
            return Data(bytes[index..<index + count])
        }
        var fields: [ProtoField] = []
        while index < bytes.count {
            let key = try varint()
            let number = Int(key >> 3)
            switch key & 7 {
            case 0: fields.append(ProtoField(number: number, value: try varint(), bytes: Data()))
            case 1:
                let raw = try take(8)
                fields.append(ProtoField(number: number, value: raw.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }, bytes: raw))
            case 2:
                guard let length = Int(exactly: try varint()) else { throw ProtoError.truncated }
                fields.append(ProtoField(number: number, value: 0, bytes: try take(length)))
            case 5:
                let raw = try take(4)
                fields.append(ProtoField(number: number, value: UInt64(raw.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }), bytes: raw))
            case let other: throw ProtoError.unsupportedWireType(other)
            }
        }
        return fields
    }
}

extension [ProtoField] {
    public func first(_ number: Int) -> ProtoField? { first { $0.number == number } }
    public func all(_ number: Int) -> [ProtoField] { filter { $0.number == number } }
}
