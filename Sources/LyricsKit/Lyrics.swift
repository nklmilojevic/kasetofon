import Foundation

public struct LyricLine: Sendable, Equatable {
    public var startMs: Double?
    public var text: String

    public init(startMs: Double?, text: String) {
        self.startMs = startMs
        self.text = text
    }
}

public struct Lyrics: Sendable, Equatable {
    public var lines: [LyricLine]
    public var source: String
    public var isInstrumental = false

    public var isSynced: Bool { lines.contains { $0.startMs != nil } }

    public init(lines: [LyricLine], source: String, isInstrumental: Bool = false) {
        self.lines = lines
        self.source = source
        self.isInstrumental = isInstrumental
    }

    public init(lrc: String, source: String) {
        var lines: [LyricLine] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw)
            var stamps: [Double] = []
            while let match = rest.prefixMatch(of: /\[(\d+):(\d+(?:[.:]\d+)?)\]/) {
                let seconds = Double(match.2.replacingOccurrences(of: ":", with: ".")) ?? 0
                stamps.append(((Double(match.1) ?? 0) * 60 + seconds) * 1000)
                rest = rest[match.range.upperBound...]
            }
            guard !stamps.isEmpty else { continue }
            let text = rest.trimmingCharacters(in: .whitespaces)
            lines += stamps.map { LyricLine(startMs: $0, text: text) }
        }
        self.init(lines: lines.sorted { ($0.startMs ?? 0) < ($1.startMs ?? 0) }, source: source)
    }

    public init(plain: String, source: String) {
        let lines = plain.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { LyricLine(startMs: nil, text: $0.trimmingCharacters(in: .whitespaces)) }
        self.init(lines: lines, source: source)
    }

    public func lineIndex(atMs position: Double) -> Int? {
        guard isSynced else { return nil }
        return lines.lastIndex { ($0.startMs ?? .infinity) <= position }
    }
}

public struct LyricsQuery: Sendable, Hashable {
    public var uri: String
    public var title: String
    public var artist: String
    public var album: String
    public var durationMs: Double

    public init(uri: String, title: String, artist: String, album: String, durationMs: Double) {
        self.uri = uri
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
    }
}

public protocol LyricsProvider: Sendable {
    func lyrics(for query: LyricsQuery) async throws -> Lyrics?
}

public actor LyricsService {
    private let providers: [any LyricsProvider]
    private var cache: [String: Lyrics?] = [:]

    public init(providers: [any LyricsProvider]) {
        self.providers = providers
    }

    public func clearMisses() {
        cache = cache.filter { $0.value != nil }
    }

    public func lyrics(for query: LyricsQuery) async -> Lyrics? {
        if let cached = cache[query.uri] { return cached }
        var found: Lyrics?
        var failed = false
        for provider in providers {
            do {
                if let lyrics = try await provider.lyrics(for: query) {
                    found = lyrics
                    break
                }
            } catch {
                failed = true
            }
        }
        if found != nil || !failed {
            if cache.count >= 500 { cache.removeAll(keepingCapacity: true) }
            cache[query.uri] = found
        }
        return found
    }
}
