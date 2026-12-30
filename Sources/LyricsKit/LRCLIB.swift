import Foundation

public struct LRCLIBProvider: LyricsProvider {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)

    private let fetch: Fetch

    public init(fetch: @escaping Fetch = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }) {
        self.fetch = fetch
    }

    private struct Record: Decodable {
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?
    }

    private func request(_ path: String, _ items: [String: String]) throws -> URLRequest {
        guard var components = URLComponents(string: "https://lrclib.net/api/\(path)") else {
            throw URLError(.badURL)
        }
        components.queryItems = items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("Kasetofon/0.1.0 (https://github.com/nklmilojevic/kasetofon)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        return request
    }

    private func convert(_ record: Record) -> Lyrics? {
        if record.instrumental == true { return Lyrics(lines: [], source: "LRCLIB", isInstrumental: true) }
        if let synced = record.syncedLyrics, !synced.isEmpty {
            let lyrics = Lyrics(lrc: synced, source: "LRCLIB")
            if !lyrics.lines.isEmpty { return lyrics }
        }
        if let plain = record.plainLyrics, !plain.isEmpty { return Lyrics(plain: plain, source: "LRCLIB") }
        return nil
    }

    public func lyrics(for query: LyricsQuery) async throws -> Lyrics? {
        let seconds = (query.durationMs / 1000).rounded()
        let primaryArtist = query.artist.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? query.artist
        let exact = try request("get", [
            "artist_name": primaryArtist, "track_name": query.title, "album_name": query.album,
            "duration": String(Int(seconds)),
        ])
        let (data, status) = try await fetch(exact)
        if status == 200, let record = try? JSONDecoder().decode(Record.self, from: data), let lyrics = convert(record) {
            return lyrics
        }
        guard status == 200 || status == 404 else { throw URLError(.badServerResponse) }

        let (list, searchStatus) = try await fetch(try request("search", ["artist_name": primaryArtist, "track_name": query.title]))
        guard searchStatus == 200 else { throw URLError(.badServerResponse) }
        let records = (try? JSONDecoder().decode([Record].self, from: list)) ?? []
        let close = records.filter { abs(($0.duration ?? 0) - seconds) <= 3 }
        return (close.first { $0.syncedLyrics?.isEmpty == false } ?? close.first).flatMap(convert)
    }
}
