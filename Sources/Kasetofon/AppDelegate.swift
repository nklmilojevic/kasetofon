import AppKit
import LyricsKit
import PlayerCore
import SpotifyWebAPI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSToolbarDelegate {
    let model = AppModel(isOutputDeviceAvailable: { AudioDevices.deviceID(forUID: $0) != nil })
    let spotify = SpotifyModel()
    private var context: AppContext?
    private lazy var session = SessionModel()
    private var settings: SettingsWindowController?
    private var window: NSWindow?
    private var nowPlaying: NowPlayingCenter?
    private var earlyURL: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        NSApp.servicesProvider = self
        Updater.shared.start()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Kasetofon"
        window.titleVisibility = .hidden
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 760, height: 480)
        let lyrics = LyricsService(providers: [SpotifyLyricsProvider(session: session), LRCLIBProvider()])
        session.onSignIn = { Task { await lyrics.clearMisses() } }
        let context = AppContext(
            model: model, spotify: spotify, session: session, library: LibraryModel(spotify: spotify, session: session),
            router: PlaybackRouter(model: model, spotify: spotify, session: session), navigator: Navigator(),
            lyrics: lyrics
        )
        self.context = context
        if let earlyURL {
            self.earlyURL = nil
            context.navigator.pendingLink = earlyURL
        }
        window.contentViewController = RootViewController(context: context)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("main")
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate()

        nowPlaying = NowPlayingCenter(router: context.router)
        Task { await model.launch() }
        Task {
            await spotify.restore()
            await session.restore()
        }
    }

    private static let backItem = NSToolbarItem.Identifier("back")
    private static let forwardItem = NSToolbarItem.Identifier("forward")
    private static let panelItem = NSToolbarItem.Identifier("panel")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.backItem, Self.forwardItem, .flexibleSpace, .inspectorTrackingSeparator, .flexibleSpace, Self.panelItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.isBordered = true
        switch identifier {
        case Self.backItem:
            item.label = "Back"
            item.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")
            item.isNavigational = true
            item.action = #selector(RootViewController.goBack(_:))
        case Self.forwardItem:
            item.label = "Forward"
            item.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward")
            item.isNavigational = true
            item.action = #selector(RootViewController.goForward(_:))
        case Self.panelItem:
            item.label = "Now Playing"
            item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Now Playing")
            item.action = #selector(RootViewController.togglePanel(_:))
        default:
            return nil
        }
        item.toolTip = item.label
        return item
    }

    @objc func showSettings(_ sender: Any?) {
        guard let context else { return }
        if settings == nil { settings = SettingsWindowController(context: context) }
        settings?.showWindow(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await model.shutdown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window?.makeKeyAndOrderFront(nil) }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        guard let url = urls.first else { return }
        if let context {
            context.openSpotifyLink(url.absoluteString)
        } else {
            earlyURL = url.absoluteString
        }
    }

    @objc func openSpotifyLinkService(
        _ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let text = [pboard.string(forType: .URL), pboard.string(forType: .string)]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let text else {
            error.pointee = "No Spotify link was provided." as NSString
            return
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        if let context {
            context.openSpotifyLink(text)
        } else {
            earlyURL = text
        }
    }
}

@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "About Kasetofon", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let checkUpdates = app.addItem(withTitle: "Check for Updates…", action: #selector(Updater.checkForUpdates(_:)), keyEquivalent: "")
        checkUpdates.target = Updater.shared
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Kasetofon", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Kasetofon", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu: app, title: "Kasetofon")

        let file = NSMenu(title: "File")
        file.addItem(withTitle: "New Playlist…", action: #selector(RootViewController.newPlaylist(_:)), keyEquivalent: "n")
        let openLink = file.addItem(withTitle: "Open Spotify Link…", action: #selector(RootViewController.openLink(_:)), keyEquivalent: "o")
        openLink.keyEquivalentModifierMask = [.command, .shift]
        main.addItem(submenu: file, title: "File")

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu: edit, title: "Edit")

        let playback = NSMenu(title: "Playback")
        playback.addItem(withTitle: "Play/Pause", action: #selector(RootViewController.togglePlayPause(_:)), keyEquivalent: "")
        let next = playback.addItem(withTitle: "Next", action: #selector(RootViewController.nextTrack(_:)), keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!))
        next.keyEquivalentModifierMask = .command
        let previous = playback.addItem(withTitle: "Previous", action: #selector(RootViewController.previousTrack(_:)), keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        previous.keyEquivalentModifierMask = .command
        playback.addItem(.separator())
        let volumeUp = playback.addItem(withTitle: "Volume Up", action: #selector(RootViewController.volumeUp(_:)), keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
        volumeUp.keyEquivalentModifierMask = .command
        let volumeDown = playback.addItem(withTitle: "Volume Down", action: #selector(RootViewController.volumeDown(_:)), keyEquivalent: String(UnicodeScalar(NSDownArrowFunctionKey)!))
        volumeDown.keyEquivalentModifierMask = .command
        playback.addItem(.separator())
        playback.addItem(withTitle: "Shuffle", action: #selector(RootViewController.toggleShuffle(_:)), keyEquivalent: "")
        playback.addItem(withTitle: "Repeat", action: #selector(RootViewController.cycleRepeat(_:)), keyEquivalent: "")
        playback.addItem(.separator())
        let likeCurrent = playback.addItem(withTitle: "Like Current Song", action: #selector(RootViewController.toggleLikeCurrent(_:)), keyEquivalent: "l")
        likeCurrent.keyEquivalentModifierMask = [.command, .shift]
        main.addItem(submenu: playback, title: "Playback")

        let go = NSMenu(title: "Go")
        go.addItem(withTitle: "Back", action: #selector(RootViewController.goBack(_:)), keyEquivalent: "[")
        go.addItem(withTitle: "Forward", action: #selector(RootViewController.goForward(_:)), keyEquivalent: "]")
        go.addItem(withTitle: "Reload", action: #selector(RootViewController.reloadPage(_:)), keyEquivalent: "r")
        go.addItem(withTitle: "Search", action: #selector(RootViewController.focusSearch(_:)), keyEquivalent: "f")
        go.addItem(withTitle: "Show or Hide Now Playing", action: #selector(RootViewController.togglePanel(_:)), keyEquivalent: "i")
        main.addItem(submenu: go, title: "Go")

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        main.addItem(submenu: window, title: "Window")
        NSApp.windowsMenu = window
        return main
    }
}

extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        submenu.title = title
        item.submenu = submenu
        addItem(item)
    }
}
