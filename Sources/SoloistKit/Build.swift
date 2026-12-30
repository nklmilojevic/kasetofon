import Foundation
import Security

public struct SoloistBuild: Sendable, Equatable, Codable {
    public static let lifetime: TimeInterval = 90 * 24 * 60 * 60

    public var version: String
    public var builtAt: Date

    public var expiresAt: Date { builtAt.addingTimeInterval(Self.lifetime) }

    public func daysRemaining(now: Date = Date()) -> Int {
        Int((expiresAt.timeIntervalSince(now) / 86400).rounded(.down))
    }

    public init(version: String, builtAt: Date) {
        self.version = version
        self.builtAt = builtAt
    }

    public init?(versionOutput: String) {
        guard let match = versionOutput.firstMatch(of: /soloist (\S+) build (\d+)/),
              let epoch = TimeInterval(match.2)
        else { return nil }
        self.init(version: String(match.1), builtAt: Date(timeIntervalSince1970: epoch))
    }

    public static func probe(executable: URL) async throws -> SoloistBuild {
        let result = try await runSubprocess(executable, ["--version"])
        guard result.status == 0, let build = SoloistBuild(versionOutput: result.output) else {
            throw SoloistError.unreadableVersion(result.output)
        }
        return build
    }
}

public enum SoloistError: Error, Equatable, LocalizedError {
    case unreadableVersion(String)
    case badSignature(OSStatus)
    case downloadFailed(String)
    case extractFailed(String)
    case executableMissing
    case notInstalled
    case apiKeyMissing
    case apiKeyRejected(String)
    case startFailed(String)
    case expired
    case notConnected

    public var errorDescription: String? {
        switch self {
        case .unreadableVersion(let output): "Could not read the Soloist version: \(output)"
        case .badSignature(let status): "The Soloist download is not signed by Spotify (\(status))."
        case .downloadFailed(let reason): "Downloading Soloist failed: \(reason)"
        case .extractFailed(let reason): "Unpacking Soloist failed: \(reason)"
        case .executableMissing: "The Soloist archive did not contain the soloist executable."
        case .notInstalled: "Soloist is not installed."
        case .apiKeyMissing: "Soloist needs an API key."
        case .apiKeyRejected(let reason): "Soloist did not accept the API key: \(reason)"
        case .startFailed(let reason): "Soloist did not start: \(reason)"
        case .expired: "This Soloist build has expired and must be updated."
        case .notConnected: "Not connected to Soloist."
        }
    }
}

public enum SoloistSignature {
    public static let requirement =
        #"anchor apple generic and identifier "com.spotify.soloist" and certificate leaf[subject.OU] = "2FNC3A47ZF""#

    public static func verify(executable: URL) throws {
        var code: SecStaticCode?
        var status = SecStaticCodeCreateWithPath(executable as CFURL, [], &code)
        guard status == errSecSuccess, let code else { throw SoloistError.badSignature(status) }
        var requirement: SecRequirement?
        status = SecRequirementCreateWithString(Self.requirement as CFString, [], &requirement)
        guard status == errSecSuccess, let requirement else { throw SoloistError.badSignature(status) }
        status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement)
        guard status == errSecSuccess else { throw SoloistError.badSignature(status) }
    }
}
