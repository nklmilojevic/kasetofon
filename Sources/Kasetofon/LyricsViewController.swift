import AppKit
import LyricsKit

final class LyricsViewController: NSViewController {
    private let context: AppContext
    private let stack = NSStackView()
    private let scroll = NSScrollView()
    private let status = NSTextField.label(13, color: NSColor.secondaryLabelColor)
    private var labels: [NSTextField] = []
    private var lyrics: Lyrics?
    private var shownURI: String?
    private var shownSignedIn = false
    private var currentIndex: Int?
    nonisolated(unsafe) private var loading: Task<Void, Never>?
    nonisolated(unsafe) private var ticker: Timer?

    init(context: AppContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        loading?.cancel()
        ticker?.invalidate()
    }

    override func loadView() {
        view = NSView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 160, right: 12)
        stack.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        stack.setContentHuggingPriority(.init(1), for: .horizontal)
        stack.setHuggingPriority(.init(1), for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        view.addSubview(status)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            status.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            status.topAnchor.constraint(equalTo: view.topAnchor, constant: 28),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        track { [weak self] in self?.trackChanged() }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func trackChanged() {
        let playing = context.router.nowPlaying
        let signedIn = context.session.isSignedIn
        let shouldRetryAfterSignIn = signedIn && !shownSignedIn && lyrics == nil && playing.uri != nil
        shownSignedIn = signedIn
        guard playing.uri != shownURI || shouldRetryAfterSignIn else { return }
        shownURI = playing.uri
        loading?.cancel()
        show(nil, message: playing.uri == nil ? "" : "Looking for lyrics…")
        guard let uri = playing.uri, let title = playing.title, uri.hasPrefix("spotify:track:") else { return }
        let query = LyricsQuery(uri: uri, title: title, artist: playing.artists, album: playing.album, durationMs: playing.durationMs)
        loading = Task { [weak self] in
            guard let self else { return }
            let found = await self.context.lyrics.lyrics(for: query)
            guard !Task.isCancelled, self.shownURI == uri else { return }
            if let found, found.isInstrumental {
                self.show(nil, message: "Instrumental")
            } else {
                self.show(found, message: found == nil ? "No lyrics found for this song." : "")
            }
        }
    }

    private func show(_ lyrics: Lyrics?, message: String) {
        self.lyrics = lyrics
        currentIndex = nil
        status.stringValue = message
        labels.forEach { $0.removeFromSuperview() }
        labels = (lyrics?.lines ?? []).enumerated().map { index, line in
            let label = NSTextField(wrappingLabelWithString: line.text.isEmpty ? "♪" : line.text)
            label.font = Style.font(17, .semibold)
            label.textColor = lyrics?.isSynced == true ? NSColor.tertiaryLabelColor : NSColor.labelColor
            label.isSelectable = false
            label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            label.setContentHuggingPriority(.init(1), for: .horizontal)
            label.tag = index
            label.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(lineClicked(_:))))
            stack.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16).isActive = true
            return label
        }
        scroll.contentView.scroll(to: .zero)
    }

    private func tick() {
        guard let lyrics, view.window != nil, !view.isHiddenOrHasHiddenAncestor else { return }
        let index = lyrics.lineIndex(atMs: context.router.positionMs())
        guard index != currentIndex else { return }
        if let currentIndex, labels.indices.contains(currentIndex) { labels[currentIndex].textColor = NSColor.tertiaryLabelColor }
        currentIndex = index
        guard let index, labels.indices.contains(index) else { return }
        let label = labels[index]
        label.textColor = NSColor.labelColor
        guard let document = scroll.documentView else { return }
        view.layoutSubtreeIfNeeded()
        let line = label.convert(label.bounds, to: document)
        let visible = scroll.contentView.bounds.height
        let limit = max(0, document.frame.height - visible)
        let target = min(limit, max(0, line.midY - visible * 0.35))
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = 0.3
            scroll.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: target))
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scroll.reflectScrolledClipView(self.scroll.contentView)
            }
        }
    }

    @objc private func lineClicked(_ sender: NSClickGestureRecognizer) {
        guard let index = sender.view?.tag,
              let lines = lyrics?.lines,
              lines.indices.contains(index),
              let start = lines[index].startMs
        else { return }
        context.router.seek(toMs: start)
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
