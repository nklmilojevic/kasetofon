import LyricsKit

struct SpotifyLyricsProvider: LyricsProvider {
    let session: SessionModel

    func lyrics(for query: LyricsQuery) async throws -> Lyrics? {
        guard let id = query.uri.split(separator: ":").last,
              let found = try await session.lyrics(trackID: String(id)), !found.lines.isEmpty
        else { return nil }
        let source = found.provider.isEmpty ? "Spotify" : "Spotify · \(found.provider)"
        return Lyrics(lines: found.lines.map { LyricLine(startMs: found.isSynced ? $0.startMs : nil, text: $0.text) }, source: source)
    }
}
