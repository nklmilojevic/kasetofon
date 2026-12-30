import AppKit
import PlayerCore

final class StepIndicator: NSView {
    private let titles: [String]
    private var items: [(icon: NSImageView, label: NSTextField)] = []

    init(titles: [String]) {
        self.titles = titles
        super.init(frame: .zero)
        let stack = NSStackView()
        stack.spacing = 22
        for title in titles {
            let icon = NSImageView()
            icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let label = NSTextField.label(12, .medium)
            label.stringValue = title
            let item = NSStackView(views: [icon, label])
            item.spacing = 6
            stack.addArrangedSubview(item)
            items.append((icon, label))
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(current: Int) {
        for (index, item) in items.enumerated() {
            let done = index < current
            let active = index == current
            let symbol = done ? "checkmark.circle.fill" : "\(index + 1).circle\(active ? ".fill" : "")"
            item.icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: done ? "Done" : nil)
            item.icon.contentTintColor = done || active ? .controlAccentColor : .tertiaryLabelColor
            item.label.textColor = active ? .labelColor : (done ? .secondaryLabelColor : .tertiaryLabelColor)
        }
        setAccessibilityLabel("Step \(min(current, titles.count - 1) + 1) of \(titles.count): \(titles[min(current, titles.count - 1)])")
    }
}

final class SetupViewController: NSViewController {
    private let model: AppModel
    private let steps = StepIndicator(titles: ["Get the player", "Add your key", "Pair with Spotify"])
    private let titleLabel = NSTextField.label(24, .bold)
    private let message = NSTextField.label(13, color: .secondaryLabelColor)
    private let keyField = NSSecureTextField()
    private let pasteButton = NSButton(title: "Paste", target: nil, action: nil)
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let secondary = NSButton(title: "", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let waiting = NSTextField.label(12, color: .secondaryLabelColor)
    private let errorLabel = NSTextField.label(12, color: .systemRed)
    private var keyRow: NSStackView!
    private var waitingRow: NSStackView!
    private var primaryAction: (() -> Void)?
    private var secondaryAction: (() -> Void)?
    private var lastStep = 0

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        for label in [message, errorLabel] {
            label.maximumNumberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.preferredMaxLayoutWidth = 440
        }
        errorLabel.isSelectable = true
        keyField.placeholderString = "Soloist key"
        keyField.target = self
        keyField.action = #selector(primaryPressed)
        pasteButton.bezelStyle = .rounded
        pasteButton.target = self
        pasteButton.action = #selector(pasteKey)
        keyRow = NSStackView(views: [keyField, pasteButton])
        keyRow.spacing = 8
        for button in [primary, secondary] {
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.target = self
        }
        primary.keyEquivalent = "\r"
        primary.action = #selector(primaryPressed)
        secondary.action = #selector(secondaryPressed)
        let buttons = NSStackView(views: [primary, secondary])
        buttons.spacing = 10
        spinner.style = .spinning
        spinner.controlSize = .small
        waitingRow = NSStackView(views: [spinner, waiting])
        waitingRow.spacing = 8

        let stack = NSStackView(views: [steps, titleLabel, message, keyRow, buttons, waitingRow, errorLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(36, after: steps)
        stack.setCustomSpacing(8, after: titleLabel)
        stack.setCustomSpacing(20, after: message)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            stack.widthAnchor.constraint(equalToConstant: 440),
            keyField.widthAnchor.constraint(equalToConstant: 340),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.render() }
    }

    private func render() {
        var busy: String?
        var showKey = false
        var primaryTitle: String?
        var secondaryTitle: String?
        var error: String?
        primaryAction = nil
        secondaryAction = nil
        let phase = model.phase
        lastStep = phase.setupStep ?? lastStep
        steps.show(current: lastStep)

        switch phase {
        case .installing:
            titleLabel.stringValue = "Getting the player"
            message.stringValue = "Music plays through Spotify Soloist, Spotify's own lossless player. It is being downloaded from Spotify and checked."
            busy = "Downloading…"
        case .needsAPIKey:
            titleLabel.stringValue = "Add your Soloist key"
            message.stringValue = "Soloist needs a free personal key from Spotify. Making one takes about a minute and needs Spotify Premium."
            showKey = true
            primaryTitle = "Continue"
            primaryAction = { [weak self] in self?.submitKey() }
            secondaryTitle = "Get a Key…"
            secondaryAction = { NSWorkspace.shared.open(URL(string: "https://developer.spotify.com/dashboard/soloist")!) }
            error = model.keyError
        case .starting:
            titleLabel.stringValue = "Starting the player"
            message.stringValue = "This takes a few seconds."
            busy = "Starting…"
        case .needsPairing(let deviceName):
            titleLabel.stringValue = "Choose “\(deviceName)” in Spotify"
            message.stringValue = "Play any song in Spotify on this Mac or on your phone, open the device list, and pick “\(deviceName)”. Your phone needs to be on the same network. You only do this once."
            busy = "Waiting for Spotify…"
            primaryTitle = "Open Spotify"
            primaryAction = { Self.openSpotify() }
        case .failed(let reason):
            titleLabel.stringValue = "The player stopped"
            message.stringValue = "Soloist could not be started."
            error = reason
            primaryTitle = "Try Again"
            primaryAction = { [weak self] in self?.model.retry() }
        case .ready:
            break
        }

        keyRow.isHidden = !showKey
        primary.isHidden = primaryTitle == nil
        primary.title = primaryTitle ?? ""
        secondary.isHidden = secondaryTitle == nil
        secondary.title = secondaryTitle ?? ""
        waitingRow.isHidden = busy == nil
        waiting.stringValue = busy ?? ""
        busy == nil ? spinner.stopAnimation(nil) : spinner.startAnimation(nil)
        errorLabel.isHidden = error == nil
        errorLabel.stringValue = error ?? ""
    }

    private static func openSpotify() {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(URL(string: "https://open.spotify.com")!)
        }
    }

    private func submitKey() {
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        Task { await model.submitAPIKey(key) }
    }

    @objc private func pasteKey() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        keyField.stringValue = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @objc private func primaryPressed() { primaryAction?() }
    @objc private func secondaryPressed() { secondaryAction?() }
}
