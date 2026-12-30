import AppKit
import PlayerCore
import SpotifySession
import SpotifyWebAPI

enum ListKind: Equatable {
    case plain
    case likedSongs
    case album(AlbumRef)
    case playlist(Playlist, isOwned: Bool)
    case sessionPlaylist(SessionPlaylist)
}

struct ListHeader {
    var title: String
    var subtitle = ""
    var artwork: URL?
    var contextURI: String?
    var artists: [ArtistRef] = []
    var rowsUseContext = true
    var kind: ListKind = .plain

    var isAlbum: Bool {
        if case .album = kind { true } else { false }
    }
}

extension ListHeader {
    init(_ album: AlbumRef) {
        self.init(
            title: album.name,
            subtitle: [album.artistNames, album.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
            artwork: album.images?.url(atLeast: 300),
            contextURI: album.uri,
            artists: album.artists ?? [],
            kind: .album(album)
        )
    }

    init(_ playlist: Playlist, isOwned: Bool) {
        let subtitle = [playlist.description, playlist.owner?.display_name]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        self.init(
            title: playlist.name,
            subtitle: subtitle,
            artwork: playlist.images?.url(atLeast: 300),
            contextURI: playlist.uri,
            kind: .playlist(playlist, isOwned: isOwned)
        )
    }

    init(_ playlist: SessionPlaylist) {
        self.init(
            title: playlist.name,
            subtitle: playlist.description,
            artwork: playlist.image,
            contextURI: playlist.uri,
            rowsUseContext: false,
            kind: .sessionPlaylist(playlist)
        )
    }
}

struct TrackListing {
    var tracks: [Track]
    var header: ListHeader?
}

final class TrackListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, ReloadablePage {
    private static let dragType = NSPasteboard.PasteboardType("dev.nkl.kasetofon.track-rows")

    private let context: AppContext
    private var header: ListHeader?
    private let loader: ((any MusicCatalog) async throws -> TrackListing)?
    private var allTracks: [Track] = []
    private var tracks: [Track] = []
    private var playingURI: String?
    private var isPlaying = false
    nonisolated(unsafe) private var loadTask: Task<Void, Never>?
    private let table = LinkTableView()
    private let status = NSTextField.label(13, color: NSColor.secondaryLabelColor)
    private let retryButton = NSButton(title: "Try Again", target: nil, action: nil)
    private let artwork = ArtworkView(cornerRadius: 8)
    private let titleLabel = NSTextField.label(28, .bold)
    private let subtitleLabel = LinkLabel.make(13, color: .secondaryLabelColor)
    private let playButton = NSButton(title: "Play", target: nil, action: nil)
    private let shuffleButton = NSButton(title: "Shuffle", target: nil, action: nil)
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private let editButton = NSButton(title: "Edit…", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Delete", target: nil, action: nil)
    private let filterField = NSSearchField()
    private let filterRow = NSStackView()

    init(context: AppContext, header: ListHeader?, loader: ((any MusicCatalog) async throws -> TrackListing)? = nil) {
        self.context = context
        self.header = header
        self.loader = loader
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        loadTask?.cancel()
    }

    private var isOwnedPlaylist: Bool {
        if case .playlist(_, isOwned: true) = header?.kind { true } else { false }
    }

    private var filterQuery: String {
        filterField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isFiltering: Bool { !filterQuery.isEmpty }
    private var canReorder: Bool { isOwnedPlaylist && !isFiltering }

    override func loadView() {
        view = NSView()
        for (identifier, width) in [("index", 44.0), ("title", 380.0), ("album", 240.0), ("saved", 30.0), ("duration", 60.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.width = width
            let fixed = identifier == "duration" || identifier == "index" || identifier == "saved"
            column.minWidth = fixed ? width : 120
            column.maxWidth = fixed ? width : 2000
            column.resizingMask = fixed ? [] : .autoresizingMask
            table.addTableColumn(column)
        }
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 46
        table.style = .inset
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(playClicked)
        table.menu = makeMenu()
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        if #available(macOS 26.0, *) {
            scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 88, right: 0)
            scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 88, right: 0)
        }

        playButton.bezelStyle = .rounded
        playButton.bezelColor = .controlAccentColor
        playButton.keyEquivalent = ""
        playButton.controlSize = .large
        playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
        playButton.imagePosition = .imageLeading
        playButton.target = self
        playButton.action = #selector(playAll)

        shuffleButton.bezelStyle = .rounded
        shuffleButton.controlSize = .large
        shuffleButton.image = NSImage(systemSymbolName: "shuffle", accessibilityDescription: nil)
        shuffleButton.imagePosition = .imageLeading
        shuffleButton.target = self
        shuffleButton.action = #selector(shufflePlay)

        for button in [saveButton, editButton, deleteButton] {
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.imagePosition = .imageLeading
            button.target = self
            button.isHidden = true
        }
        saveButton.action = #selector(toggleHeaderSave)
        editButton.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
        editButton.action = #selector(editPlaylist)
        deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        deleteButton.action = #selector(deletePlaylist)

        filterField.placeholderString = "Filter"
        filterField.controlSize = .regular
        filterField.sendsSearchStringImmediately = true
        filterField.target = self
        filterField.action = #selector(filterChanged)
        filterField.isHidden = true
        filterField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let filterWidth = filterField.widthAnchor.constraint(equalToConstant: 170)
        filterWidth.priority = NSLayoutConstraint.Priority(450)
        filterWidth.isActive = true

        let actions = NSStackView(views: [playButton, shuffleButton, saveButton, editButton, deleteButton])
        actions.orientation = .horizontal
        actions.spacing = 8

        let titles = NSStackView(views: [titleLabel, subtitleLabel, actions])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 8
        titles.setCustomSpacing(14, after: subtitleLabel)
        let top = NSStackView(views: [artwork, titles])
        top.spacing = 20
        top.alignment = .bottom
        top.isHidden = header == nil

        let filterSpacer = NSView()
        filterSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        filterSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        filterRow.orientation = .horizontal
        filterRow.alignment = .centerY
        filterRow.addArrangedSubview(filterSpacer)
        filterRow.addArrangedSubview(filterField)
        filterRow.isHidden = true

        let headerStack = NSStackView(views: [top, filterRow])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 10
        headerStack.isHidden = header == nil

        status.alignment = .center
        retryButton.bezelStyle = .rounded
        retryButton.target = self
        retryButton.action = #selector(retryPressed)
        retryButton.isHidden = true
        for subview in [headerStack, scroll, status, retryButton] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        let headerTrailing = headerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        headerTrailing.priority = NSLayoutConstraint.Priority(490)
        let topWidth = top.widthAnchor.constraint(lessThanOrEqualTo: headerStack.widthAnchor)
        topWidth.priority = NSLayoutConstraint.Priority(480)
        let filterRowWidth = filterRow.widthAnchor.constraint(equalTo: headerStack.widthAnchor)
        filterRowWidth.priority = NSLayoutConstraint.Priority(480)
        NSLayoutConstraint.activate([
            artwork.widthAnchor.constraint(equalToConstant: 160),
            artwork.heightAnchor.constraint(equalToConstant: 160),
            headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: header == nil ? 0 : 16),
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            headerTrailing,
            topWidth,
            filterRowWidth,
            scroll.topAnchor.constraint(equalTo: header == nil ? view.topAnchor : headerStack.bottomAnchor, constant: header == nil ? 0 : 12),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            status.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            status.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 60),
            retryButton.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            retryButton.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 12),
        ])
        renderHeader()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.renderPlaying() }
        track { [weak self] in self?.renderLibraryState() }
        reloadContent()
    }

    func reloadContent() {
        guard let loader else { return }
        loadTask?.cancel()
        status.stringValue = "Loading…"
        retryButton.isHidden = true
        loadTask = Task { [weak self] in
            guard let self else { return }
            let ok = await self.context.library.attempt { source in
                let listing = try await loader(source)
                guard !Task.isCancelled else { return }
                if let header = listing.header {
                    self.header = header
                    self.renderHeader()
                }
                self.setTracks(listing.tracks)
            }
            guard !Task.isCancelled else { return }
            if self.allTracks.isEmpty {
                self.status.stringValue = ok ? "Nothing here yet." : (self.context.library.error ?? "Could not load this.")
                self.retryButton.isHidden = ok
            }
        }
    }

    @objc private func retryPressed() {
        reloadContent()
    }

    @objc private func filterChanged() {
        applyFilter()
    }

    func setTracks(_ tracks: [Track]) {
        allTracks = tracks
        status.stringValue = ""
        retryButton.isHidden = true
        applyFilter()
        if case .likedSongs = header?.kind {
            return
        }
        context.library.checkSaved(tracks.map(\.uri))
    }

    private func applyFilter() {
        let query = filterQuery
        if query.isEmpty {
            tracks = allTracks
        } else {
            tracks = allTracks.filter { track in
                track.name.localizedCaseInsensitiveContains(query)
                    || track.artistNames.localizedCaseInsensitiveContains(query)
                    || (track.album?.name.localizedCaseInsensitiveContains(query) ?? false)
            }
        }
        let hideFilter = header == nil || allTracks.isEmpty
        filterField.isHidden = hideFilter
        filterRow.isHidden = hideFilter
        shuffleButton.isEnabled = !allTracks.isEmpty
        updateHeaderSubtitle()
        if tracks.isEmpty && !allTracks.isEmpty {
            status.stringValue = "No matching songs."
            retryButton.isHidden = true
        } else if !tracks.isEmpty {
            status.stringValue = ""
            retryButton.isHidden = true
        }
        table.reloadData()
    }

    private func updateHeaderSubtitle() {
        guard let header else { return }
        let stats = TrackSummary.format(
            count: allTracks.count,
            totalDurationMs: allTracks.reduce(0) { $0 + $1.duration_ms }
        )
        subtitleLabel.stringValue = [header.subtitle, stats].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func renderHeader() {
        guard let header else { return }
        titleLabel.stringValue = header.title
        updateHeaderSubtitle()
        shuffleButton.isEnabled = !allTracks.isEmpty
        if !header.artists.isEmpty {
            subtitleLabel.onClick = { [context] in context.show(artists: header.artists, from: $0) }
        } else {
            subtitleLabel.onClick = nil
        }
        table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("album"))?.isHidden = header.isAlbum
        artwork.show(header.artwork)
        artwork.isHidden = header.artwork == nil

        switch header.kind {
        case .album(let album):
            context.library.checkSaved([album.uri])
        default:
            break
        }

        if isOwnedPlaylist {
            table.registerForDraggedTypes([Self.dragType])
            table.setDraggingSourceOperationMask(.move, forLocal: true)
            table.onDelete = { [weak self] in self?.deleteSelectedTracks() }
        } else if case .likedSongs = header.kind {
            table.unregisterDraggedTypes()
            table.onDelete = { [weak self] in self?.deleteSelectedTracks() }
        } else {
            table.unregisterDraggedTypes()
            table.onDelete = nil
        }

        renderHeaderActions()
    }

    private func renderHeaderActions() {
        guard let header, context.library.isSignedIn else {
            saveButton.isHidden = true
            editButton.isHidden = true
            deleteButton.isHidden = true
            return
        }
        switch header.kind {
        case .plain, .likedSongs:
            saveButton.isHidden = true
            editButton.isHidden = true
            deleteButton.isHidden = true
        case .album(let album):
            let isSaved = context.library.saved[album.uri] == true
            saveButton.isHidden = false
            saveButton.title = isSaved ? "Saved" : "Save"
            saveButton.image = NSImage(systemSymbolName: isSaved ? "heart.fill" : "heart", accessibilityDescription: nil)
            editButton.isHidden = true
            deleteButton.isHidden = true
        case .playlist(_, isOwned: true):
            saveButton.isHidden = true
            editButton.isHidden = false
            deleteButton.isHidden = false
        case .playlist(let playlist, isOwned: false):
            let isSaved = context.library.isPlaylistSaved(uri: playlist.uri)
            saveButton.isHidden = false
            saveButton.title = isSaved ? "In Library" : "Save to Library"
            saveButton.image = NSImage(systemSymbolName: isSaved ? "checkmark" : "plus", accessibilityDescription: nil)
            editButton.isHidden = true
            deleteButton.isHidden = true
        case .sessionPlaylist(let playlist):
            let isSaved = context.library.isPlaylistSaved(uri: playlist.uri)
            saveButton.isHidden = false
            saveButton.title = isSaved ? "In Library" : "Save to Library"
            saveButton.image = NSImage(systemSymbolName: isSaved ? "checkmark" : "plus", accessibilityDescription: nil)
            editButton.isHidden = true
            deleteButton.isHidden = true
        }
    }

    private func renderLibraryState() {
        let saved = context.library.saved
        let playlists = context.library.playlists
        let signedIn = context.library.isSignedIn

        if case .playlist(let playlist, let wasOwned) = header?.kind {
            let fresh = playlists.first(where: { $0.id == playlist.id }) ?? playlist
            let isOwned = context.library.isOwned(fresh)
            if fresh != playlist || isOwned != wasOwned {
                header = ListHeader(fresh, isOwned: isOwned)
                renderHeader()
            } else {
                renderHeaderActions()
            }
        } else {
            renderHeaderActions()
        }

        if case .likedSongs = header?.kind {
            let filtered = allTracks.filter { saved[$0.uri] != false }
            if filtered.count != allTracks.count {
                allTracks = filtered
                applyFilter()
                if allTracks.isEmpty { status.stringValue = "Nothing here yet." }
                return
            }
        }

        let savedColumn = table.column(withIdentifier: NSUserInterfaceItemIdentifier("saved"))
        guard savedColumn >= 0 else { return }
        table.enumerateAvailableRowViews { rowView, row in
            guard tracks.indices.contains(row),
                  let cell = rowView.view(atColumn: savedColumn) as? HeartCell
            else { return }
            let uri = tracks[row].uri
            cell.show(saved: saved[uri] == true, visible: signedIn) { [context] in
                context.library.toggleSaved(uri)
            }
        }
    }

    private func renderPlaying() {
        let playing = context.router.nowPlaying
        guard playing.uri != playingURI || playing.isPlaying != isPlaying else { return }
        playingURI = playing.uri
        isPlaying = playing.isPlaying
        table.reloadData()
    }

    @objc private func toggleHeaderSave() {
        guard let header else { return }
        switch header.kind {
        case .album(let album):
            context.library.toggleSaved(album.uri)
        case .playlist(let playlist, isOwned: false):
            let saved = context.library.isPlaylistSaved(uri: playlist.uri)
            context.library.setSaved(!saved, uri: playlist.uri)
        case .sessionPlaylist(let playlist):
            let saved = context.library.isPlaylistSaved(uri: playlist.uri)
            context.library.setSaved(!saved, uri: playlist.uri)
        default:
            break
        }
    }

    @objc private func editPlaylist() {
        guard case .playlist(let playlist, isOwned: true) = header?.kind else { return }
        let current = context.library.playlist(id: playlist.id) ?? playlist
        guard let result = PlaylistDialogs.promptEdit(current) else { return }
        Task {
            if let updated = await context.library.updatePlaylist(current, name: result.name, description: result.description) {
                context.navigator.replacePlaylist(updated)
            }
        }
    }

    @objc private func deletePlaylist() {
        guard case .playlist(let playlist, isOwned: true) = header?.kind else { return }
        let current = context.library.playlist(id: playlist.id) ?? playlist
        guard PlaylistDialogs.confirmDelete(current, isOwned: true) else { return }
        Task {
            if await context.library.deletePlaylist(current) {
                context.navigator.removePlaylist(id: current.id)
            }
        }
    }

    private func deleteSelectedTracks() {
        let indexes = table.selectedRowIndexes
        guard !indexes.isEmpty else { return }
        switch header?.kind {
        case .playlist(let playlist, isOwned: true):
            removeTracks(at: indexes, from: playlist)
        case .likedSongs:
            let uris = indexes.compactMap { tracks.indices.contains($0) ? tracks[$0].uri : nil }
            context.library.setSaved(false, uris: uris)
        default:
            break
        }
    }

    private func removeTracks(at indexes: IndexSet, from playlist: Playlist) {
        let removed = indexes.compactMap { tracks.indices.contains($0) ? tracks[$0] : nil }
        guard !removed.isEmpty else { return }
        let removedURIs = Set(removed.map(\.uri))
        let uris = Array(removedURIs)
        let previous = allTracks
        allTracks.removeAll { removedURIs.contains($0.uri) }
        applyFilter()
        if allTracks.isEmpty { status.stringValue = "Nothing here yet." }
        Task {
            let ok = await context.library.remove(uris, from: playlist)
            if !ok {
                allTracks = previous
                status.stringValue = ""
                applyFilter()
            }
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }

    private var menuRowIndexes: IndexSet {
        let clicked = table.clickedRow
        if clicked >= 0 {
            if table.selectedRowIndexes.contains(clicked) { return table.selectedRowIndexes }
            return tracks.indices.contains(clicked) ? IndexSet(integer: clicked) : IndexSet()
        }
        return table.selectedRowIndexes
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let indexes = menuRowIndexes
        let target = indexes.compactMap { tracks.indices.contains($0) ? tracks[$0] : nil }
        guard !target.isEmpty else { return }
        let useContext = header?.rowsUseContext == true
        let rowsContext = useContext ? header?.contextURI : nil
        let queue = useContext ? allTracks : tracks
        let onRemove: (([Track]) -> Void)? = if case .playlist(let playlist, isOwned: true) = header?.kind {
            { [weak self] _ in self?.removeTracks(at: indexes, from: playlist) }
        } else {
            nil
        }
        TrackMenu.populate(menu, tracks: target, in: queue, contextURI: rowsContext, context: context, onRemove: onRemove)
    }

    private var clickedTrack: Track? {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        return tracks.indices.contains(row) ? tracks[row] : nil
    }

    @objc private func playClicked() {
        guard let track = clickedTrack else { return }
        let useContext = header?.rowsUseContext == true
        let queue = useContext ? allTracks : tracks
        context.router.play(track: track, in: queue, contextURI: useContext ? header?.contextURI : nil)
    }

    @objc private func playAll() {
        if let contextURI = header?.contextURI {
            context.router.play(uri: contextURI)
        } else if let first = allTracks.first {
            context.router.play(track: first, in: allTracks, contextURI: nil)
        }
    }

    @objc private func shufflePlay() {
        guard !allTracks.isEmpty else { return }
        if let contextURI = header?.contextURI, header?.rowsUseContext == true {
            if !context.router.nowPlaying.shuffle { context.router.toggleShuffle() }
            if let pick = allTracks.randomElement() {
                context.router.play(track: pick, in: allTracks, contextURI: contextURI)
            }
        } else {
            let shuffled = allTracks.shuffled()
            context.router.play(track: shuffled[0], in: shuffled, contextURI: nil)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tracks.count }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard canReorder else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.dragType)
        return item
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard canReorder, info.draggingSource as? NSTableView === table else { return [] }
        if dropOperation == .on {
            tableView.setDropRow(row, dropOperation: .above)
        }
        return .move
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard canReorder,
              case .playlist(let playlist, isOwned: true) = header?.kind,
              info.draggingSource as? NSTableView === table
        else { return false }
        var indices = IndexSet()
        for item in info.draggingPasteboard.pasteboardItems ?? [] {
            if let text = item.string(forType: Self.dragType), let index = Int(text), allTracks.indices.contains(index) {
                indices.insert(index)
            }
        }
        guard let plan = PlaylistReorder.plan(allTracks, moving: indices, insertBefore: row) else { return false }
        let previous = allTracks
        allTracks = plan.result
        tracks = plan.result
        table.reloadData()
        let newStart = row - indices.count(in: 0..<row)
        table.selectRowIndexes(IndexSet(newStart..<(newStart + indices.count)), byExtendingSelection: false)
        Task {
            let ok = await context.library.reorder(playlist, moves: plan.moves)
            if !ok {
                allTracks = previous
                applyFilter()
            }
        }
        return true
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let track = tracks[row]
        switch tableColumn?.identifier.rawValue {
        case "title":
            let identifier = NSUserInterfaceItemIdentifier("TrackCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? TitleCell ?? TitleCell()
            cell.identifier = identifier
            cell.show(
                title: track.name, subtitle: track.artistNames,
                artwork: header?.isAlbum == true ? nil : track.album?.images?.url(atLeast: 64),
                highlighted: track.uri == playingURI
            ) { [context] in context.show(artists: track.artists, from: $0) }
            return cell
        case "index":
            let identifier = NSUserInterfaceItemIdentifier("IndexCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? IndexCell ?? IndexCell()
            cell.identifier = identifier
            cell.show(number: row + 1, active: track.uri == playingURI, playing: isPlaying)
            return cell
        case "album":
            let identifier = NSUserInterfaceItemIdentifier("LinkCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? LinkCell ?? LinkCell()
            cell.identifier = identifier
            cell.label.stringValue = track.album?.name ?? ""
            cell.label.onClick = { [context] _ in context.show(album: track.album) }
            return cell
        case "saved":
            let identifier = NSUserInterfaceItemIdentifier("HeartCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? HeartCell ?? HeartCell()
            cell.identifier = identifier
            cell.show(saved: context.library.saved[track.uri] == true, visible: context.library.isSignedIn) { [context] in
                context.library.toggleSaved(track.uri)
            }
            return cell
        default:
            return textCell(tableView, formatTime(ms: Double(track.duration_ms)), alignment: .right)
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = PlayingRowView()
        rowView.isPlayingRow = tracks[row].uri == playingURI
        return rowView
    }

    private func textCell(_ tableView: NSTableView, _ text: String, alignment: NSTextAlignment) -> NSView {
        let identifier = NSUserInterfaceItemIdentifier("Text\(alignment.rawValue)")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? TextCell ?? TextCell()
        cell.identifier = identifier
        cell.label.stringValue = text
        cell.label.alignment = alignment
        return cell
    }
}

final class HeartCell: NSView {
    private var button: SymbolButton!
    private var onToggle: (() -> Void)?

    init() {
        super.init(frame: .zero)
        button = SymbolButton("heart", label: "Save to Liked Songs", size: 12) { [weak self] in self?.onToggle?() }
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: centerXAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(saved: Bool, visible: Bool, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        button.isHidden = !visible
        button.setSymbol(saved ? "heart.fill" : "heart", label: saved ? "Remove from Liked Songs" : "Save to Liked Songs")
        button.toolTip = saved ? "Remove from Liked Songs" : "Save to Liked Songs"
        button.contentTintColor = saved ? .controlAccentColor : .tertiaryLabelColor
    }
}

final class TextCell: NSView {
    let label = NSTextField.label(12, color: NSColor.secondaryLabelColor, tabular: true)

    init() {
        super.init(frame: .zero)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

final class PlayingRowView: NSTableRowView {
    var isPlayingRow = false

    override func drawBackground(in dirtyRect: NSRect) {
        guard isPlayingRow, !isSelected else { return }
        NSColor.labelColor.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 1), xRadius: 4 + 5, yRadius: 4 + 5).fill()
    }
}

final class IndexCell: NSView {
    private let label = NSTextField.label(12, color: .secondaryLabelColor, tabular: true)
    private let icon = PlayingIcon(size: 11)

    init() {
        super.init(frame: .zero)
        label.alignment = .right
        for subview in [label, icon] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(number: Int, active: Bool, playing: Bool) {
        label.stringValue = String(number)
        label.isHidden = active
        icon.show(active: active, playing: playing)
    }
}

final class LinkCell: NSView {
    let label = LinkLabel.make(12, color: .secondaryLabelColor)

    init() {
        super.init(frame: .zero)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

final class TitleCell: NSView {
    private let artwork = ArtworkView(cornerRadius: 4)
    private let title = NSTextField.label(13)
    private let subtitle = LinkLabel.make(11, color: .secondaryLabelColor)

    init() {
        super.init(frame: .zero)
        let titles = NSStackView(views: [title, subtitle])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 1
        let row = NSStackView(views: [artwork, titles])
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            artwork.widthAnchor.constraint(equalToConstant: 34),
            artwork.heightAnchor.constraint(equalTo: artwork.widthAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(title: String, subtitle: String, artwork url: URL?, highlighted: Bool, onSubtitle: ((LinkLabel) -> Void)? = nil) {
        self.title.stringValue = title
        self.title.font = Style.font(13, highlighted ? .semibold : .regular)
        self.subtitle.stringValue = subtitle
        self.subtitle.onClick = onSubtitle
        artwork.isHidden = url == nil
        artwork.show(url)
    }
}
