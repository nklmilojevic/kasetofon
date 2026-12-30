import AppKit
import PlayerCore
import SpotifySession
import SpotifyWebAPI

struct GridEntry {
    var title: String
    var subtitle: String
    var image: URL?
    var route: Route
    var round = false
}

extension GridEntry {
    init(_ album: AlbumRef) {
        self.init(
            title: album.name, subtitle: [album.year, album.artistNames].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
            image: album.images?.url(atLeast: 300), route: .album(album)
        )
    }

    init(_ artist: ArtistRef) {
        self.init(title: artist.name, subtitle: "Artist", image: artist.images?.url(atLeast: 300), route: .artist(artist), round: true)
    }

    init(_ playlist: SessionPlaylist) {
        self.init(title: playlist.name, subtitle: playlist.description, image: playlist.image, route: .sessionPlaylist(playlist))
    }

    init(_ playlist: Playlist) {
        self.init(
            title: playlist.name, subtitle: playlist.owner?.display_name.map { "Playlist · \($0)" } ?? "Playlist",
            image: playlist.images?.url(atLeast: 300), route: .playlist(playlist)
        )
    }
}

enum PageItem {
    case track(Track)
    case card(GridEntry)
}

struct PageSection {
    enum Kind { case hero, tracks, shelf, grid }
    var title: String?
    var kind: Kind
    var items: [PageItem]

    var tracks: [Track] {
        items.compactMap { if case .track(let track) = $0 { track } else { nil } }
    }
}

@MainActor
protocol ReloadablePage: AnyObject {
    func reloadContent()
}

final class PageViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate, ReloadablePage {
    private static let cardWidth: CGFloat = 164
    private static let cardHeight: CGFloat = 210
    private static let shelfSpacing: CGFloat = 16
    private static let spacer = NSUserInterfaceItemIdentifier("Spacer")
    private let context: AppContext
    private let heading: String?
    private let artist: ArtistRef?
    private let removesUnsavedItems: Bool
    private let loader: ((any MusicCatalog) async throws -> [PageSection])?
    private var sections: [PageSection] = []
    private var playingURI: String?
    private var isPlaying = false
    private var shelfColumns = 1
    nonisolated(unsafe) private var loadTask: Task<Void, Never>?
    private let collection = LinkCollectionView()
    private let headingLabel = NSTextField.label(28, .bold)
    private let followButton = NSButton(title: "Follow", target: nil, action: nil)
    private let status = NSTextField.label(13, color: .secondaryLabelColor)
    private let retryButton = NSButton(title: "Try Again", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    var onRetry: (() -> Void)?

    init(
        context: AppContext, heading: String?, artist: ArtistRef? = nil,
        removesUnsavedItems: Bool = false,
        loader: ((any MusicCatalog) async throws -> [PageSection])? = nil
    ) {
        self.context = context
        self.heading = heading
        self.artist = artist
        self.removesUnsavedItems = removesUnsavedItems
        self.loader = loader
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        loadTask?.cancel()
    }

    override func loadView() {
        view = NSView()
        if #available(macOS 26.0, *) {
            view.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: 0, bottom: 88, right: 0)
        }
        collection.collectionViewLayout = makeLayout()
        collection.backgroundColors = [.clear]
        collection.isSelectable = true
        collection.dataSource = self
        collection.delegate = self
        collection.register(CardItem.self, forItemWithIdentifier: CardItem.identifier)
        collection.register(HeroItem.self, forItemWithIdentifier: HeroItem.identifier)
        collection.register(TrackRowItem.self, forItemWithIdentifier: TrackRowItem.identifier)
        collection.register(NSCollectionViewItem.self, forItemWithIdentifier: Self.spacer)
        collection.register(
            SectionHeaderView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: SectionHeaderView.identifier
        )
        let scroll = NSScrollView()
        scroll.documentView = collection
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true

        headingLabel.stringValue = heading ?? ""
        followButton.bezelStyle = .rounded
        followButton.controlSize = .regular
        followButton.imagePosition = .imageLeading
        followButton.target = self
        followButton.action = #selector(toggleFollow)
        followButton.isHidden = artist == nil
        let headingRow = NSStackView(views: [headingLabel, followButton])
        headingRow.orientation = .horizontal
        headingRow.alignment = .centerY
        headingRow.spacing = 14
        headingRow.isHidden = heading == nil

        status.alignment = .center
        status.maximumNumberOfLines = 0
        status.lineBreakMode = .byWordWrapping
        status.preferredMaxLayoutWidth = 380
        retryButton.bezelStyle = .rounded
        retryButton.target = self
        retryButton.action = #selector(retryPressed)
        retryButton.isHidden = true
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        for subview in [scroll, headingRow, status, retryButton, spinner] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            headingRow.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            headingRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            headingRow.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            scroll.topAnchor.constraint(equalTo: heading == nil ? view.topAnchor : headingRow.bottomAnchor, constant: heading == nil ? 0 : 4),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            status.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            retryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            retryButton.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 12),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let artist { context.library.checkSaved([artist.uri]) }
        track { [weak self] in self?.renderPlaying() }
        track { [weak self] in self?.renderSaved() }
        reloadContent()
    }

    func reloadContent() {
        guard let loader else {
            onRetry?()
            return
        }
        loadTask?.cancel()
        setLoading()
        loadTask = Task { [weak self] in
            guard let self else { return }
            var loaded: [PageSection]?
            let ok = await self.context.library.attempt { loaded = try await loader($0) }
            guard !Task.isCancelled else { return }
            self.setSections(
                loaded ?? [],
                emptyMessage: ok ? "Nothing here yet." : (self.context.library.error ?? "Could not load this."),
                canRetry: !ok
            )
        }
    }

    func setSections(_ sections: [PageSection], emptyMessage: String, canRetry: Bool = false) {
        spinner.stopAnimation(nil)
        self.sections = sections.filter { !$0.items.isEmpty }
        status.stringValue = self.sections.isEmpty ? emptyMessage : ""
        retryButton.isHidden = !(self.sections.isEmpty && canRetry)
        collection.reloadData()

        var uris: [String] = []
        for section in self.sections {
            for item in section.items {
                switch item {
                case .track(let track):
                    uris.append(track.uri)
                case .card(let entry):
                    switch entry.route {
                    case .album(let album): uris.append(album.uri)
                    case .artist(let artist): uris.append(artist.uri)
                    default: break
                    }
                }
            }
        }
        context.library.checkSaved(uris)
    }

    @objc private func retryPressed() {
        reloadContent()
    }

    @objc private func toggleFollow() {
        if let artist { context.library.toggleSaved(artist.uri) }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let available = view.bounds.width - 48 + Self.shelfSpacing
        let columns = max(1, Int(available / (Self.cardWidth + Self.shelfSpacing)))
        if columns != shelfColumns {
            shelfColumns = columns
            if context.navigator.shelfRows > 1 { collection.reloadData() }
        }
    }

    private func shelfLayout(_ section: PageSection) -> ShelfLayout {
        ShelfLayout(rows: section.kind == .shelf ? context.navigator.shelfRows : 1, columns: shelfColumns, count: section.items.count)
    }

    private func item(at indexPath: IndexPath) -> PageItem? {
        let section = sections[indexPath.section]
        return shelfLayout(section).itemIndex(forSlot: indexPath.item).map { section.items[$0] }
    }

    func setHeading(_ text: String) {
        headingLabel.stringValue = text
    }

    func setLoading() {
        status.stringValue = ""
        retryButton.isHidden = true
        spinner.startAnimation(nil)
    }

    private func renderPlaying() {
        let playing = context.router.nowPlaying
        guard playing.uri != playingURI || playing.isPlaying != isPlaying else { return }
        playingURI = playing.uri
        isPlaying = playing.isPlaying
        for case let row as TrackRowItem in collection.visibleItems() {
            row.setPlaying(active: row.uri == playingURI, playing: isPlaying)
        }
    }

    private func renderSaved() {
        let saved = context.library.saved
        let signedIn = context.library.isSignedIn
        if removesUnsavedItems {
            var removed = false
            let filtered = sections.compactMap { section -> PageSection? in
                let items = section.items.filter { item in
                    guard case .card(let entry) = item else { return true }
                    switch entry.route {
                    case .album(let album) where saved[album.uri] == false:
                        removed = true
                        return false
                    case .artist(let artist) where saved[artist.uri] == false:
                        removed = true
                        return false
                    default:
                        return true
                    }
                }
                guard !items.isEmpty else { return nil }
                var updated = section
                updated.items = items
                return updated
            }
            if removed {
                sections = filtered
                if sections.isEmpty {
                    status.stringValue = "Nothing here yet."
                    retryButton.isHidden = true
                }
                collection.reloadData()
                return
            }
        }
        if let artist {
            let following = saved[artist.uri] == true
            followButton.isHidden = !signedIn
            followButton.title = following ? "Following" : "Follow"
            followButton.image = NSImage(systemSymbolName: following ? "checkmark" : "plus", accessibilityDescription: nil)
        }
        for case let row as TrackRowItem in collection.visibleItems() {
            row.setSaved(saved[row.uri] == true, signedIn: signedIn)
        }
    }

    private func makeLayout() -> NSCollectionViewLayout {
        NSCollectionViewCompositionalLayout { [weak self] index, _ in
            guard let self, self.sections.indices.contains(index) else { return nil }
            let kind = self.sections[index].kind
            let section: NSCollectionLayoutSection
            switch kind {
            case .hero:
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(112))
                section = NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)]))
            case .tracks:
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(48))
                section = NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)]))
            case .shelf, .grid:
                let height = Self.cardHeight
                let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(Self.cardWidth), heightDimension: .absolute(height)))
                if kind == .shelf {
                    let rows = self.shelfLayout(self.sections[index]).rows
                    let spacing: CGFloat = 10
                    let column = NSCollectionLayoutGroup.vertical(
                        layoutSize: NSCollectionLayoutSize(
                            widthDimension: .absolute(Self.cardWidth),
                            heightDimension: .absolute(height * CGFloat(rows) + spacing * CGFloat(rows - 1))
                        ),
                        subitem: item, count: rows
                    )
                    column.interItemSpacing = .fixed(spacing)
                    section = NSCollectionLayoutSection(group: column)
                    section.orthogonalScrollingBehavior = .continuous
                    section.interGroupSpacing = Self.shelfSpacing
                } else {
                    let group = NSCollectionLayoutGroup.horizontal(
                        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)), subitems: [item]
                    )
                    group.interItemSpacing = .fixed(Self.shelfSpacing)
                    section = NSCollectionLayoutSection(group: group)
                    section.interGroupSpacing = 18
                }
            }
            section.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 24, bottom: 22, trailing: 24)
            if self.sections[index].title != nil {
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(38)),
                    elementKind: NSCollectionView.elementKindSectionHeader, alignment: .top
                )
                section.boundarySupplementaryItems = [header]
            }
            return section
        }
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        shelfLayout(sections[section]).slotCount
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let section = sections[indexPath.section]
        guard let pageItem = item(at: indexPath) else {
            let spacer = collectionView.makeItem(withIdentifier: Self.spacer, for: indexPath)
            if !spacer.isViewLoaded { spacer.view = NSView() }
            return spacer
        }
        switch pageItem {
        case .card(let entry):
            if section.kind == .hero {
                let item = collectionView.makeItem(withIdentifier: HeroItem.identifier, for: indexPath) as! HeroItem
                item.show(entry, context: context)
                return item
            }
            let item = collectionView.makeItem(withIdentifier: CardItem.identifier, for: indexPath) as! CardItem
            item.show(entry, context: context)
            return item
        case .track(let track):
            let item = collectionView.makeItem(withIdentifier: TrackRowItem.identifier, for: indexPath) as! TrackRowItem
            let tracks = section.tracks
            item.show(track, in: tracks, context: context) { [context] in
                context.router.play(track: track, in: tracks, contextURI: nil)
            }
            item.setPlaying(active: track.uri == playingURI, playing: isPlaying)
            item.setSaved(context.library.saved[track.uri] == true, signedIn: context.library.isSignedIn)
            return item
        }
    }

    func collectionView(
        _ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath
    ) -> NSView {
        let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: SectionHeaderView.identifier, for: indexPath) as! SectionHeaderView
        header.label.stringValue = sections[indexPath.section].title ?? ""
        return header
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard let indexPath = indexPaths.first else { return }
        if case .card(let entry) = item(at: indexPath) {
            collectionView.deselectAll(nil)
            context.navigator.go(entry.route)
        }
    }
}

final class SectionHeaderView: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("SectionHeader")
    let label = NSTextField.label(20, .bold)

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

class HoverView: NSView {
    var onDoubleClick: (() -> Void)?
    var cornerRadius: CGFloat = 8
    var isChosen = false { didSet { needsDisplay = true } }
    var isMarked = false { didSet { needsDisplay = true } }
    private var isHovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        if let window {
            let inside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            if inside != isHovered { isHovered = inside }
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onDoubleClick {
            onDoubleClick()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered || isChosen || isMarked else { return }
        (isChosen ? NSColor.unemphasizedSelectedContentBackgroundColor : NSColor.labelColor.withAlphaComponent(isMarked ? 0.09 : 0.06)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
    }
}

final class CardItem: NSCollectionViewItem, NSMenuDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("CardItem")
    private let artwork = ArtworkView(cornerRadius: 8)
    private let titleLabel = NSTextField.label(13, .medium)
    private let subtitle = NSTextField.label(12, color: .secondaryLabelColor)
    private var isRound = false
    private var entry: GridEntry?
    private var context: AppContext?

    override func loadView() {
        let surface = HoverView()
        surface.cornerRadius = 8 + 6
        let menu = NSMenu()
        menu.delegate = self
        surface.menu = menu
        view = surface
        for subview in [artwork, titleLabel, subtitle] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            artwork.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            artwork.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            artwork.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            artwork.heightAnchor.constraint(equalTo: artwork.widthAnchor),
            titleLabel.topAnchor.constraint(equalTo: artwork.bottomAnchor, constant: 7),
            titleLabel.leadingAnchor.constraint(equalTo: artwork.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: artwork.trailingAnchor),
            subtitle.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            subtitle.leadingAnchor.constraint(equalTo: artwork.leadingAnchor),
            subtitle.trailingAnchor.constraint(equalTo: artwork.trailingAnchor),
        ])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateCornerRadius()
    }

    private func updateCornerRadius() {
        let side = artwork.bounds.width > 0 ? artwork.bounds.width : 152
        artwork.layer?.cornerRadius = isRound ? side / 2 : 8
    }

    func show(_ entry: GridEntry, context: AppContext) {
        self.entry = entry
        self.context = context
        isRound = entry.round
        titleLabel.stringValue = entry.title
        subtitle.stringValue = entry.subtitle
        artwork.show(entry.image)
        updateCornerRadius()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let entry, let context else { return }
        CardMenu.populate(menu, for: entry.route, context: context)
    }
}

final class HeroItem: NSCollectionViewItem, NSMenuDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("HeroItem")
    private let artwork = ArtworkView(cornerRadius: 8)
    private let titleLabel = NSTextField.label(22, .bold)
    private let subtitle = NSTextField.label(13, color: .secondaryLabelColor)
    private var entry: GridEntry?
    private var context: AppContext?

    override func loadView() {
        let surface = HoverView()
        surface.cornerRadius = 8 + 12
        let menu = NSMenu()
        menu.delegate = self
        surface.menu = menu
        view = surface
        let titles = NSStackView(views: [titleLabel, subtitle])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 4
        let row = NSStackView(views: [artwork, titles])
        row.spacing = 16
        row.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(row)
        NSLayoutConstraint.activate([
            artwork.widthAnchor.constraint(equalToConstant: 88),
            artwork.heightAnchor.constraint(equalToConstant: 88),
            row.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    func show(_ entry: GridEntry, context: AppContext) {
        self.entry = entry
        self.context = context
        titleLabel.stringValue = entry.title
        subtitle.stringValue = entry.subtitle
        artwork.show(entry.image)
        artwork.layer?.cornerRadius = entry.round ? 44 : 8
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let entry, let context else { return }
        CardMenu.populate(menu, for: entry.route, context: context)
    }
}

final class TrackRowItem: NSCollectionViewItem, NSMenuDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("TrackRowItem")
    private let artwork = ArtworkView(cornerRadius: 4)
    private let icon = PlayingIcon(size: 10)
    private let titleLabel = NSTextField.label(13)
    private let subtitle = LinkLabel.make(12, color: .secondaryLabelColor)
    private let album = LinkLabel.make(12, color: .secondaryLabelColor)
    private var heart: SymbolButton!
    private let duration = NSTextField.label(12, color: .secondaryLabelColor, tabular: true)
    private(set) var uri = ""
    private var track: Track?
    private var sectionTracks: [Track] = []
    private var context: AppContext?

    override var isSelected: Bool {
        didSet { (view as? HoverView)?.isChosen = isSelected }
    }

    override func loadView() {
        let surface = HoverView()
        surface.cornerRadius = 4 + 6
        let menu = NSMenu()
        menu.delegate = self
        surface.menu = menu
        view = surface
        heart = SymbolButton("heart", label: "Save to Liked Songs", size: 12) { [weak self] in self?.toggleSaved() }
        duration.alignment = .right
        let titleRow = NSStackView(views: [icon, titleLabel])
        titleRow.spacing = 5
        for subview in [artwork, titleRow, subtitle, album, heart, duration] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            artwork.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            artwork.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            artwork.widthAnchor.constraint(equalToConstant: 36),
            artwork.heightAnchor.constraint(equalToConstant: 36),
            titleRow.leadingAnchor.constraint(equalTo: artwork.trailingAnchor, constant: 10),
            titleRow.bottomAnchor.constraint(equalTo: view.centerYAnchor, constant: -1),
            titleRow.trailingAnchor.constraint(lessThanOrEqualTo: album.leadingAnchor, constant: -16),
            subtitle.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            subtitle.topAnchor.constraint(equalTo: view.centerYAnchor, constant: 1),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: album.leadingAnchor, constant: -16),
            album.leadingAnchor.constraint(equalTo: view.centerXAnchor, constant: 40),
            album.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            album.trailingAnchor.constraint(lessThanOrEqualTo: heart.leadingAnchor, constant: -10),
            heart.trailingAnchor.constraint(equalTo: duration.leadingAnchor, constant: -8),
            heart.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            heart.widthAnchor.constraint(equalToConstant: 24),
            duration.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            duration.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            duration.widthAnchor.constraint(equalToConstant: 44),
        ])
    }

    func show(_ track: Track, in tracks: [Track], context: AppContext, play: @escaping () -> Void) {
        self.track = track
        self.sectionTracks = tracks
        self.context = context
        uri = track.uri
        titleLabel.stringValue = track.name
        subtitle.stringValue = track.artistNames
        subtitle.onClick = { context.show(artists: track.artists, from: $0) }
        album.stringValue = track.album?.name ?? ""
        album.onClick = { _ in context.show(album: track.album) }
        duration.stringValue = formatTime(ms: Double(track.duration_ms))
        artwork.show(track.album?.images?.url(atLeast: 64))
        (view as? HoverView)?.onDoubleClick = play
    }

    func setPlaying(active: Bool, playing: Bool) {
        icon.show(active: active, playing: playing)
        titleLabel.font = Style.font(13, active ? .semibold : .regular)
        (view as? HoverView)?.isMarked = active
    }

    func setSaved(_ saved: Bool, signedIn: Bool) {
        heart.isHidden = !signedIn
        heart.setSymbol(saved ? "heart.fill" : "heart", label: saved ? "Remove from Liked Songs" : "Save to Liked Songs")
        heart.toolTip = saved ? "Remove from Liked Songs" : "Save to Liked Songs"
        heart.contentTintColor = saved ? .controlAccentColor : .tertiaryLabelColor
    }

    private func toggleSaved() {
        if let track, let context { context.library.toggleSaved(track.uri) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let track, let context else { return }
        TrackMenu.populate(menu, tracks: [track], in: sectionTracks, contextURI: nil, context: context)
    }
}

@MainActor
enum TrackMenu {
    static func make(
        track: Track, in tracks: [Track], contextURI: String?, context: AppContext,
        onRemove: (([Track]) -> Void)? = nil
    ) -> NSMenu {
        make(tracks: [track], in: tracks, contextURI: contextURI, context: context, onRemove: onRemove)
    }

    static func make(
        tracks target: [Track], in all: [Track], contextURI: String?, context: AppContext,
        onRemove: (([Track]) -> Void)? = nil
    ) -> NSMenu {
        let menu = NSMenu()
        populate(menu, tracks: target, in: all, contextURI: contextURI, context: context, onRemove: onRemove)
        return menu
    }

    static func populate(
        _ menu: NSMenu, tracks target: [Track], in all: [Track], contextURI: String?, context: AppContext,
        onRemove: (([Track]) -> Void)? = nil
    ) {
        guard !target.isEmpty else { return }
        let uris = target.map(\.uri)

        if target.count == 1, let track = target.first {
            menu.addAction("Play") { context.router.play(track: track, in: all, contextURI: contextURI) }
            menu.addAction("Add to Queue") { context.router.addToQueue(uri: track.uri) }
            if context.library.isSignedIn {
                menu.addItem(.separator())
                let isSaved = context.library.saved[track.uri] == true
                menu.addAction(isSaved ? "Remove from Liked Songs" : "Save to Liked Songs") {
                    context.library.setSaved(!isSaved, uri: track.uri)
                }
                addPlaylistSubmenu(to: menu, title: "Add to Playlist", uris: uris, context: context)
                if let onRemove {
                    menu.addAction("Remove from this Playlist") { onRemove([track]) }
                }
            }
            menu.addItem(.separator())
            if let album = track.album { menu.addAction("Go to Album") { context.navigator.go(.album(album)) } }
            for artist in track.artists { menu.addAction("Go to \(artist.name)") { context.navigator.go(.artist(artist)) } }
            menu.addItem(.separator())
            menu.addAction("Copy Link") { context.copySpotifyLink(forURI: track.uri) }
            menu.addAction("Open in Spotify") {
                if let url = spotifyWebURL(forURI: track.uri) { NSWorkspace.shared.open(url) }
            }
            return
        }

        let count = target.count
        menu.addAction("Add \(count) Songs to Queue") {
            for uri in uris { context.router.addToQueue(uri: uri) }
        }
        if context.library.isSignedIn {
            menu.addItem(.separator())
            let allSaved = target.allSatisfy { context.library.saved[$0.uri] == true }
            menu.addAction(allSaved ? "Remove \(count) Songs from Liked Songs" : "Save \(count) Songs to Liked Songs") {
                context.library.setSaved(!allSaved, uris: uris)
            }
            addPlaylistSubmenu(to: menu, title: "Add \(count) Songs to Playlist", uris: uris, context: context)
            if let onRemove {
                menu.addAction("Remove \(count) Songs from this Playlist") { onRemove(target) }
            }
        }
    }

    static func addPlaylistSubmenu(to menu: NSMenu, title: String, uris: [String], context: AppContext) {
        let submenu = NSMenu()
        let playlists = context.library.ownPlaylists
        for playlist in playlists {
            submenu.addAction(playlist.name) { context.library.add(uris, to: playlist) }
        }
        if !playlists.isEmpty { submenu.addItem(.separator()) }
        submenu.addAction("New Playlist…") {
            guard let result = PlaylistDialogs.promptCreate() else { return }
            Task {
                if let created = await context.library.createPlaylist(
                    name: result.name, description: result.description, isPublic: result.isPublic
                ) {
                    context.library.add(uris, to: created)
                }
            }
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
    }
}

@MainActor
enum CardMenu {
    static func populate(_ menu: NSMenu, for route: Route, context: AppContext) {
        switch route {
        case .album(let album):
            menu.addAction("Play") { context.router.play(uri: album.uri) }
            if context.library.isSignedIn {
                let isSaved = context.library.saved[album.uri] == true
                menu.addAction(isSaved ? "Remove from Library" : "Save Album") {
                    context.library.setSaved(!isSaved, uri: album.uri)
                }
            }
            if let artists = album.artists, !artists.isEmpty {
                menu.addItem(.separator())
                for artist in artists {
                    menu.addAction("Go to \(artist.name)") { context.navigator.go(.artist(artist)) }
                }
            }
            menu.addItem(.separator())
            menu.addAction("Copy Link") { context.copySpotifyLink(forURI: album.uri) }
            menu.addAction("Open in Spotify") {
                if let url = spotifyWebURL(forURI: album.uri) { NSWorkspace.shared.open(url) }
            }
        case .artist(let artist):
            menu.addAction("Play") { context.router.play(uri: artist.uri) }
            if context.library.isSignedIn {
                let isFollowing = context.library.saved[artist.uri] == true
                menu.addAction(isFollowing ? "Unfollow Artist" : "Follow Artist") {
                    context.library.setSaved(!isFollowing, uri: artist.uri)
                }
            }
            menu.addItem(.separator())
            menu.addAction("Copy Link") { context.copySpotifyLink(forURI: artist.uri) }
            menu.addAction("Open in Spotify") {
                if let url = spotifyWebURL(forURI: artist.uri) { NSWorkspace.shared.open(url) }
            }
        case .playlist(let playlist):
            let current = context.library.playlist(id: playlist.id) ?? playlist
            menu.addAction("Play") { context.router.play(uri: current.uri) }
            if context.library.isSignedIn {
                menu.addItem(.separator())
                if context.library.isOwned(current) {
                    menu.addAction("Edit Details…") {
                        guard let result = PlaylistDialogs.promptEdit(current) else { return }
                        Task {
                            if let updated = await context.library.updatePlaylist(
                                current, name: result.name, description: result.description
                            ) {
                                context.navigator.replacePlaylist(updated)
                            }
                        }
                    }
                    menu.addAction("Delete Playlist…") {
                        guard PlaylistDialogs.confirmDelete(current, isOwned: true) else { return }
                        Task {
                            if await context.library.deletePlaylist(current) {
                                context.navigator.removePlaylist(id: current.id)
                            }
                        }
                    }
                } else {
                    let isSaved = context.library.isPlaylistSaved(uri: current.uri)
                    menu.addAction(isSaved ? "Remove from Library" : "Save to Library") {
                        context.library.setSaved(!isSaved, uri: current.uri)
                    }
                }
            }
            menu.addItem(.separator())
            menu.addAction("Copy Link") { context.copySpotifyLink(forURI: current.uri) }
            menu.addAction("Open in Spotify") {
                if let url = spotifyWebURL(forURI: current.uri) { NSWorkspace.shared.open(url) }
            }
        case .sessionPlaylist(let playlist):
            menu.addAction("Play") { context.router.play(uri: playlist.uri) }
            if context.library.isSignedIn {
                let isSaved = context.library.isPlaylistSaved(uri: playlist.uri)
                menu.addAction(isSaved ? "Remove from Library" : "Save to Library") {
                    context.library.setSaved(!isSaved, uri: playlist.uri)
                }
            }
            menu.addItem(.separator())
            menu.addAction("Copy Link") { context.copySpotifyLink(forURI: playlist.uri) }
            menu.addAction("Open in Spotify") {
                if let url = spotifyWebURL(forURI: playlist.uri) { NSWorkspace.shared.open(url) }
            }
        default:
            break
        }
    }
}
