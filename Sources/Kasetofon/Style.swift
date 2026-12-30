import AppKit

enum Style {
    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular, tabular: Bool = false) -> NSFont {
        tabular ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    }
}

extension NSTextField {
    static func label(_ size: CGFloat, _ weight: NSFont.Weight = .regular, color: NSColor = .labelColor, tabular: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = Style.font(size, weight, tabular: tabular)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
}

final class SymbolButton: NSButton {
    private var handler: (() -> Void)?
    private var accessibilityText: String = ""

    convenience init(
        _ symbol: String, label: String = "", size: CGFloat = 15, weight: NSFont.Weight = .medium,
        handler: @escaping () -> Void
    ) {
        self.init(frame: .zero)
        self.handler = handler
        self.accessibilityText = label
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = NSColor.labelColor
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        setSymbol(symbol, label: label)
        target = self
        action = #selector(fire)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    func setSymbol(_ symbol: String, label: String? = nil) {
        let description = label ?? (accessibilityText.isEmpty ? symbol : accessibilityText)
        if let label { accessibilityText = label }
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        setAccessibilityLabel(description)
    }

    @objc private func fire() { handler?() }
}

@MainActor
func track(_ render: @escaping @MainActor () -> Void) {
    withObservationTracking {
        render()
    } onChange: {
        Task { @MainActor in track(render) }
    }
}

func formatTime(ms: Double) -> String {
    let seconds = Int(max(0, ms) / 1000)
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

final class LinkLabel: NSTextField {
    var onClick: ((LinkLabel) -> Void)? {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    private var tracking: NSTrackingArea?
    private var plain: String?

    static func make(_ size: CGFloat, _ weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> LinkLabel {
        let label = LinkLabel(labelWithString: "")
        label.font = Style.font(size, weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        return label
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseEntered(with event: NSEvent) {
        guard onClick != nil, !stringValue.isEmpty else { return }
        plain = stringValue
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        attributedStringValue = NSAttributedString(string: stringValue, attributes: [
            .underlineStyle: NSUnderlineStyle.single.rawValue, .paragraphStyle: style,
            .font: font ?? Style.font(13), .foregroundColor: textColor ?? .labelColor,
        ])
    }

    override func mouseExited(with event: NSEvent) {
        if let plain, stringValue == plain { stringValue = plain }
        plain = nil
    }

    override func mouseDown(with event: NSEvent) {
        if let onClick, !stringValue.isEmpty {
            onClick(self)
        } else {
            super.mouseDown(with: event)
        }
    }
}

final class MenuAction: NSObject {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

extension NSMenu {
    func addAction(_ title: String, _ run: @escaping () -> Void) {
        let action = MenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        addItem(item)
    }
}

final class PlayingIcon: NSImageView {
    convenience init(size: CGFloat) {
        self.init(frame: .zero)
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        contentTintColor = .labelColor
        setContentHuggingPriority(.required, for: .horizontal)
    }

    func show(active: Bool, playing: Bool) {
        isHidden = !active
        image = NSImage(systemSymbolName: playing ? "speaker.wave.2.fill" : "speaker.fill", accessibilityDescription: playing ? "Playing" : "Paused")
    }
}

extension NSView {
    func link(at event: NSEvent) -> LinkLabel? {
        guard event.clickCount == 1, event.modifierFlags.intersection([.command, .shift]).isEmpty else { return nil }
        return link(atWindowPoint: event.locationInWindow)
    }

    private func link(atWindowPoint point: NSPoint) -> LinkLabel? {
        for subview in subviews.reversed() where !subview.isHidden {
            guard subview.bounds.contains(subview.convert(point, from: nil)) else { continue }
            if let link = subview as? LinkLabel {
                return link.onClick != nil && !link.stringValue.isEmpty ? link : nil
            }
            if let found = subview.link(atWindowPoint: point) { return found }
        }
        return nil
    }
}

final class LinkTableView: NSTableView {
    var onDelete: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if let link = link(at: event) {
            link.onClick?(link)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 51 || event.keyCode == 117), !selectedRowIndexes.isEmpty, let onDelete {
            onDelete()
        } else {
            super.keyDown(with: event)
        }
    }
}

final class LinkCollectionView: NSCollectionView {
    private func tidy(_ view: NSView) {
        guard let shelf = view as? NSScrollView else { return }
        shelf.drawsBackground = false
        shelf.hasHorizontalScroller = false
        shelf.hasVerticalScroller = false
        shelf.verticalScrollElasticity = .none
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        tidy(subview)
    }

    override func layout() {
        super.layout()
        subviews.forEach(tidy)
    }

    override func mouseDown(with event: NSEvent) {
        if let link = link(at: event) {
            link.onClick?(link)
        } else {
            super.mouseDown(with: event)
        }
    }
}

final class ToastView: NSView {
    private let label = NSTextField.label(12, .medium)
    private var hiding: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        alphaValue = 0
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        let container: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 14
            let content = NSView()
            glass.contentView = content
            glass.translatesAutoresizingMaskIntoConstraints = false
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            container = content
        } else {
            let backdrop = NSVisualEffectView()
            backdrop.material = .hudWindow
            backdrop.blendingMode = .withinWindow
            backdrop.state = .active
            backdrop.wantsLayer = true
            backdrop.layer?.cornerRadius = 10
            backdrop.layer?.masksToBounds = true
            backdrop.translatesAutoresizingMaskIntoConstraints = false
            addSubview(backdrop)
            NSLayoutConstraint.activate([
                backdrop.topAnchor.constraint(equalTo: topAnchor),
                backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
                backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
                backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            container = backdrop
        }

        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 9),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -9),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            widthAnchor.constraint(lessThanOrEqualToConstant: 460),
        ])
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ message: String) {
        label.stringValue = message
        setAccessibilityLabel(message)
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: message])
        hiding?.cancel()
        animator().alphaValue = 1
        hiding = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            animator().alphaValue = 0
        }
    }
}
