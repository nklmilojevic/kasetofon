import AppKit

@MainActor
final class ArtworkLoader {
    static let shared = ArtworkLoader()
    private let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 400
        return cache
    }()
    private var inflight: [URL: Task<NSImage?, Never>] = [:]

    func image(for url: URL) async -> NSImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        if let existing = inflight[url] { return await existing.value }
        let task = Task<NSImage?, Never> {
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            return await Task.detached(priority: .utility) {
                NSImage(data: data)
            }.value
        }
        inflight[url] = task
        let image = await task.value
        inflight[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}

final class ArtworkView: NSImageView {
    private var currentURL: URL?
    private var loading: Task<Void, Never>?

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    convenience init(cornerRadius: CGFloat) {
        self.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .vertical)
        setContentHuggingPriority(.init(1), for: .horizontal)
        setContentHuggingPriority(.init(1), for: .vertical)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        }
    }

    func show(_ url: URL?) {
        guard url != currentURL else { return }
        currentURL = url
        loading?.cancel()
        guard let url else {
            image = nil
            return
        }
        loading = Task { [weak self] in
            let image = await ArtworkLoader.shared.image(for: url)
            guard !Task.isCancelled, self?.currentURL == url else { return }
            self?.image = image
        }
    }
}
