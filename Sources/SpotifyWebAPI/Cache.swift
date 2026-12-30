import CryptoKit
import Foundation

public protocol ResponseCache: Sendable {
    func read(_ key: String) -> (data: Data, storedAt: Date)?
    func write(_ key: String, _ data: Data)
    func clear()
}

public struct DiskResponseCache: ResponseCache {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private func file(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: digest)
    }

    public func read(_ key: String) -> (data: Data, storedAt: Date)? {
        let url = file(key)
        guard let data = try? Data(contentsOf: url),
              let stored = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return nil }
        return (data, stored)
    }

    public func write(_ key: String, _ data: Data) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(key), options: .atomic)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: directory)
    }
}
