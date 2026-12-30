import AppKit

final class SessionIntroViewController: NSViewController {
    enum Purpose { case welcome, extras }

    private let session: SessionModel
    private let navigator: Navigator
    private let purpose: Purpose
    private let useClientID = NSButton(title: "Use a developer Client ID instead", target: nil, action: nil)
    private let turnOn = NSButton(title: "Sign In with Spotify", target: nil, action: nil)
    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private let status = NSTextField.label(12, color: .secondaryLabelColor)

    init(context: AppContext, purpose: Purpose) {
        session = context.session
        navigator = context.navigator
        self.purpose = purpose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func text(_ string: String, size: CGFloat = 13, color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField.label(size, color: color)
        label.stringValue = string
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = 500
        return label
    }

    private func point(_ symbol: String, _ title: String, _ detail: String) -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
        let heading = NSTextField.label(13, .semibold)
        heading.stringValue = title
        let body = NSStackView(views: [heading, text(detail, color: .secondaryLabelColor)])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 2
        let row = NSStackView(views: [icon, body])
        row.alignment = .top
        row.spacing = 12
        return row
    }

    override func loadView() {
        view = NSView()
        let heading = NSTextField.label(28, .bold)
        heading.stringValue = purpose == .welcome ? "Sign In to Spotify" : "Made for You and All Speakers"
        for button in [turnOn, cancel] {
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.target = self
        }
        turnOn.keyEquivalent = "\r"
        turnOn.action = #selector(turnOnPressed)
        cancel.action = #selector(cancelPressed)
        let actions = NSStackView(views: [turnOn, cancel])
        actions.spacing = 10
        status.maximumNumberOfLines = 0
        status.lineBreakMode = .byWordWrapping
        status.preferredMaxLayoutWidth = 500
        status.isSelectable = true

        useClientID.bezelStyle = .accessoryBarAction
        useClientID.target = self
        useClientID.action = #selector(useClientIDPressed)
        let footnote = "This uses the same sign-in as Spotify's own apps and unofficial services of theirs, which can change or stop working without notice."
        let content: [NSView] = purpose == .welcome
            ? [
                heading,
                text("You can already play here from any Spotify app. Sign in once in your browser to search, browse your library and choose speakers in this window.", color: .secondaryLabelColor),
                point("music.note.list", "Your library", "Playlists, Liked Songs, albums and artists, with search across all of Spotify."),
                point("sparkles", "Made for You", "Discover Weekly, Release Radar and your Daily Mixes, with their songs."),
                point("hifispeaker.2", "Every speaker", "Sonos and other Spotify Connect speakers, with playback control."),
                actions, status, useClientID,
                text(footnote + " A developer Client ID uses Spotify's official Web API, which covers search, your library and playlists.", size: 12, color: .tertiaryLabelColor),
            ]
            : [
                heading,
                text("One more sign-in unlocks two things Spotify keeps from third-party apps.", color: .secondaryLabelColor),
                point("sparkles", "Made for You", "Discover Weekly, Release Radar and your Daily Mixes, with their songs."),
                point("hifispeaker.2", "Every speaker", "Sonos and other speakers that the standard device list leaves out, with playback control."),
                actions, status,
                text(footnote + " Everything else keeps working without it.", size: 12, color: .tertiaryLabelColor),
            ]
        let stack = NSStackView(views: content)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.setCustomSpacing(8, after: heading)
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
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 540),
            stackTrailing,
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.render() }
    }

    private func render() {
        let waiting = session.isSigningIn
        turnOn.isEnabled = !waiting
        turnOn.title = waiting ? "Waiting for Your Browser…" : "Sign In with Spotify"
        cancel.isHidden = !waiting
        status.stringValue = waiting ? "Approve access on Spotify's page, then come back." : (session.error ?? "")
        status.textColor = waiting || session.error == nil ? .secondaryLabelColor : .systemRed
    }

    @objc private func turnOnPressed() { session.signIn() }
    @objc private func cancelPressed() { session.cancelSignIn() }
    @objc private func useClientIDPressed() { navigator.go(.clientID) }
}
