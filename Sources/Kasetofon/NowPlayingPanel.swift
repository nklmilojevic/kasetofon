import AppKit
import PlayerCore
import SoloistKit

final class NowPlayingPanel: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private let context: AppContext
    private let artwork = ArtworkView(cornerRadius: 10)
    private let shadow = NSView()
    private let titleLabel = LinkLabel.make(17, .semibold)
    private let artistLabel = LinkLabel.make(13, color: .secondaryLabelColor)
    private let tabs = NSSegmentedControl(labels: ["Queue", "Lyrics"], trackingMode: .selectOne, target: nil, action: nil)
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let empty = NSTextField.label(12, color: .secondaryLabelColor)
    private lazy var lyrics = LyricsViewController(context: context)
    private var entries: [QueueRow] = []

    init(context: AppContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byWordWrapping
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.segmentDistribution = .fillEqually
        tabs.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        tabs.setContentHuggingPriority(.init(1), for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        artistLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        shadow.wantsLayer = true
        shadow.shadow = NSShadow()
        shadow.layer?.shadowColor = NSColor.black.cgColor
        shadow.layer?.shadowOpacity = 0.28
        shadow.layer?.shadowRadius = 14
        shadow.layer?.shadowOffset = CGSize(width: 0, height: -6)
        artwork.translatesAutoresizingMaskIntoConstraints = false
        shadow.addSubview(artwork)

        artwork.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(showAlbum)))
        artwork.toolTip = "Go to Album"
        titleLabel.onClick = { [context] _ in context.showCurrentAlbum() }

        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 44
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(jumpToRow)
        table.toolTip = "Double-click to play"
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        empty.alignment = .center
        empty.stringValue = "Nothing queued."

        addChild(lyrics)
        for subview in [shadow, titleLabel, artistLabel, tabs, scroll, lyrics.view, empty] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        let safe = view.safeAreaLayoutGuide
        let square = shadow.heightAnchor.constraint(equalTo: shadow.widthAnchor)
        NSLayoutConstraint.activate([
            shadow.topAnchor.constraint(equalTo: safe.topAnchor, constant: 16),
            shadow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            shadow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            square,
            artwork.topAnchor.constraint(equalTo: shadow.topAnchor),
            artwork.bottomAnchor.constraint(equalTo: shadow.bottomAnchor),
            artwork.leadingAnchor.constraint(equalTo: shadow.leadingAnchor),
            artwork.trailingAnchor.constraint(equalTo: shadow.trailingAnchor),
            titleLabel.topAnchor.constraint(equalTo: shadow.bottomAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: shadow.leadingAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: shadow.trailingAnchor),
            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            artistLabel.leadingAnchor.constraint(equalTo: shadow.leadingAnchor),
            artistLabel.trailingAnchor.constraint(lessThanOrEqualTo: shadow.trailingAnchor),
            tabs.topAnchor.constraint(equalTo: artistLabel.bottomAnchor, constant: 16),
            tabs.leadingAnchor.constraint(equalTo: shadow.leadingAnchor),
            tabs.trailingAnchor.constraint(equalTo: shadow.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: shadow.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            lyrics.view.topAnchor.constraint(equalTo: scroll.topAnchor),
            lyrics.view.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            lyrics.view.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            lyrics.view.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 28),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.render() }
    }

    private func render() {
        let playing = context.router.nowPlaying
        titleLabel.stringValue = playing.title ?? "Nothing Playing"
        artistLabel.stringValue = playing.title == nil ? "Pick a song, or choose this Mac in any Spotify app." : playing.artists
        artistLabel.onClick = playing.title == nil ? nil : { [context] in context.show(artists: playing.artistRefs, from: $0) }
        artwork.show(playing.largeArtwork)
        let tab = context.navigator.panelTab
        tabs.selectedSegment = tab
        let upcoming = context.router.upcoming
        if entries != upcoming {
            entries = upcoming
            table.reloadData()
            if context.library.isSignedIn {
                context.library.checkSaved(upcoming.map(\.uri))
            }
        }
        scroll.isHidden = tab != 0
        empty.isHidden = tab != 0 || !entries.isEmpty
        empty.stringValue = "Nothing queued."
        lyrics.view.isHidden = tab != 1
    }

    @objc private func showAlbum() {
        context.showCurrentAlbum()
    }

    @objc private func jumpToRow() {
        guard entries.indices.contains(table.clickedRow) else { return }
        context.router.jump(to: entries[table.clickedRow])
    }

    @objc private func tabChanged() {
        context.navigator.panelTab = tabs.selectedSegment
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard entries.indices.contains(table.clickedRow) else { return }
        let row = entries[table.clickedRow]
        menu.addAction("Play") { [context] in context.router.jump(to: row) }
        if context.library.isSignedIn, row.uri.hasPrefix("spotify:track:") {
            context.library.checkSaved(row.uri)
            menu.addItem(.separator())
            let isSaved = context.library.saved[row.uri] == true
            menu.addAction(isSaved ? "Remove from Liked Songs" : "Save to Liked Songs") { [context] in
                context.library.setSaved(!isSaved, uri: row.uri)
            }
            TrackMenu.addPlaylistSubmenu(to: menu, title: "Add to Playlist", uris: [row.uri], context: context)
        }
        menu.addItem(.separator())
        menu.addAction("Copy Link") { [context] in context.copySpotifyLink(forURI: row.uri) }
        menu.addAction("Open in Spotify") {
            if let url = spotifyWebURL(forURI: row.uri) { NSWorkspace.shared.open(url) }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("QueueCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? TitleCell ?? TitleCell()
        cell.identifier = identifier
        let entry = entries[row]
        cell.show(title: entry.title, subtitle: entry.subtitle, artwork: entry.artwork, highlighted: false)
        return cell
    }
}
