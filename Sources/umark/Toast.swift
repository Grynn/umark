import AppKit

/// Small non-activating HUD under the menu bar, optionally with one button
/// (e.g. "Share…" after a private Dropbox link). It never takes focus: the
/// panel can't become key, and the button accepts the first click.
final class Toast {
    let panel: NSPanel   // internal for the off-screen render test
    private let label = NSTextField(labelWithString: "")
    private let button = FirstClickButton(title: "", target: nil, action: nil)
    private var action: (() -> Void)?
    private var hideWork: DispatchWorkItem?
    private var plain: [NSLayoutConstraint] = []
    private var withButton: [NSLayoutConstraint] = []

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 44),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let fx = NSVisualEffectView()
        fx.material = .hudWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 10
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.target = self
        button.action = #selector(pressed)
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(label)
        fx.addSubview(button)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 14),
            label.centerYAnchor.constraint(equalTo: fx.centerYAnchor),
            button.centerYAnchor.constraint(equalTo: fx.centerYAnchor),
        ])
        // A hidden view keeps its constraints, so swap sets rather than hide.
        plain = [label.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -14)]
        withButton = [button.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 10),
                      button.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -10)]
        NSLayoutConstraint.activate(plain)
        panel.contentView = fx
    }

    /// `button`: a title and what it does; the toast hides once it's pressed.
    func show(_ text: String, seconds: Double = 1.8, button title: String? = nil, action: (() -> Void)? = nil) {
        guard layout(text, button: title, action: action) else { return }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        scheduleHide(after: seconds)
    }

    /// Sizes and places the panel without showing it.
    @discardableResult
    func layout(_ text: String, button title: String? = nil, action: (() -> Void)? = nil) -> Bool {
        label.stringValue = text
        self.action = title == nil ? nil : action
        button.isHidden = title == nil
        NSLayoutConstraint.deactivate(title == nil ? withButton : plain)
        NSLayoutConstraint.activate(title == nil ? plain : withButton)
        button.title = title ?? ""
        panel.ignoresMouseEvents = title == nil
        let extra = title == nil ? 0 : button.intrinsicContentSize.width + 6   // 10 gap + 10 inset - 14 inset
        let width = min(max(label.intrinsicContentSize.width + 28 + extra, 160), 600)
        guard let screen = NSScreen.main else { return false }
        let f = screen.visibleFrame
        panel.setFrame(NSRect(x: f.midX - width / 2, y: f.maxY - 56, width: width, height: 40), display: false)
        return true
    }

    private func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; self?.panel.animator().alphaValue = 0 },
                                                 completionHandler: { self?.panel.orderOut(nil) })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    @objc private func pressed() {
        let a = action
        action = nil
        scheduleHide(after: 0)
        a?()
    }
}

/// The panel never becomes key, so a plain button would spend the first
/// click activating the window.
private final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
