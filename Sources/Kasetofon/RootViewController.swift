import AppKit
import PlayerCore
import SpotifyWebAPI

final class RootViewController: NSViewController, NSMenuItemValidation, NSToolbarItemValidation {
    private let context: AppContext
    private let content = NSView()
    private var playerBar: PlayerBarView?
    private var current: NSViewController?
    private var shownPhaseIsReady: Bool?
    private var split: BrowserSplitViewController?
    private let toast = ToastView()
    private var toastCenterX: NSLayoutConstraint?
    private var lastErrors: [String?] = []
    private var lastModelNotice: String?
    private var lastLibraryNoticeID = 0
    nonisolated(unsafe) private var keyMonitor: Any?

    init(context: AppContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    override func loadView() {
        view = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        toast.translatesAutoresizingMaskIntoConstraints = false

        if #available(macOS 26.0, *) {
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: view.topAnchor),
                content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            view.addSubview(toast)
            let centerX = toast.centerXAnchor.constraint(equalTo: view.centerXAnchor)
            toastCenterX = centerX
            NSLayoutConstraint.activate([
                centerX,
                toast.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -86),
            ])
        } else {
            let playerBar = PlayerBarView(context: context)
            self.playerBar = playerBar
            playerBar.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(playerBar)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: view.topAnchor),
                content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                content.bottomAnchor.constraint(equalTo: playerBar.topAnchor),
                playerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                playerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                playerBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                playerBar.heightAnchor.constraint(equalToConstant: 68),
            ])
            view.addSubview(toast)
            let centerX = toast.centerXAnchor.constraint(equalTo: view.centerXAnchor)
            toastCenterX = centerX
            NSLayoutConstraint.activate([
                centerX,
                toast.bottomAnchor.constraint(equalTo: playerBar.topAnchor, constant: -14),
            ])
        }
    }

    private func renderErrors() {
        let errors = [context.library.error, context.spotify.error, context.session.error, context.model.player.state.lastError]
        defer { lastErrors = errors }
        guard context.model.phase == .ready else { return }
        for (index, error) in errors.enumerated() {
            if let error, lastErrors.indices.contains(index) ? lastErrors[index] != error : true {
                toast.show(error)
                return
            }
        }
    }

    private func renderNotices() {
        let modelNotice = context.model.notice
        let libraryNoticeID = context.library.noticeID
        let libraryNotice = context.library.notice
        let isReady = context.model.phase == .ready
        if libraryNoticeID != lastLibraryNoticeID {
            lastLibraryNoticeID = libraryNoticeID
            if isReady, let libraryNotice {
                toast.show(libraryNotice)
                return
            }
        }
        guard isReady else { return }
        if modelNotice != lastModelNotice {
            lastModelNotice = modelNotice
            if let modelNotice {
                toast.show(modelNotice)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.render() }
        track { [weak self] in self?.renderErrors() }
        track { [weak self] in self?.renderNotices() }
        track { [weak self] in self?.consumePendingLink() }
        installShortcuts()
    }

    private func consumePendingLink() {
        guard context.model.phase == .ready,
              context.library.isSignedIn,
              let link = context.navigator.pendingLink
        else { return }
        context.navigator.pendingLink = nil
        context.openSpotifyLink(link)
    }

    private func render() {
        let isReady = context.model.phase == .ready
        playerBar?.isHidden = !isReady
        view.window?.toolbar?.isVisible = isReady
        guard isReady != shownPhaseIsReady else { return }
        shownPhaseIsReady = isReady
        if isReady {
            let split = BrowserSplitViewController(context: context)
            self.split = split
            show(split)
            if #available(macOS 26.0, *), split.detail.view.isDescendant(of: view) {
                updateToastCenterX(to: split.detail.view.centerXAnchor)
            }
        } else {
            split = nil
            updateToastCenterX(to: view.centerXAnchor)
            show(SetupViewController(model: context.model))
        }
    }

    private func updateToastCenterX(to anchor: NSLayoutXAxisAnchor) {
        toastCenterX?.isActive = false
        let constraint = toast.centerXAnchor.constraint(equalTo: anchor)
        constraint.isActive = true
        toastCenterX = constraint
    }

    private func show(_ controller: NSViewController) {
        current?.view.removeFromSuperview()
        current?.removeFromParent()
        addChild(controller)
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(controller.view)
        NSLayoutConstraint.activate([
            controller.view.topAnchor.constraint(equalTo: content.topAnchor),
            controller.view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            controller.view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        current = controller
    }

    @objc func togglePlayPause(_ sender: Any?) { context.router.togglePlayPause() }
    @objc func nextTrack(_ sender: Any?) { context.router.next() }
    @objc func previousTrack(_ sender: Any?) { context.router.previous() }
    @objc func volumeUp(_ sender: Any?) { context.router.setVolume(min(100, context.router.nowPlaying.volume + 10)) }
    @objc func volumeDown(_ sender: Any?) { context.router.setVolume(max(0, context.router.nowPlaying.volume - 10)) }
    @objc func toggleShuffle(_ sender: Any?) { context.router.toggleShuffle() }
    @objc func cycleRepeat(_ sender: Any?) { context.router.cycleRepeat() }
    @objc func toggleLikeCurrent(_ sender: Any?) {
        guard context.library.isSignedIn,
              let uri = context.router.nowPlaying.uri,
              uri.hasPrefix("spotify:track:")
        else { return }
        context.library.toggleSaved(uri)
    }
    @objc func goBack(_ sender: Any?) { context.navigator.back() }
    @objc func goForward(_ sender: Any?) { context.navigator.forward() }
    @objc func reloadPage(_ sender: Any?) { split?.detail.reload() }
    @objc func focusSearch(_ sender: Any?) { split?.sidebar.focusSearch() }
    @objc func togglePanel(_ sender: Any?) { split?.togglePanel() }

    @objc func newPlaylist(_ sender: Any?) {
        guard context.model.phase == .ready, context.library.isSignedIn,
              let result = PlaylistDialogs.promptCreate()
        else { return }
        Task {
            if let created = await context.library.createPlaylist(
                name: result.name, description: result.description, isPublic: result.isPublic
            ) {
                context.navigator.go(.playlist(created))
            }
        }
    }

    @objc func openLink(_ sender: Any?) {
        guard context.model.phase == .ready, context.library.isSignedIn else { return }
        let initial: String? = {
            guard let pasted = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !pasted.isEmpty
            else { return nil }
            if SpotifyLink.parse(pasted) != nil { return pasted }
            if let url = URL(string: pasted), SpotifyLink.isShortLink(url) { return pasted }
            return nil
        }()
        guard let input = PlaylistDialogs.promptOpenLink(initial: initial) else { return }
        context.openSpotifyLink(input)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let ready = context.model.phase == .ready
        let editingText = view.window?.firstResponder is NSText
        switch menuItem.action {
        case #selector(togglePlayPause(_:)): return ready
        case #selector(nextTrack(_:)), #selector(previousTrack(_:)): return ready && !editingText
        case #selector(volumeUp(_:)), #selector(volumeDown(_:)): return ready
        case #selector(toggleShuffle(_:)):
            menuItem.state = context.router.nowPlaying.shuffle ? .on : .off
            return ready
        case #selector(cycleRepeat(_:)):
            menuItem.title = switch context.router.nowPlaying.repeatMode {
            case .off: "Repeat: Off"
            case .context: "Repeat: All"
            case .track: "Repeat: One"
            }
            return ready
        case #selector(toggleLikeCurrent(_:)):
            let uri = context.router.nowPlaying.uri
            let canLike = ready && context.library.isSignedIn && uri?.hasPrefix("spotify:track:") == true
            let isSaved = uri.flatMap { context.library.saved[$0] } == true
            menuItem.title = isSaved ? "Remove Current Song from Liked Songs" : "Save Current Song to Liked Songs"
            return canLike
        case #selector(goBack(_:)): return ready && context.navigator.canGoBack
        case #selector(goForward(_:)): return ready && context.navigator.canGoForward
        case #selector(reloadPage(_:)): return ready && split?.detail.canReload == true
        case #selector(focusSearch(_:)), #selector(newPlaylist(_:)), #selector(openLink(_:)): return ready && context.library.isSignedIn
        case #selector(togglePanel(_:)): return ready
        default: return true
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        let ready = context.model.phase == .ready
        switch item.action {
        case #selector(goBack(_:)): return ready && context.navigator.canGoBack
        case #selector(goForward(_:)): return ready && context.navigator.canGoForward
        case #selector(togglePanel(_:)): return ready
        default: return true
        }
    }

    private func installShortcuts() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.handleKey(event) else { return event }
            return nil
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.window === view.window, context.model.phase == .ready,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              !(view.window?.firstResponder is NSText)
        else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case " ": context.router.togglePlayPause()
        case "l": context.navigator.showPanel(tab: 1)
        case "q": context.navigator.showPanel(tab: 0)
        case "p": split?.togglePanel()
        case "n": context.router.next()
        case "b": context.router.previous()
        case "s": context.router.toggleShuffle()
        case "r": context.router.cycleRepeat()
        case "/": split?.sidebar.focusSearch()
        default: return false
        }
        return true
    }
}

final class BrowserSplitViewController: NSSplitViewController {
    let sidebar: SidebarViewController
    let detail: DetailViewController
    private let context: AppContext
    private let panelItem: NSSplitViewItem
    private var seenRequests = 0

    init(context: AppContext) {
        self.context = context
        sidebar = SidebarViewController(context: context)
        detail = DetailViewController(context: context)
        panelItem = NSSplitViewItem(inspectorWithViewController: NowPlayingPanel(context: context))
        super.init(nibName: nil, bundle: nil)
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 300
        panelItem.minimumThickness = 280
        panelItem.maximumThickness = 380
        panelItem.holdingPriority = NSLayoutConstraint.Priority(270)
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = 280
        addSplitViewItem(sidebarItem)
        addSplitViewItem(detailItem)
        addSplitViewItem(panelItem)
        splitView.autosaveName = "browser3"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        seenRequests = context.navigator.panelRequests
        track { [weak self] in self?.panelRequested() }
    }

    private func panelRequested() {
        let requests = context.navigator.panelRequests
        guard requests != seenRequests else { return }
        seenRequests = requests
        panelItem.animator().isCollapsed = false
    }

    func togglePanel() {
        panelItem.animator().isCollapsed.toggle()
    }
}

final class DetailContainerView: NSView {
    var playerBarWidth: NSLayoutConstraint?

    override func layout() {
        if let playerBarWidth {
            let target = max(248, min(740, floor(bounds.width - 32)))
            if abs(playerBarWidth.constant - target) > 0.5 {
                playerBarWidth.constant = target
            }
        }
        super.layout()
    }
}

final class DetailViewController: NSViewController {
    private let context: AppContext
    private lazy var playerBar = PlayerBarView(context: context)
    private var shown: Route?
    private var shownLibraryState = ""
    private var current: NSViewController?

    init(context: AppContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let container = DetailContainerView()
        view = container
        if #available(macOS 26.0, *) {
            playerBar.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(playerBar)
            let width = playerBar.widthAnchor.constraint(equalToConstant: 740)
            container.playerBarWidth = width
            NSLayoutConstraint.activate([
                playerBar.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                playerBar.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
                playerBar.heightAnchor.constraint(equalToConstant: 60),
                width,
            ])
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.render() }
    }

    var canReload: Bool { current is ReloadablePage }

    func reload() {
        (current as? ReloadablePage)?.reloadContent()
    }

    private func render() {
        let route = context.navigator.current
        let libraryState = "\(context.spotify.isSignedIn)-\(context.library.isRestoring)-\(context.session.isSignedIn)-\(context.navigator.shelfRows)"
        if case .playlist(let lhs) = shown, case .playlist(let rhs) = route, lhs.id == rhs.id {
            shown = route
            return
        }
        guard route != shown || ((route == .home || route == .madeForYou || route == .clientID) && libraryState != shownLibraryState) else { return }
        shown = route
        shownLibraryState = libraryState
        current?.view.removeFromSuperview()
        current?.removeFromParent()
        let controller = makeController(for: route)
        addChild(controller)
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        if #available(macOS 26.0, *) {
            view.addSubview(controller.view, positioned: .below, relativeTo: playerBar)
        } else {
            view.addSubview(controller.view)
        }
        NSLayoutConstraint.activate([
            controller.view.topAnchor.constraint(equalTo: view.topAnchor),
            controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        current = controller
    }

    private func makeController(for route: Route) -> NSViewController {
        switch route {
        case .home:
            return Pages.home(context)
        case .search:
            return SearchViewController(context: context)
        case .liked:
            return TrackListViewController(context: context, header: ListHeader(title: "Liked Songs", kind: .likedSongs)) { [library = context.library] source in
                let tracks = try await source.likedTracks()
                await MainActor.run { library.markSaved(tracks.map(\.uri)) }
                return TrackListing(tracks: tracks)
            }
        case .recent:
            return TrackListViewController(context: context, header: ListHeader(title: "Recently Played")) { source in
                TrackListing(tracks: try await source.recentTracks())
            }
        case .albums:
            return Pages.albums(context)
        case .madeForYou:
            return Pages.madeForYou(context)
        case .clientID:
            return context.spotify.isSignedIn ? Pages.home(context) : ConnectAccountViewController(spotify: context.spotify)
        case .sessionPlaylist(let playlist):
            return TrackListViewController(context: context, header: ListHeader(playlist)) { source in
                TrackListing(tracks: try await source.playlistTracks(id: playlist.id))
            }
        case .artists:
            return Pages.artists(context)
        case .playlist(let playlist):
            let current = context.library.playlist(id: playlist.id) ?? playlist
            let header = ListHeader(current, isOwned: context.library.isOwned(current))
            return TrackListViewController(context: context, header: header) { [library = context.library] source in
                let detail = try await source.playlistDetail(id: current.id)
                let isOwned = await MainActor.run { library.isOwned(detail.playlist) }
                return TrackListing(tracks: detail.tracks, header: ListHeader(detail.playlist, isOwned: isOwned))
            }
        case .album(let album):
            return TrackListViewController(context: context, header: ListHeader(album)) { source in
                let detail = try await source.albumDetail(id: album.id)
                return TrackListing(tracks: detail.tracks, header: ListHeader(detail.album))
            }
        case .artist(let artist):
            return Pages.artist(artist, context)
        }
    }
}
