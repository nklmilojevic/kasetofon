import AppKit
import PlayerCore

final class SettingsWindowController: NSWindowController {
    private let context: AppContext
    private let output = NSPopUpButton()
    private let exclusive = NSButton(checkboxWithTitle: "Take exclusive control of the output", target: nil, action: nil)
    private let levelling = NSPopUpButton()
    private let shelfRows = NSPopUpButton()
    private let quality = NSTextField.label(13)
    private let qualityChoice = NSPopUpButton()
    private static let qualities: [(title: String, level: Int?)] = [
        ("Spotify default", nil), ("Normal", 2), ("High", 3), ("Very High", 4), ("Lossless", 5),
    ]
    private let account = NSTextField.label(13)
    private let accountButton = NSButton(title: "", target: nil, action: nil)
    private let extras = NSTextField.label(13)
    private let extrasButton = NSButton(title: "", target: nil, action: nil)
    private let appStatus = NSTextField.label(12, color: .secondaryLabelColor)
    private let checkAppUpdateButton = NSButton(title: "Check for Updates…", target: nil, action: nil)
    private let autoCheckUpdates = NSButton(checkboxWithTitle: "Check automatically", target: nil, action: nil)
    private let playerStatus = NSTextField.label(12, color: .secondaryLabelColor)
    private let updateButton = NSButton(title: "Check for Update", target: nil, action: nil)
    private let keyButton = NSButton(title: "Change API Key…", target: nil, action: nil)
    private let logsButton = NSButton(title: "Show Logs", target: nil, action: nil)
    private var devices: [AudioDevice] = []
    private static let levels: [(title: String, value: String)] = [
        ("Keep Spotify's setting", "auto"), ("Off", "off"), ("Quiet", "quiet"), ("Normal", "normal"), ("Loud", "loud"),
    ]

    init(context: AppContext) {
        self.context = context
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 10), styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
        track { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func caption(_ text: String) -> NSTextField {
        let label = NSTextField.label(11, color: .secondaryLabelColor)
        label.stringValue = text
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = 330
        return label
    }

    private func title(_ text: String) -> NSTextField {
        let label = NSTextField.label(13)
        label.stringValue = text
        label.alignment = .right
        return label
    }

    private func build() {
        for control in [output, levelling] {
            control.target = self
            control.action = #selector(changed)
        }
        exclusive.target = self
        exclusive.action = #selector(changed)
        levelling.addItems(withTitles: Self.levels.map(\.title))
        shelfRows.addItems(withTitles: ["1 row", "2 rows", "3 rows"])
        qualityChoice.addItems(withTitles: Self.qualities.map(\.title))
        qualityChoice.target = self
        qualityChoice.action = #selector(qualityChanged)
        quality.font = Style.font(11)
        quality.textColor = .secondaryLabelColor
        shelfRows.target = self
        shelfRows.action = #selector(shelfRowsChanged)
        accountButton.bezelStyle = .rounded
        accountButton.target = self
        accountButton.action = #selector(accountPressed)
        let accountRow = NSStackView(views: [account, accountButton])
        accountRow.spacing = 10
        extrasButton.bezelStyle = .rounded
        extrasButton.target = self
        extrasButton.action = #selector(extrasPressed)
        let extrasRow = NSStackView(views: [extras, extrasButton])
        extrasRow.spacing = 10

        checkAppUpdateButton.bezelStyle = .rounded
        checkAppUpdateButton.target = self
        checkAppUpdateButton.action = #selector(checkAppUpdate)
        autoCheckUpdates.target = self
        autoCheckUpdates.action = #selector(autoCheckUpdatesChanged)
        let appUpdateActions = NSStackView(views: [checkAppUpdateButton, autoCheckUpdates])
        appUpdateActions.spacing = 12

        for button in [updateButton, keyButton, logsButton] {
            button.bezelStyle = .rounded
            button.target = self
        }
        updateButton.action = #selector(checkForUpdate)
        keyButton.action = #selector(changeAPIKey)
        logsButton.action = #selector(showLogs)
        let playerActions = NSStackView(views: [updateButton, keyButton, logsButton])
        playerActions.spacing = 8

        let grid = NSGridView(views: [
            [title("Output:"), output],
            [NSGridCell.emptyContentView, exclusive],
            [NSGridCell.emptyContentView, caption("Other apps make no sound while music plays. Use it with an external DAC for untouched output.")],
            [title("Volume levelling:"), levelling],
            [title("Quality:"), qualityChoice],
            [NSGridCell.emptyContentView, quality],
            [NSGridCell.emptyContentView, caption("Takes effect from the next song. Needs the Spotify sign-in, and Kasetofon to have played something.")],
            [title("Shelves on Home:"), shelfRows],
            [NSGridCell.emptyContentView, caption("How many rows each shelf fills before it scrolls sideways.")],
            [title("Spotify:"), extrasRow],
            [title("Developer Client ID:"), accountRow],
            [NSGridCell.emptyContentView, caption("The Spotify sign-in covers everything. A Client ID is an optional second way to reach search and your library.")],
            [title("Kasetofon:"), appStatus],
            [NSGridCell.emptyContentView, appUpdateActions],
            [title("Soloist engine:"), playerStatus],
            [NSGridCell.emptyContentView, playerActions],
            [NSGridCell.emptyContentView, caption("Changing output or levelling restarts the player, which pauses the music for a moment.")],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        for row in [3, 4, 7, 9, 12, 14, 16] { grid.row(at: row).topPadding = 12 }
        grid.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -22),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            output.widthAnchor.constraint(equalToConstant: 280),
            levelling.widthAnchor.constraint(equalToConstant: 280),
            qualityChoice.widthAnchor.constraint(equalToConstant: 180),
            shelfRows.widthAnchor.constraint(equalToConstant: 120),
        ])
        window?.contentView = content
    }

    override func showWindow(_ sender: Any?) {
        reloadDevices()
        window?.center()
        super.showWindow(sender)
    }

    private func reloadDevices() {
        devices = AudioDevices.outputs()
        output.removeAllItems()
        output.addItem(withTitle: "System Default")
        output.menu?.addItem(.separator())
        output.addItems(withTitles: devices.map(\.name))
        render()
    }

    private func render() {
        let settings = context.model.settings
        if let uid = settings.audioDeviceUID, let index = devices.firstIndex(where: { $0.uid == uid }) {
            output.selectItem(at: index + 2)
        } else {
            output.selectItem(at: 0)
        }
        exclusive.state = settings.exclusive ? .on : .off
        shelfRows.selectItem(at: context.navigator.shelfRows - 1)
        levelling.selectItem(at: Self.levels.firstIndex { $0.value == settings.normalization } ?? 0)
        quality.stringValue = context.router.isRemote
            ? "Now: playing on another device"
            : "Now: \(context.model.player.state.qualityLabel ?? "nothing playing")"
        qualityChoice.isEnabled = context.session.isSignedIn
        let level = UserDefaults.standard.object(forKey: "qualityLevel") as? Int
        qualityChoice.selectItem(at: Self.qualities.firstIndex { $0.level == level } ?? 0)
        let spotify = context.spotify
        account.stringValue = spotify.isSignedIn ? "Signed in as \(spotify.profile?.display_name ?? "your account")" : "Not set up"
        accountButton.title = spotify.isSignedIn ? "Sign Out" : "Set Up…"
        let session = context.session
        let name = session.account.map { $0.displayName.isEmpty ? $0.username : $0.displayName }
        extras.stringValue = session.isSignedIn ? "Signed in as \(name ?? "your account")" : (session.isSigningIn ? "Waiting for your browser…" : "Not signed in")
        extrasButton.title = session.isSignedIn ? "Sign Out" : "Sign In…"
        extrasButton.isEnabled = !session.isSigningIn
        let updater = Updater.shared
        let versionText = Updater.versionSubtitle(
            info: Bundle.main.infoDictionary,
            pendingVersion: updater.pendingUpdateVersion
        ) ?? "Local build"
        appStatus.stringValue = updater.isConfigured
            ? versionText
            : "\(versionText) · automatic updates off in local build"
        checkAppUpdateButton.title = Updater.menuItemTitle(pendingVersion: updater.pendingUpdateVersion)
        checkAppUpdateButton.isEnabled = updater.isConfigured && updater.canCheckForUpdates
        autoCheckUpdates.state = updater.automaticallyChecksForUpdates ? .on : .off
        autoCheckUpdates.isEnabled = updater.isConfigured
        if let installed = context.model.installed {
            let days = max(0, installed.build.daysRemaining())
            playerStatus.stringValue = "Soloist \(installed.build.version) · \(days) days until expiry"
        } else {
            playerStatus.stringValue = "Not installed"
        }
        updateButton.isEnabled = !context.model.isInstalling
        keyButton.isEnabled = context.model.installed != nil && !context.model.isInstalling
    }

    @objc private func changed() {
        var settings = context.model.settings
        let index = output.indexOfSelectedItem
        settings.audioDeviceUID = index >= 2 && devices.indices.contains(index - 2) ? devices[index - 2].uid : nil
        settings.exclusive = exclusive.state == .on
        settings.normalization = Self.levels[max(0, levelling.indexOfSelectedItem)].value
        context.model.apply(settings)
    }

    @objc private func qualityChanged() {
        let choice = Self.qualities[max(0, qualityChoice.indexOfSelectedItem)]
        guard let level = choice.level else {
            UserDefaults.standard.removeObject(forKey: "qualityLevel")
            return
        }
        Task {
            if await context.session.setQuality(level: level, deviceName: context.model.settings.deviceName) {
                UserDefaults.standard.set(level, forKey: "qualityLevel")
            }
            render()
        }
    }

    @objc private func shelfRowsChanged() {
        context.navigator.shelfRows = shelfRows.indexOfSelectedItem + 1
    }

    @objc private func extrasPressed() {
        if context.session.isSignedIn {
            context.session.signOut()
        } else {
            context.session.signIn()
        }
    }

    @objc private func accountPressed() {
        if context.spotify.isSignedIn {
            context.spotify.signOut()
        } else {
            window?.close()
            context.navigator.go(.clientID)
        }
    }

    @objc private func checkAppUpdate() {
        Updater.shared.checkForUpdates(checkAppUpdateButton)
    }

    @objc private func autoCheckUpdatesChanged() {
        Updater.shared.automaticallyChecksForUpdates = autoCheckUpdates.state == .on
    }

    @objc private func checkForUpdate() {
        Task { await context.model.update() }
    }

    @objc private func changeAPIKey() {
        let alert = NSAlert()
        alert.messageText = "Change Soloist API Key"
        alert.informativeText = "Paste a new personal Soloist key from Spotify Developer Dashboard. The player will restart."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "Soloist key"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        Task { await context.model.submitAPIKey(key) }
    }

    @objc private func showLogs() {
        let log = context.model.logFile
        if FileManager.default.fileExists(atPath: log.path) {
            NSWorkspace.shared.activateFileViewerSelecting([log])
        } else {
            NSWorkspace.shared.open(log.deletingLastPathComponent())
        }
    }
}
