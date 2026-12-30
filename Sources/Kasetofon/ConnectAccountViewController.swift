import AppKit
import SpotifyWebAPI

final class ConnectAccountViewController: NSViewController {
    private let spotify: SpotifyModel
    private let clientField = NSTextField()
    private let copyButton = NSButton(title: "Copy", target: nil, action: nil)
    private let signIn = NSButton(title: "Sign In with Spotify", target: nil, action: nil)
    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private let status = NSTextField.label(12, color: .secondaryLabelColor)

    init(spotify: SpotifyModel) {
        self.spotify = spotify
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func text(_ string: String, size: CGFloat = 13, color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField.label(size, color: color)
        label.stringValue = string
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = 470
        return label
    }

    private func step(_ number: Int, _ content: [NSView]) -> NSView {
        let badge = NSImageView(image: NSImage(systemSymbolName: "\(number).circle.fill", accessibilityDescription: "Step \(number)")!)
        badge.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        badge.contentTintColor = .controlAccentColor
        let body = NSStackView(views: content)
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 8
        let row = NSStackView(views: [badge, body])
        row.alignment = .top
        row.spacing = 12
        return row
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    override func loadView() {
        view = NSView()
        let heading = NSTextField.label(28, .bold)
        heading.stringValue = "Use a Developer Client ID"
        let intro = text(
            "Spotify's official Web API covers search, your library and playlists, and asks each person to use their own free Client ID. It takes about two minutes, once. Made for You and some speakers need the Spotify sign-in instead.",
            color: .secondaryLabelColor
        )

        let redirect = NSTextField(labelWithString: SpotifyAuth.redirectURI)
        redirect.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        redirect.isSelectable = true
        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.target = self
        copyButton.action = #selector(copyRedirect)
        let redirectRow = NSStackView(views: [redirect, copyButton])
        redirectRow.spacing = 10

        clientField.placeholderString = "Client ID"
        clientField.stringValue = spotify.clientID
        clientField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        clientField.target = self
        clientField.action = #selector(signInPressed)
        let clientRow = NSStackView(views: [clientField, button("Paste", #selector(pasteClientID))])
        clientRow.spacing = 8

        signIn.bezelStyle = .rounded
        signIn.controlSize = .large
        signIn.keyEquivalent = "\r"
        signIn.target = self
        signIn.action = #selector(signInPressed)
        cancel.bezelStyle = .rounded
        cancel.controlSize = .large
        cancel.target = self
        cancel.action = #selector(cancelPressed)
        let actions = NSStackView(views: [signIn, cancel])
        actions.spacing = 10
        status.maximumNumberOfLines = 0
        status.lineBreakMode = .byWordWrapping
        status.preferredMaxLayoutWidth = 500
        status.isSelectable = true

        let stack = NSStackView(views: [
            heading, intro,
            step(1, [text("Create an app in the Spotify developer dashboard. Any name and description will do."), button("Open Dashboard…", #selector(openDashboard))]),
            step(2, [text("In the app's Redirect URIs, add exactly:"), redirectRow]),
            step(3, [text("Tick “Web API”, save, then paste the app's Client ID here."), clientRow]),
            actions, status,
            text("Already made a Client ID for another player? It works here too if it has the redirect URI from step 2.", size: 12, color: .tertiaryLabelColor),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 20
        stack.setCustomSpacing(8, after: heading)
        stack.setCustomSpacing(26, after: intro)
        stack.setCustomSpacing(10, after: actions)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)

        let scroll = NSScrollView()
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        if #available(macOS 26.0, *) {
            view.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: 0, bottom: 88, right: 0)
        }

        let matchWidth = document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        matchWidth.priority = NSLayoutConstraint.Priority(490)
        let stackTrailing = stack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -24)
        stackTrailing.priority = NSLayoutConstraint.Priority(490)
        let fieldWidth = clientField.widthAnchor.constraint(equalToConstant: 300)
        fieldWidth.priority = NSLayoutConstraint.Priority(480)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            matchWidth,
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            stackTrailing,
            fieldWidth,
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.render() }
    }

    private func render() {
        let waiting = spotify.isSigningIn
        signIn.isEnabled = !waiting
        signIn.title = waiting ? "Waiting for Your Browser…" : "Sign In with Spotify"
        cancel.isHidden = !waiting
        clientField.isEnabled = !waiting
        if waiting {
            show("Approve access on Spotify's page, then come back. If Spotify says “Invalid redirect URI”, recheck step 2 and try again.", isError: false)
        } else if let error = spotify.error {
            show(error, isError: true)
        } else {
            show("", isError: false)
        }
    }

    private func show(_ message: String, isError: Bool) {
        status.stringValue = message
        status.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    @objc private func openDashboard() {
        NSWorkspace.shared.open(URL(string: "https://developer.spotify.com/dashboard")!)
    }

    @objc private func copyRedirect() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(SpotifyAuth.redirectURI, forType: .string)
        copyButton.title = "Copied"
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copyButton.title = "Copy"
        }
    }

    @objc private func pasteClientID() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        clientField.stringValue = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @objc private func signInPressed() {
        let clientID = clientField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SpotifyAuth.isPlausibleClientID(clientID) else {
            return show("That doesn't look like a Client ID. It is 32 characters, using digits and the letters a to f. Copy it from the app's Basic Information page.", isError: true)
        }
        spotify.signIn(clientID: clientID)
    }

    @objc private func cancelPressed() {
        spotify.cancelSignIn()
    }
}
