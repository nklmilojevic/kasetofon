import Foundation

public enum SpotifyLink: Sendable, Equatable {
    case track(id: String)
    case album(id: String)
    case artist(id: String)
    case playlist(id: String)

    private static let webHosts: Set<String> = ["open.spotify.com", "play.spotify.com", "www.spotify.com"]
    private static let shortHosts: Set<String> = ["spotify.link", "spoti.fi"]
    private static let pathSegmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    private var kind: String {
        switch self {
        case .track: "track"
        case .album: "album"
        case .artist: "artist"
        case .playlist: "playlist"
        }
    }

    public var id: String {
        switch self {
        case .track(let id), .album(let id), .artist(let id), .playlist(let id):
            id
        }
    }

    public var uri: String {
        "spotify:\(kind):\(id)"
    }

    public var webURL: URL {
        let segment = id.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? id
        return URL(string: "https://open.spotify.com/\(kind)/\(segment)")!
    }

    public static func parse(_ input: String) -> SpotifyLink? {
        parse(input, depth: 0)
    }

    public static func parse(_ url: URL) -> SpotifyLink? {
        parse(url, depth: 0)
    }

    public static func isShortLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased()
        else { return false }
        return shortHosts.contains(host)
    }

    public static func resolve(_ input: String, transport: @escaping HTTPTransport = defaultTransport) async -> SpotifyLink? {
        if let direct = parse(input) { return direct }
        guard let url = unwrapShortLinkCandidate(input), isShortLink(url) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10

        guard let (data, response) = try? await transport(request) else { return nil }
        if let finalURL = response.url, let link = parse(finalURL) { return link }
        if let location = response.value(forHTTPHeaderField: "Location") {
            if let link = parse(location) { return link }
            if let resolved = URL(string: location, relativeTo: response.url ?? url)?.absoluteURL,
               let link = parse(resolved) {
                return link
            }
        }
        return extractFromBody(data)
    }

    private static func normalize(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<"), text.hasSuffix(">"), text.count >= 2 {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private static func make(kind: String, id: String) -> SpotifyLink? {
        guard isValidID(id) else { return nil }
        switch kind.lowercased() {
        case "track": return .track(id: id)
        case "album": return .album(id: id)
        case "artist": return .artist(id: id)
        case "playlist": return .playlist(id: id)
        default: return nil
        }
    }

    private static func parse(_ input: String, depth: Int) -> SpotifyLink? {
        guard depth < 4 else { return nil }
        let text = normalize(input)
        guard !text.isEmpty else { return nil }
        if text.lowercased().hasPrefix("spotify:") {
            return parseURI(text)
        }
        guard let url = URL(string: text) else { return nil }
        return parse(url, depth: depth)
    }

    private static func parse(_ url: URL, depth: Int) -> SpotifyLink? {
        guard depth < 4, let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "spotify":
            return parseURI(url.absoluteString)
        case "kasetofon":
            guard let host = url.host?.lowercased() else { return nil }
            let segments = pathSegments(of: url)
            if host == "open" {
                guard segments.isEmpty, let nested = queryItem(named: "url", in: url) else { return nil }
                return parse(nested, depth: depth + 1)
            }
            guard segments.count == 1 else { return nil }
            return make(kind: host, id: segments[0])
        case "http", "https":
            guard let host = url.host?.lowercased(), webHosts.contains(host) else { return nil }
            var slice = pathSegments(of: url)[...]
            while let first = slice.first?.lowercased(),
                  first.hasPrefix("intl-") || first == "embed" || first == "embed-podcast" {
                slice = slice.dropFirst()
            }
            let segments = Array(slice)
            if segments.count == 2 {
                return make(kind: segments[0], id: segments[1])
            }
            if segments.count == 4, segments[0].lowercased() == "user", !segments[1].isEmpty, segments[2].lowercased() == "playlist" {
                return make(kind: "playlist", id: segments[3])
            }
            return nil
        default:
            return nil
        }
    }

    private static func parseURI(_ text: String) -> SpotifyLink? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.first?.lowercased() == "spotify" else { return nil }
        if parts.count == 3 {
            return make(kind: parts[1], id: parts[2])
        }
        if parts.count == 5, parts[1].lowercased() == "user", !parts[2].isEmpty, parts[3].lowercased() == "playlist" {
            return make(kind: "playlist", id: parts[4])
        }
        return nil
    }

    private static func pathSegments(of url: URL) -> [String] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [] }
        return components.path.split(separator: "/").map(String.init)
    }

    private static func queryItem(named name: String, in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first { $0.name == name }?
            .value
    }

    private static func unwrapShortLinkCandidate(_ input: String) -> URL? {
        var current = normalize(input)
        for _ in 0..<4 {
            guard !current.isEmpty, let url = URL(string: current) else { return nil }
            if url.scheme?.lowercased() == "kasetofon",
               url.host?.lowercased() == "open",
               pathSegments(of: url).isEmpty,
               let nested = queryItem(named: "url", in: url) {
                current = normalize(nested)
                continue
            }
            return url
        }
        return nil
    }

    private static func extractFromBody(_ data: Data) -> SpotifyLink? {
        guard let body = String(data: data, encoding: .utf8), !body.isEmpty else { return nil }
        let pattern = #/https://open\.spotify\.com/[A-Za-z0-9/_%.~-]+|spotify:(?:track|album|artist|playlist):[A-Za-z0-9]+/#
        for match in body.matches(of: pattern) {
            if let link = parse(String(match.0)) {
                return link
            }
        }
        return nil
    }
}
