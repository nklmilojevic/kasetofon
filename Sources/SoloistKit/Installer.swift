import Foundation

public struct InstalledSoloist: Sendable, Equatable {
    public var executable: URL
    public var build: SoloistBuild
}

public struct SoloistInstaller: Sendable {
    public static let archiveURL = URL(string: "https://soloist-builds.spotifycdn.com/soloist_release_osx_arm64.tar.gz")!

    public var root: URL
    public var keptBuilds = 2

    private var buildsDirectory: URL { root.appending(path: "builds") }
    private var currentFile: URL { buildsDirectory.appending(path: "current.json") }

    public init(root: URL) {
        self.root = root
    }

    private func executable(for build: SoloistBuild) -> URL {
        buildsDirectory.appending(path: build.version).appending(path: "soloist")
    }

    public func current() -> InstalledSoloist? {
        guard let data = try? Data(contentsOf: currentFile),
              let build = try? JSONDecoder().decode(SoloistBuild.self, from: data)
        else { return nil }
        let executable = executable(for: build)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return InstalledSoloist(executable: executable, build: build)
    }

    public func installLatest() async throws -> InstalledSoloist {
        let (archive, response) = try await URLSession.shared.download(from: Self.archiveURL)
        defer { try? FileManager.default.removeItem(at: archive) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw SoloistError.downloadFailed("HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        return try await install(archive: archive)
    }

    public func install(archive: URL) async throws -> InstalledSoloist {
        let files = FileManager.default
        let staging = buildsDirectory.appending(path: ".staging-\(UUID().uuidString)")
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }

        let tar = try await runSubprocess(
            URL(filePath: "/usr/bin/tar"), ["-xzf", archive.path, "-C", staging.path]
        )
        guard tar.status == 0 else { throw SoloistError.extractFailed(tar.output) }

        guard let extracted = Self.findExecutable(in: staging) else { throw SoloistError.executableMissing }
        try SoloistSignature.verify(executable: extracted)
        let build = try await SoloistBuild.probe(executable: extracted)
        guard !build.version.isEmpty, !build.version.contains("/"), !build.version.contains("..") else {
            throw SoloistError.unreadableVersion(build.version)
        }

        let destination = buildsDirectory.appending(path: build.version)
        if files.fileExists(atPath: destination.path) {
            try files.removeItem(at: destination)
        }
        try files.moveItem(at: extracted.deletingLastPathComponent(), to: destination)
        try JSONEncoder().encode(build).write(to: currentFile, options: .atomic)
        prune(keeping: build.version)
        return InstalledSoloist(executable: executable(for: build), build: build)
    }

    static func findExecutable(in directory: URL) -> URL? {
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            if isFile, url.lastPathComponent == "soloist" { return url }
        }
        return nil
    }

    private func prune(keeping version: String) {
        let files = FileManager.default
        let directories = (try? files.contentsOfDirectory(
            at: buildsDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        ))?.filter { $0.hasDirectoryPath && !$0.lastPathComponent.hasPrefix(".") } ?? []
        let others = directories
            .filter { $0.lastPathComponent != version }
            .sorted {
                let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lhs > rhs
            }
        for stale in others.dropFirst(max(0, keptBuilds - 1)) {
            try? files.removeItem(at: stale)
        }
    }
}
