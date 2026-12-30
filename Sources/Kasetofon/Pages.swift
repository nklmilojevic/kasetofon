import AppKit
import SpotifySession
import SpotifyWebAPI

@MainActor
enum Pages {
    static func home(_ context: AppContext) -> NSViewController {
        guard context.library.isSignedIn else {
            if context.library.isRestoring {
                let page = PageViewController(context: context, heading: "Home")
                page.loadViewIfNeeded()
                page.setLoading()
                return page
            }
            return SessionIntroViewController(context: context, purpose: .welcome)
        }
        return HomeViewController(context: context)
    }

    static func madeForYou(_ context: AppContext) -> NSViewController {
        guard context.session.isSignedIn else { return SessionIntroViewController(context: context, purpose: .extras) }
        return MadeForYouViewController(context: context)
    }

    static func albums(_ context: AppContext) -> NSViewController {
        PageViewController(context: context, heading: "Albums", removesUnsavedItems: true) { [library = context.library] source in
            let albums = try await source.libraryAlbums(limit: 500)
            await MainActor.run { library.markSaved(albums.map(\.uri)) }
            return [PageSection(title: nil, kind: .grid, items: albums.map { .card(GridEntry($0)) })]
        }
    }

    static func artists(_ context: AppContext) -> NSViewController {
        PageViewController(context: context, heading: "Artists", removesUnsavedItems: true) { [library = context.library] source in
            let artists = try await source.libraryArtists()
            await MainActor.run { library.markSaved(artists.map(\.uri)) }
            return [PageSection(title: nil, kind: .grid, items: artists.map { .card(GridEntry($0)) })]
        }
    }

    static func artist(_ artist: ArtistRef, _ context: AppContext) -> NSViewController {
        weak var weakPage: PageViewController?
        let page = PageViewController(context: context, heading: artist.name, artist: artist) { source in
            let detail = try await source.artistDetail(id: artist.id)
            if !detail.artist.name.isEmpty {
                weakPage?.setHeading(detail.artist.name)
            }
            return [
                PageSection(title: "Popular", kind: .tracks, items: detail.popular.prefix(5).map { .track($0) }),
                PageSection(title: "Albums", kind: .grid, items: detail.albums.map { .card(GridEntry($0)) }),
                PageSection(title: "Singles and EPs", kind: .shelf, items: detail.singles.map { .card(GridEntry($0)) }),
            ]
        }
        weakPage = page
        return page
    }

    static func sections(for results: SearchResults, query: String) -> [PageSection] {
        let tracks = results.tracks?.items ?? []
        let artists = results.artists?.items ?? []
        let albums = results.albums?.items ?? []
        let playlists = results.playlists?.items ?? []
        let needle = query.lowercased()
        var top: GridEntry?
        if let artist = artists.first(where: { $0.name.lowercased().hasPrefix(needle) }) ?? artists.first(where: { $0.name.lowercased().contains(needle) }) {
            top = GridEntry(artist)
        } else if let album = albums.first(where: { $0.name.lowercased().hasPrefix(needle) }) {
            top = GridEntry(album)
            top?.subtitle = ["Album", album.artistNames].filter { !$0.isEmpty }.joined(separator: " · ")
        } else if let track = tracks.first, let album = track.album {
            top = GridEntry(album)
            top?.subtitle = ["Album", album.artists == nil ? track.artistNames : album.artistNames].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return [
            PageSection(title: "Top Result", kind: .hero, items: top.map { [.card($0)] } ?? []),
            PageSection(title: "Songs", kind: .tracks, items: tracks.map { .track($0) }),
            PageSection(title: "Artists", kind: .shelf, items: artists.map { .card(GridEntry($0)) }),
            PageSection(title: "Albums", kind: .shelf, items: albums.map { .card(GridEntry($0)) }),
            PageSection(title: "Playlists", kind: .shelf, items: playlists.map { .card(GridEntry($0)) }),
        ]
    }
}

final class HomeViewController: NSViewController, ReloadablePage {
    private let context: AppContext
    private let page: PageViewController
    private var recentAlbums: [AlbumRef] = []
    private var savedAlbums: [AlbumRef] = []
    private var isLoading = true
    private var loadError: String?
    nonisolated(unsafe) private var loadTask: Task<Void, Never>?

    init(context: AppContext) {
        self.context = context
        page = PageViewController(context: context, heading: "Home")
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        loadTask?.cancel()
    }

    override func loadView() {
        view = NSView()
        addChild(page)
        page.onRetry = { [weak self] in self?.reloadContent() }
        page.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(page.view)
        NSLayoutConstraint.activate([
            page.view.topAnchor.constraint(equalTo: view.topAnchor),
            page.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            page.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.render() }
        reloadContent()
    }

    private func refreshSessionContent() async {
        guard context.session.isSignedIn else { return }
        async let releases: Void = context.session.loadNewReleases()
        if context.session.madeForYou.isEmpty && !context.session.isLoadingMadeForYou {
            await context.session.loadMadeForYou()
        }
        _ = await releases
    }

    func reloadContent() {
        loadTask?.cancel()
        isLoading = true
        loadError = nil
        render()
        loadTask = Task { [weak self] in
            guard let self else { return }
            async let refreshSession: Void = self.refreshSessionContent()
            var fetchedRecent: [AlbumRef] = []
            var fetchedSaved: [AlbumRef] = []
            let ok = await self.context.library.attempt { source in
                async let recent = Result { try await source.recentTracks() }
                async let albums = Result { try await source.libraryAlbums(limit: 20) }
                var seen = Set<String>()
                fetchedRecent = ((try? await recent.get()) ?? []).compactMap(\.album).filter { seen.insert($0.id).inserted }
                fetchedSaved = (try? await albums.get()) ?? []
                if fetchedRecent.isEmpty, fetchedSaved.isEmpty {
                    _ = try await recent.get()
                    _ = try await albums.get()
                }
            }
            guard !Task.isCancelled else { return }
            self.recentAlbums = fetchedRecent
            self.savedAlbums = fetchedSaved
            self.isLoading = false
            self.loadError = ok ? nil : (self.context.library.error ?? "Could not load Home.")
            self.render()
            _ = await refreshSession
        }
    }

    private func render() {
        let playlists = Array(context.library.playlists.prefix(20))
        let made = context.session.madeForYou
        let releases = context.session.newReleases
        let sections = [
            PageSection(title: "Made for You", kind: .shelf, items: made.map { .card(GridEntry($0)) }),
            PageSection(title: "New Releases", kind: .shelf, items: releases.map { .card(GridEntry($0)) }),
            PageSection(title: "Recently Played", kind: .shelf, items: recentAlbums.map { .card(GridEntry($0)) }),
            PageSection(title: "Your Playlists", kind: .shelf, items: playlists.map { .card(GridEntry($0)) }),
            PageSection(title: "Albums", kind: .shelf, items: savedAlbums.map { .card(GridEntry($0)) }),
        ]
        if isLoading && sections.allSatisfy({ $0.items.isEmpty }) {
            page.setLoading()
        } else {
            page.setSections(
                sections,
                emptyMessage: loadError ?? "Nothing here yet.",
                canRetry: loadError != nil
            )
        }
    }
}

final class MadeForYouViewController: NSViewController, ReloadablePage {
    private let context: AppContext
    private let page: PageViewController

    init(context: AppContext) {
        self.context = context
        page = PageViewController(context: context, heading: "Made for You")
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        addChild(page)
        page.onRetry = { [weak self] in self?.reloadContent() }
        page.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(page.view)
        NSLayoutConstraint.activate([
            page.view.topAnchor.constraint(equalTo: view.topAnchor),
            page.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            page.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.render() }
    }

    func reloadContent() {
        Task { await context.session.loadMadeForYou() }
    }

    private func render() {
        let playlists = context.session.madeForYou
        let loading = context.session.isLoadingMadeForYou
        let error = context.session.error
        if playlists.isEmpty && loading {
            page.setLoading()
        } else {
            page.setSections(
                [PageSection(title: nil, kind: .grid, items: playlists.map { .card(GridEntry($0)) })],
                emptyMessage: error ?? "Spotify has nothing here for you yet.",
                canRetry: error != nil || playlists.isEmpty
            )
        }
    }
}

final class SearchViewController: NSViewController, ReloadablePage {
    private let context: AppContext
    private let page: PageViewController
    private var lastQuery: String?
    nonisolated(unsafe) private var pending: Task<Void, Never>?

    init(context: AppContext) {
        self.context = context
        page = PageViewController(context: context, heading: nil)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        pending?.cancel()
    }

    override func loadView() {
        view = NSView()
        addChild(page)
        page.onRetry = { [weak self] in self?.reloadContent() }
        page.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(page.view)
        NSLayoutConstraint.activate([
            page.view.topAnchor.constraint(equalTo: view.topAnchor),
            page.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            page.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.queryChanged() }
    }

    func reloadContent() {
        lastQuery = nil
        queryChanged()
    }

    private func queryChanged() {
        let query = context.navigator.query.trimmingCharacters(in: .whitespaces)
        guard query != lastQuery else { return }
        lastQuery = query
        pending?.cancel()
        guard !query.isEmpty else {
            return page.setSections([], emptyMessage: "Search for songs, artists, albums and playlists.")
        }
        page.setLoading()
        pending = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            var results: SearchResults?
            let ok = await self.context.library.attempt { results = try await $0.find(query) }
            guard !Task.isCancelled else { return }
            let sections = results.map { Pages.sections(for: $0, query: query) } ?? []
            self.page.setSections(
                sections,
                emptyMessage: ok ? "No results for “\(query)”." : (self.context.library.error ?? "Search is not available right now."),
                canRetry: !ok
            )
        }
    }
}
