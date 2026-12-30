import AppKit
import PlayerCore
import SoloistKit
import SpotifyWebAPI

final class PlayerBarView: NSView {
    private let player: PlayerStore
    private let artwork: ArtworkView = {
        if #available(macOS 26.0, *) { ArtworkView(cornerRadius: 6) } else { ArtworkView(cornerRadius: 5) }
    }()
    private let titleLabel = LinkLabel.make(13, .medium)
    private let artistLabel = LinkLabel.make(12, color: .secondaryLabelColor)
    private let qualityBadge = BadgeView()
    private let elapsed = NSTextField.label(11, color: NSColor.secondaryLabelColor, tabular: true)
    private let remaining = NSTextField.label(11, color: NSColor.secondaryLabelColor, tabular: true)
    private let progress = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let volume = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private var shuffle: SymbolButton!
    private var previousButton: SymbolButton!
    private var playPause: SymbolButton!
    private var nextButton: SymbolButton!
    private var repeatButton: SymbolButton!
    private var lyricsButton: SymbolButton!
    private var queueButton: SymbolButton!
    private var speakerButton: SymbolButton!
    private var glassContent: NSView?
    private var titlesContainer: NSView?
    private var volumePopover: NSPopover?
    private var popoverVolumeSlider: NSSlider?
    private var isScrubbing = false
    private var isSettingVolume = false
    nonisolated(unsafe) private var ticker: Timer?
    private var lastSampleRateKey = ""

    private let context: AppContext
    private var model: AppModel { context.model }
    private var router: PlaybackRouter { context.router }
    private var output: SymbolButton!
    private var connect: SymbolButton!
    private var heart: SymbolButton!
    private let deviceLabel = NSTextField.label(11, .medium, color: NSColor.controlAccentColor)
    private var sampleRate: Double?

    init(context: AppContext) {
        self.context = context
        self.player = context.model.player
        super.init(frame: .zero)
        build()
        track { [weak self] in self?.render() }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        ticker?.invalidate()
    }

    override func layout() {
        super.layout()
        if #available(macOS 26.0, *) {
            layoutLiquidGlass()
        }
    }

    @available(macOS 26.0, *)
    private func layoutLiquidGlass() {
        guard let content = glassContent, let titles = titlesContainer else { return }
        let width = content.bounds.width
        let height = content.bounds.height
        guard width > 0, height > 0 else { return }

        let showVolume = width >= 650
        if volume.isHidden == showVolume {
            volume.isHidden = !showVolume
        }

        let midY = floor(height / 2)
        let rightEdge = width - 14
        var rightCursor = rightEdge
        if showVolume {
            volume.frame = NSRect(x: rightCursor - 72, y: midY - 8, width: 72, height: 16)
            rightCursor -= 72 + 4
        }
        speakerButton.frame = NSRect(x: rightCursor - 20, y: midY - 10, width: 20, height: 20)
        rightCursor -= 26
        connect.frame = NSRect(x: rightCursor - 20, y: midY - 10, width: 20, height: 20)
        rightCursor -= 26
        queueButton.frame = NSRect(x: rightCursor - 20, y: midY - 10, width: 20, height: 20)
        rightCursor -= 26
        lyricsButton.frame = NSRect(x: rightCursor - 20, y: midY - 10, width: 20, height: 20)
        rightCursor -= 26
        output.frame = NSRect(x: rightCursor - 20, y: midY - 10, width: 20, height: 20)
        let rightLeading = rightCursor - 20

        let centerWidth = min(260, max(120, floor(width * 0.36)))
        let idealCenterX = floor((width - centerWidth) / 2)
        let maxCenterX = rightLeading - 10 - centerWidth
        let centerX = max(14 + 38 + 10, min(idealCenterX, maxCenterX))

        let transportWidth: CGFloat = 20 + 8 + 24 + 8 + 24 + 8 + 24 + 8 + 20
        let transportX = centerX + floor((centerWidth - transportWidth) / 2)
        let transportY = height - 29
        shuffle.frame = NSRect(x: transportX, y: transportY, width: 20, height: 20)
        previousButton.frame = NSRect(x: transportX + 28, y: transportY, width: 24, height: 20)
        playPause.frame = NSRect(x: transportX + 60, y: transportY - 1, width: 24, height: 22)
        nextButton.frame = NSRect(x: transportX + 92, y: transportY, width: 24, height: 20)
        repeatButton.frame = NSRect(x: transportX + 124, y: transportY, width: 20, height: 20)

        let scrubberY: CGFloat = 10
        elapsed.frame = NSRect(x: centerX, y: scrubberY + 1, width: 34, height: 15)
        remaining.frame = NSRect(x: centerX + centerWidth - 34, y: scrubberY + 1, width: 34, height: 15)
        let sliderX = centerX + 40
        let sliderWidth = max(24, centerWidth - 80)
        progress.frame = NSRect(x: sliderX, y: scrubberY, width: sliderWidth, height: 16)

        artwork.frame = NSRect(x: 14, y: midY - 19, width: 38, height: 38)
        let heartX = centerX - 12 - 20
        heart.frame = NSRect(x: heartX, y: midY - 10, width: 20, height: 20)
        let titlesX: CGFloat = 14 + 38 + 10
        let titlesWidth = max(0, heartX - 8 - titlesX)
        titles.frame = NSRect(x: titlesX, y: midY - 23, width: titlesWidth, height: 46)
    }

    private func build() {
        let isLiquidGlass: Bool = if #available(macOS 26.0, *) { true } else { false }

        shuffle = SymbolButton("shuffle", label: "Shuffle", size: 13) { [router] in router.toggleShuffle() }
        previousButton = SymbolButton("backward.fill", label: "Previous Track") { [router] in router.previous() }
        playPause = SymbolButton("play.fill", label: "Play", size: isLiquidGlass ? 19 : 22) { [router] in router.togglePlayPause() }
        nextButton = SymbolButton("forward.fill", label: "Next Track") { [router] in router.next() }
        repeatButton = SymbolButton("repeat", label: "Repeat", size: 13) { [router] in router.cycleRepeat() }

        progress.target = self
        progress.action = #selector(scrubbed)
        progress.isContinuous = true
        progress.controlSize = .small
        progress.setAccessibilityLabel("Playback position")
        progress.setContentHuggingPriority(.defaultLow, for: .horizontal)
        progress.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        volume.target = self
        volume.action = #selector(volumeChanged)
        volume.isContinuous = true
        volume.controlSize = .small
        volume.setAccessibilityLabel("Volume")
        volume.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        elapsed.alignment = .right
        elapsed.setContentHuggingPriority(.required, for: .horizontal)
        remaining.setContentHuggingPriority(.required, for: .horizontal)

        artwork.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(showAlbum)))
        artwork.toolTip = "Go to Album"
        titleLabel.onClick = { [context] _ in context.showCurrentAlbum() }
        for view in [titleLabel, artistLabel, qualityBadge, deviceLabel] as [NSView] {
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        heart = SymbolButton("heart", label: "Save to Liked Songs", size: 13) { [weak self] in self?.toggleSaved() }
        heart.toolTip = "Save to Liked Songs"
        heart.setContentCompressionResistancePriority(.required, for: .horizontal)

        speakerButton = SymbolButton("speaker.wave.2.fill", label: "Volume", size: 13) { [weak self] in self?.toggleVolumePopover() }
        speakerButton.contentTintColor = NSColor.secondaryLabelColor
        speakerButton.toolTip = "Volume"
        output = SymbolButton("hifispeaker", label: "Audio Output", size: 14) { [weak self] in self?.showOutputMenu() }
        output.toolTip = "Audio output"
        connect = SymbolButton("hifispeaker.2", label: "Spotify Connect Devices", size: 14) { [weak self] in self?.showConnectMenu() }
        connect.toolTip = "Spotify Connect devices"
        lyricsButton = SymbolButton("quote.bubble", label: "Lyrics", size: 14) { [context] in context.navigator.showPanel(tab: 1) }
        lyricsButton.toolTip = "Lyrics (L)"
        queueButton = SymbolButton("list.bullet", label: "Queue", size: 14) { [context] in context.navigator.showPanel(tab: 0) }
        queueButton.toolTip = "Queue (Q)"
        for button in [lyricsButton!, queueButton!] { button.contentTintColor = .secondaryLabelColor }

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 30
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = true
            }
            let content = LayoutView()
            content.onLayout = { [weak self] in self?.layoutLiquidGlass() }
            glass.contentView = content
            glassContent = content
            glass.translatesAutoresizingMaskIntoConstraints = false
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])

            let titles = NSView()
            titlesContainer = titles
            for view in [titleLabel, artistLabel, qualityBadge, deviceLabel] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                titles.addSubview(view)
            }
            NSLayoutConstraint.activate([
                titleLabel.topAnchor.constraint(equalTo: titles.topAnchor),
                titleLabel.leadingAnchor.constraint(equalTo: titles.leadingAnchor),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: titles.trailingAnchor),

                artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
                artistLabel.leadingAnchor.constraint(equalTo: titles.leadingAnchor),
                artistLabel.trailingAnchor.constraint(lessThanOrEqualTo: titles.trailingAnchor),

                qualityBadge.topAnchor.constraint(equalTo: artistLabel.bottomAnchor),
                qualityBadge.leadingAnchor.constraint(equalTo: titles.leadingAnchor),
                qualityBadge.trailingAnchor.constraint(lessThanOrEqualTo: titles.trailingAnchor),

                deviceLabel.topAnchor.constraint(equalTo: artistLabel.bottomAnchor),
                deviceLabel.leadingAnchor.constraint(equalTo: titles.leadingAnchor),
                deviceLabel.trailingAnchor.constraint(lessThanOrEqualTo: titles.trailingAnchor),
            ])

            for subview in [
                artwork, titles, heart!,
                shuffle!, previousButton!, playPause!, nextButton!, repeatButton!,
                elapsed, progress, remaining,
                output!, lyricsButton!, queueButton!, connect!, speakerButton!, volume,
            ] as [NSView] {
                content.addSubview(subview)
            }
        } else {
            let titles = NSStackView(views: [titleLabel, artistLabel, qualityBadge, deviceLabel])
            titles.orientation = .vertical
            titles.alignment = .leading
            titles.spacing = 1
            titles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let left = NSStackView(views: [artwork, titles, heart])
            left.spacing = 12
            left.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let buttons = NSStackView(views: [shuffle, previousButton, playPause, nextButton, repeatButton])
            buttons.spacing = 20
            let scrubber = NSStackView(views: [elapsed, progress, remaining])
            scrubber.spacing = 8
            let center = NSStackView(views: [buttons, scrubber])
            center.orientation = .vertical
            center.spacing = 5

            let right = NSStackView(views: [lyricsButton, queueButton, connect, output, speakerButton, volume])
            right.setContentCompressionResistancePriority(.required, for: .horizontal)
            right.setContentHuggingPriority(.required, for: .horizontal)
            right.spacing = 14
            right.setCustomSpacing(18, after: output)
            right.setCustomSpacing(6, after: speakerButton)

            let background = NSVisualEffectView()
            background.material = .headerView
            background.blendingMode = .withinWindow
            background.autoresizingMask = [.width, .height]
            background.frame = bounds
            addSubview(background)
            let separator = NSBox()
            separator.boxType = .separator
            separator.translatesAutoresizingMaskIntoConstraints = false
            addSubview(separator)
            NSLayoutConstraint.activate([
                separator.topAnchor.constraint(equalTo: topAnchor),
                separator.leadingAnchor.constraint(equalTo: leadingAnchor),
                separator.trailingAnchor.constraint(equalTo: trailingAnchor),
                separator.heightAnchor.constraint(equalToConstant: 1),
            ])
            for subview in [left, center, right] {
                subview.translatesAutoresizingMaskIntoConstraints = false
                addSubview(subview)
            }
            NSLayoutConstraint.activate([
                artwork.widthAnchor.constraint(equalToConstant: 44),
                artwork.heightAnchor.constraint(equalToConstant: 44),
                left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
                left.centerYAnchor.constraint(equalTo: centerYAnchor),
                left.trailingAnchor.constraint(lessThanOrEqualTo: center.leadingAnchor, constant: -16),

                center.centerXAnchor.constraint(equalTo: centerXAnchor),
                center.centerYAnchor.constraint(equalTo: centerYAnchor),
                center.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.38),
                scrubber.widthAnchor.constraint(equalTo: center.widthAnchor),
                elapsed.widthAnchor.constraint(equalToConstant: 40),
                remaining.widthAnchor.constraint(equalToConstant: 40),

                right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
                right.centerYAnchor.constraint(equalTo: centerYAnchor),
                volume.widthAnchor.constraint(equalToConstant: 90),
            ])
        }
    }

    private func render() {
        let playing = router.nowPlaying
        titleLabel.stringValue = playing.title ?? "Nothing playing"
        artistLabel.stringValue = playing.artists
        artistLabel.onClick = { [context] in context.show(artists: playing.artistRefs, from: $0) }
        artwork.show(playing.artwork)
        let isSaved = playing.uri.flatMap { context.library.saved[$0] } ?? false
        heart.isHidden = !context.library.isSignedIn || playing.uri?.hasPrefix("spotify:track:") != true
        heart.setSymbol(isSaved ? "heart.fill" : "heart", label: isSaved ? "Remove from Liked Songs" : "Save to Liked Songs")
        heart.toolTip = isSaved ? "Remove from Liked Songs" : "Save to Liked Songs"
        heart.contentTintColor = isSaved ? .labelColor : .secondaryLabelColor
        if let uri = playing.uri { context.library.checkSaved(uri) }
        refreshSampleRateIfNeeded()
        renderQuality()
        deviceLabel.isHidden = playing.remoteDeviceName == nil
        deviceLabel.stringValue = playing.remoteDeviceName.map { "Playing on \($0)" } ?? ""
        connect.contentTintColor = playing.remoteDeviceName == nil ? NSColor.secondaryLabelColor : NSColor.controlAccentColor
        output.contentTintColor = model.settings.exclusive ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
        output.isHidden = playing.remoteDeviceName != nil
        playPause.setSymbol(playing.isPlaying ? "pause.fill" : "play.fill", label: playing.isPlaying ? "Pause" : "Play")
        shuffle.contentTintColor = playing.shuffle ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
        let repeatLabel = switch playing.repeatMode {
        case .off: "Repeat Off"
        case .context: "Repeat All"
        case .track: "Repeat One"
        }
        repeatButton.setSymbol(playing.repeatMode == .track ? "repeat.1" : "repeat", label: repeatLabel)
        repeatButton.contentTintColor = playing.repeatMode == .off ? NSColor.secondaryLabelColor : NSColor.controlAccentColor
        progress.maxValue = max(1, playing.durationMs)
        progress.isEnabled = playing.title != nil
        if !isSettingVolume {
            volume.doubleValue = playing.volume
            popoverVolumeSlider?.doubleValue = playing.volume
        }
        tick()
    }

    private func showConnectMenu() {
        Task {
            if context.spotify.isSignedIn, !context.session.isSignedIn { await context.spotify.refreshDevices() }
            let menu = NSMenu()
            menu.autoenablesItems = false
            for (index, device) in router.devices.enumerated() {
                if index == 1 { menu.addItem(.separator()) }
                let item = NSMenuItem(title: device.isLocal ? "This Mac" : device.name, action: #selector(selectDevice(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = device
                item.image = NSImage(systemSymbolName: device.symbol, accessibilityDescription: nil)
                item.state = device.isActive ? .on : .off
                item.isEnabled = device.isLocal || device.sessionID != nil || device.webID != nil
                menu.addItem(item)
            }
            if !context.session.isSignedIn {
                menu.addItem(.separator())
                menu.addAction("Find All Speakers…") { [context] in context.navigator.go(.madeForYou) }
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: connect.bounds.height + 6), in: connect)
        }
    }

    @objc private func selectDevice(_ sender: NSMenuItem) {
        if let device = sender.representedObject as? DeviceChoice { router.transfer(to: device) }
    }

    private func toggleSaved() {
        if let uri = router.nowPlaying.uri { context.library.toggleSaved(uri) }
    }

    @objc private func showAlbum() {
        context.showCurrentAlbum()
    }

    private func renderQuality() {
        let state = player.state
        guard !router.isRemote else { return qualityBadge.set(text: nil, highlighted: false) }
        var label = state.qualityLabel
        if state.quality.tier == .lossless, let sampleRate, let text = label {
            label = "\(text) · \(AudioDevices.format(sampleRate: sampleRate))"
        }
        qualityBadge.set(text: label, highlighted: state.quality.tier == .lossless)
    }

    private func showOutputMenu() {
        let menu = NSMenu()
        let settings = model.settings
        func add(_ title: String, uid: String?) {
            let item = NSMenuItem(title: title, action: #selector(selectOutput(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = uid
            item.state = settings.audioDeviceUID == uid ? .on : .off
            menu.addItem(item)
        }
        add("System default", uid: nil)
        menu.addItem(.separator())
        for device in AudioDevices.outputs() { add(device.name, uid: device.uid) }
        menu.addItem(.separator())
        let exclusive = NSMenuItem(title: "Exclusive mode", action: #selector(toggleExclusive), keyEquivalent: "")
        exclusive.target = self
        exclusive.state = settings.exclusive ? .on : .off
        menu.addItem(exclusive)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: output.bounds.height + 6), in: output)
    }

    @objc private func selectOutput(_ sender: NSMenuItem) {
        var settings = model.settings
        settings.audioDeviceUID = sender.representedObject as? String
        model.apply(settings)
    }

    @objc private func toggleExclusive() {
        var settings = model.settings
        settings.exclusive.toggle()
        model.apply(settings)
    }

    private func refreshSampleRateIfNeeded() {
        let state = player.state
        guard !router.isRemote, state.isPlaying, state.quality.tier == .lossless else { return }
        let key = "\(state.item?.uri ?? "")|\(model.settings.audioDeviceUID ?? "")|\(state.quality.sourceBitDepth ?? 0)"
        guard key != lastSampleRateKey else { return }
        lastSampleRateKey = key
        sampleRate = AudioDevices.sampleRate(uid: model.settings.audioDeviceUID)
    }

    private func tick() {
        guard !isScrubbing, !isHidden else { return }
        let position = router.positionMs()
        progress.doubleValue = position
        showTimes(position: position, duration: router.nowPlaying.durationMs)
    }

    private func showTimes(position: Double, duration: Double) {
        elapsed.stringValue = formatTime(ms: position)
        remaining.stringValue = duration > 0 ? formatTime(ms: duration) : "–:––"
    }

    @objc private func scrubbed() {
        let type = NSApp.currentEvent?.type
        let dragging = type == .leftMouseDown || type == .leftMouseDragged
        isScrubbing = dragging
        showTimes(position: progress.doubleValue, duration: router.nowPlaying.durationMs)
        if !dragging { router.seek(toMs: progress.doubleValue) }
    }

    @objc private func volumeChanged() {
        let type = NSApp.currentEvent?.type
        let dragging = type == .leftMouseDown || type == .leftMouseDragged
        isSettingVolume = dragging
        popoverVolumeSlider?.doubleValue = volume.doubleValue
        if !dragging || !router.isRemote { router.setVolume(volume.doubleValue) }
    }

    private func toggleVolumePopover() {
        if let popover = volumePopover, popover.isShown {
            popover.close()
            return
        }
        let slider = NSSlider(
            value: router.nowPlaying.volume, minValue: 0, maxValue: 100,
            target: self, action: #selector(popoverVolumeChanged(_:))
        )
        slider.isContinuous = true
        slider.controlSize = .small
        slider.setAccessibilityLabel("Volume")
        slider.translatesAutoresizingMaskIntoConstraints = false

        let controller = NSViewController()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 156, height: 36))
        container.addSubview(slider)
        NSLayoutConstraint.activate([
            slider.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            slider.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            slider.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            slider.widthAnchor.constraint(equalToConstant: 132),
        ])
        controller.view = container

        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = container.frame.size
        popoverVolumeSlider = slider
        volumePopover = popover
        popover.show(relativeTo: speakerButton.bounds, of: speakerButton, preferredEdge: .maxY)
    }

    @objc private func popoverVolumeChanged(_ sender: NSSlider) {
        let type = NSApp.currentEvent?.type
        let dragging = type == .leftMouseDown || type == .leftMouseDragged
        isSettingVolume = dragging
        volume.doubleValue = sender.doubleValue
        if !dragging || !router.isRemote { router.setVolume(sender.doubleValue) }
    }
}

private final class LayoutView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

final class BadgeView: NSView {
    private let label = NSTextField.label(10, .medium, color: .secondaryLabelColor)

    init() {
        super.init(frame: .zero)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func set(text: String?, highlighted: Bool) {
        isHidden = text == nil
        label.stringValue = text ?? ""
        label.textColor = highlighted ? .controlAccentColor : .tertiaryLabelColor
    }
}
