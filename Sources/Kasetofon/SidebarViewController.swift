import AppKit
import SpotifyWebAPI

final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private static let collapsedFoldersKey = "collapsedPlaylistFolders"

    private enum Row {
        case header(String)
        case folder(name: String, expanded: Bool)
        case item(title: String, symbol: String, route: Route, indent: Int = 0)
    }

    private let context: AppContext
    private let search = NSSearchField()
    private let table = LinkTableView()
    private let avatar = ArtworkView(cornerRadius: 11)
    private let account = NSButton(title: "", target: nil, action: nil)
    private var rows: [Row] = []
    private var shownPlaylists: [Playlist] = []
    private var shownSignedIn = false
    private var shownCollapsedFolders: Set<String>?
    private var shownRoute: Route?
    private var isRendering = false
    private var collapsedFolders = Set(UserDefaults.standard.stringArray(forKey: "collapsedPlaylistFolders") ?? [])

    init(context: AppContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        search.placeholderString = "Search"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)

        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row")))
        table.headerView = nil
        table.style = .sourceList
        table.floatsGroupRows = false
        table.allowsMultipleSelection = true
        table.rowHeight = 28
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.onDelete = { [weak self] in self?.deleteSelectedPlaylists() }
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true

        avatar.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(accountPressed)))
        avatar.isHidden = true
        account.isBordered = false
        account.font = Style.font(12, .medium)
        account.contentTintColor = NSColor.labelColor
        account.imagePosition = .imageLeading
        account.alignment = .left
        account.target = self
        account.action = #selector(accountPressed)
        let accountRow = NSStackView(views: [avatar, account])
        accountRow.orientation = .horizontal
        accountRow.alignment = .centerY
        accountRow.spacing = 8

        for subview in [search, scroll, accountRow] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            search.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: accountRow.topAnchor, constant: -6),
            avatar.widthAnchor.constraint(equalToConstant: 22),
            avatar.heightAnchor.constraint(equalToConstant: 22),
            accountRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            accountRow.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
            accountRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            accountRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.render() }
    }

    func focusSearch() {
        view.window?.makeFirstResponder(search)
    }

    func createPlaylist() {
        guard context.library.isSignedIn, let result = PlaylistDialogs.promptCreate() else { return }
        Task {
            if let created = await context.library.createPlaylist(
                name: result.name, description: result.description, isPublic: result.isPublic
            ) {
                context.navigator.go(.playlist(created))
            }
        }
    }

    private func editPlaylist(_ playlist: Playlist) {
        guard let result = PlaylistDialogs.promptEdit(playlist) else { return }
        Task {
            if let updated = await context.library.updatePlaylist(playlist, name: result.name, description: result.description) {
                context.navigator.replacePlaylist(updated)
            }
        }
    }

    private func selectedPlaylists() -> [Playlist] {
        table.selectedRowIndexes.compactMap { row in
            guard rows.indices.contains(row), case .item(_, _, .playlist(let playlist), _) = rows[row] else { return nil }
            return context.library.playlist(id: playlist.id) ?? playlist
        }
    }

    private func targetPlaylists(forClickedRow row: Int) -> [Playlist] {
        guard rows.indices.contains(row), case .item(_, _, .playlist(let playlist), _) = rows[row] else { return [] }
        if table.selectedRowIndexes.contains(row) {
            let selected = selectedPlaylists()
            if selected.count > 1 { return selected }
        }
        return [context.library.playlist(id: playlist.id) ?? playlist]
    }

    private func toggleFolder(_ name: String) {
        if collapsedFolders.contains(name) {
            collapsedFolders.remove(name)
        } else {
            collapsedFolders.insert(name)
        }
        UserDefaults.standard.set(Array(collapsedFolders).sorted(), forKey: Self.collapsedFoldersKey)
        render()
    }

    private func playlistRows(from playlists: [Playlist]) -> [Row] {
        var result: [Row] = []
        var currentFolder: String?
        for playlist in playlists {
            if let folderName = playlist.folderPath?.first, !folderName.isEmpty {
                let expanded = !collapsedFolders.contains(folderName)
                if folderName != currentFolder {
                    currentFolder = folderName
                    result.append(.folder(name: folderName, expanded: expanded))
                }
                if expanded {
                    result.append(.item(title: playlist.name, symbol: "music.note.list", route: .playlist(playlist), indent: 1))
                }
            } else {
                currentFolder = nil
                result.append(.item(title: playlist.name, symbol: "music.note.list", route: .playlist(playlist), indent: 0))
            }
        }
        return result
    }

    private func deleteSelectedPlaylists() {
        deletePlaylists(selectedPlaylists())
    }

    private func deletePlaylists(_ targets: [Playlist]) {
        guard !targets.isEmpty else { return }
        let ownedCount = targets.filter(context.library.isOwned).count
        guard PlaylistDialogs.confirmDelete(targets, ownedCount: ownedCount) else { return }
        Task {
            if await context.library.deletePlaylists(targets) {
                context.navigator.removePlaylists(ids: Set(targets.map(\.id)))
            }
        }
    }

    private func render() {
        let library = context.library
        let avatarURL = library.isSignedIn ? library.profileImageURL : nil
        avatar.isHidden = avatarURL == nil
        avatar.show(avatarURL)
        let accountName = library.profile?.display_name ?? "Spotify account"
        if avatarURL != nil {
            account.image = nil
            account.title = accountName
            account.contentTintColor = NSColor.labelColor
        } else {
            account.title = library.isSignedIn
                ? " \(accountName)"
                : (library.isSigningIn ? " Waiting for browser…" : " Sign in to Spotify…")
            account.image = NSImage(systemSymbolName: library.isSignedIn ? "person.crop.circle" : "person.crop.circle.badge.plus", accessibilityDescription: nil)
            account.contentTintColor = library.isSignedIn ? NSColor.labelColor : NSColor.secondaryLabelColor
        }
        search.isEnabled = library.isSignedIn

        let previousMultiSelectedIDs: Set<String> = {
            guard table.selectedRowIndexes.count > 1 else { return [] }
            return Set(table.selectedRowIndexes.compactMap { row -> String? in
                guard rows.indices.contains(row), case .item(_, _, .playlist(let playlist), _) = rows[row] else { return nil }
                return playlist.id
            })
        }()

        var rowsReloaded = false
        if rows.isEmpty || shownPlaylists != library.playlists || shownSignedIn != library.isSignedIn || shownCollapsedFolders != collapsedFolders {
            shownPlaylists = library.playlists
            shownSignedIn = library.isSignedIn
            shownCollapsedFolders = collapsedFolders
            rows = [.item(title: "Home", symbol: "house", route: .home)]
            if library.isSignedIn {
                rows += [
                    .header("Library"),
                    .item(title: "Recently Played", symbol: "clock", route: .recent),
                    .item(title: "Liked Songs", symbol: "heart", route: .liked),
                    .item(title: "Albums", symbol: "square.stack", route: .albums),
                    .item(title: "Artists", symbol: "music.mic", route: .artists),
                    .item(title: "Made for You", symbol: "sparkles", route: .madeForYou),
                    .header("Playlists"),
                ]
                rows += playlistRows(from: library.playlists)
            }
            table.reloadData()
            rowsReloaded = true
        }

        let current = context.navigator.current
        let routeChanged = current != shownRoute
        shownRoute = current

        guard rowsReloaded || routeChanged else { return }

        isRendering = true
        defer { isRendering = false }

        if rowsReloaded, !routeChanged, !previousMultiSelectedIDs.isEmpty {
            let preserved = IndexSet(rows.indices.filter { row in
                guard case .item(_, _, .playlist(let playlist), _) = rows[row] else { return false }
                return previousMultiSelectedIDs.contains(playlist.id)
            })
            if !preserved.isEmpty {
                table.selectRowIndexes(preserved, byExtendingSelection: false)
                return
            }
        }

        let index = rows.firstIndex {
            guard case .item(_, _, let route, _) = $0 else { return false }
            if route == current { return true }
            if case .playlist(let lhs) = route, case .playlist(let rhs) = current { return lhs.id == rhs.id }
            return false
        }
        if let index {
            table.selectRowIndexes([index], byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
    }

    @objc private func searchChanged() {
        let text = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if SpotifyLink.parse(text) != nil || (URL(string: text).map(SpotifyLink.isShortLink) == true) {
            search.stringValue = ""
            context.navigator.query = ""
            context.openSpotifyLink(text)
            return
        }
        context.navigator.query = search.stringValue
        if !search.stringValue.isEmpty { context.navigator.go(.search) }
    }

    @objc private func accountPressed() {
        guard context.library.isSignedIn else { return context.navigator.go(.home) }
        let menu = NSMenu()
        menu.addItem(withTitle: "Sign out", action: #selector(signOut), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: account.bounds.height + 4), in: account)
    }

    @objc private func signOut() {
        context.library.signOut()
        context.navigator.go(.home)
    }

    @objc private func rowClicked() {
        let row = table.clickedRow
        guard rows.indices.contains(row), case .folder(let name, _) = rows[row] else { return }
        let modifiers = NSApp.currentEvent?.modifierFlags.intersection([.command, .shift]) ?? []
        guard modifiers.isEmpty else { return }
        toggleFolder(name)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard rows.indices.contains(row) else { return }
        switch rows[row] {
        case .header("Playlists"):
            menu.addAction("New Playlist…") { [weak self] in self?.createPlaylist() }
        case .folder(let name, let expanded):
            menu.addAction(expanded ? "Collapse Folder" : "Expand Folder") { [weak self] in self?.toggleFolder(name) }
        case .item(_, _, .playlist, _):
            let targets = targetPlaylists(forClickedRow: row)
            guard !targets.isEmpty else { return }
            if targets.count == 1, let current = targets.first {
                let isOwned = context.library.isOwned(current)
                menu.addAction("Play") { [context] in context.router.play(uri: current.uri) }
                menu.addItem(.separator())
                if isOwned {
                    menu.addAction("Edit Details…") { [weak self] in self?.editPlaylist(current) }
                    menu.addAction("Delete Playlist…") { [weak self] in self?.deletePlaylists([current]) }
                } else {
                    menu.addAction("Remove from Library…") { [weak self] in self?.deletePlaylists([current]) }
                }
                menu.addItem(.separator())
                menu.addAction("Copy Link") { [context] in context.copySpotifyLink(forURI: current.uri) }
                menu.addAction("Open in Spotify") {
                    if let url = spotifyWebURL(forURI: current.uri) { NSWorkspace.shared.open(url) }
                }
            } else {
                let ownedCount = targets.filter(context.library.isOwned).count
                let title = if ownedCount == targets.count {
                    "Delete \(targets.count) Playlists…"
                } else if ownedCount == 0 {
                    "Remove \(targets.count) Playlists from Library…"
                } else {
                    "Remove \(targets.count) Playlists…"
                }
                menu.addAction(title) { [weak self] in self?.deletePlaylists(targets) }
            }
        default:
            break
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
        if proposedSelectionIndexes.count == 1,
           let row = proposedSelectionIndexes.first,
           rows.indices.contains(row),
           case .folder = rows[row] {
            return tableView.selectedRowIndexes
        }
        let items = IndexSet(proposedSelectionIndexes.filter {
            guard rows.indices.contains($0), case .item = rows[$0] else { return false }
            return true
        })
        guard items.count > 1 else { return items }
        let playlists = IndexSet(items.filter {
            if case .item(_, _, .playlist, _) = rows[$0] { true } else { false }
        })
        if !playlists.isEmpty { return playlists }
        return items.first.map { IndexSet(integer: $0) } ?? IndexSet()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let cell = NSTableCellView()
            let label = NSTextField.label(11, .semibold, color: .secondaryLabelColor)
            label.stringValue = title
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -4),
            ])
            if title == "Playlists" {
                let add = SymbolButton("plus", label: "New Playlist", size: 12) { [weak self] in self?.createPlaylist() }
                add.contentTintColor = .secondaryLabelColor
                add.toolTip = "New Playlist"
                add.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(add)
                NSLayoutConstraint.activate([
                    add.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                    add.centerYAnchor.constraint(equalTo: label.centerYAnchor),
                ])
            }
            return cell
        case .folder(let name, let expanded):
            let identifier = NSUserInterfaceItemIdentifier("SidebarFolderCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SidebarFolderCell ?? {
                let cell = SidebarFolderCell()
                cell.identifier = identifier
                return cell
            }()
            cell.show(name: name, expanded: expanded)
            return cell
        case .item(let title, let symbol, _, let indent):
            let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SidebarItemCell ?? {
                let cell = SidebarItemCell()
                cell.identifier = identifier
                return cell
            }()
            cell.show(title: title, symbol: symbol, indent: indent)
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isRendering,
              table.selectedRowIndexes.count == 1,
              let row = table.selectedRowIndexes.first,
              rows.indices.contains(row),
              case .item(_, _, let route, _) = rows[row] else { return }
        context.navigator.go(route)
    }
}

private final class SidebarItemCell: NSTableCellView {
    private var iconLeading: NSLayoutConstraint?

    init() {
        super.init(frame: .zero)
        let image = NSImageView()
        let text = NSTextField.label(13)
        image.contentTintColor = .controlAccentColor
        image.translatesAutoresizingMaskIntoConstraints = false
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(image)
        addSubview(text)
        imageView = image
        textField = text
        let iconLeading = image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2)
        self.iconLeading = iconLeading
        NSLayoutConstraint.activate([
            iconLeading,
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 20),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(title: String, symbol: String, indent: Int) {
        iconLeading?.constant = indent > 0 ? 18 : 2
        textField?.stringValue = title
        imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
}

private final class SidebarFolderCell: NSTableCellView {
    private let chevron = NSImageView()
    private let folderIcon = NSImageView()
    private let titleLabel = NSTextField.label(13, .medium)

    init() {
        super.init(frame: .zero)
        chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        chevron.contentTintColor = .secondaryLabelColor
        folderIcon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        folderIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        folderIcon.contentTintColor = .secondaryLabelColor
        for subview in [chevron, folderIcon, titleLabel] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        imageView = folderIcon
        textField = titleLabel
        NSLayoutConstraint.activate([
            chevron.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 12),
            folderIcon.leadingAnchor.constraint(equalTo: chevron.trailingAnchor, constant: 4),
            folderIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            folderIcon.widthAnchor.constraint(equalToConstant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: folderIcon.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(name: String, expanded: Bool) {
        chevron.image = NSImage(
            systemSymbolName: expanded ? "chevron.down" : "chevron.right",
            accessibilityDescription: expanded ? "Collapse folder" : "Expand folder"
        )
        titleLabel.stringValue = name
    }
}
