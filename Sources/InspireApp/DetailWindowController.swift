import AppKit
import Foundation
import InspireCore

/// 详情模式窗口：自由缩放 + Alt+滚轮聚焦缩放 + 方向键切换；检查器常驻。
final class DetailWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    var onSelectionChange: ((String) -> Void)?

    private let env: AppEnvironment
    private let imageView = NSImageView()
    private let scrollView = NSScrollView()
    private let inspector: InspectorViewController
    private var ids: [String] = []
    private var index: Int = 0
    private var scale: CGFloat = 1.0
    private let caption = NSTextField(labelWithString: "")

    init(env: AppEnvironment, inspector: InspectorViewController) {
        self.env = env
        self.inspector = inspector
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "详情"
        super.init(window: window)
        window.delegate = self
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window else { return }
        let split = NSSplitView()
        split.translatesAutoresizingMaskIntoConstraints = false
        split.dividerStyle = .thin

        let left = NSView()
        left.translatesAutoresizingMaskIntoConstraints = false

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        imageView.imageScaling = .scaleAxesIndependently
        imageView.translatesAutoresizingMaskIntoConstraints = false

        let clip = NSClipView()
        clip.documentView = imageView
        clip.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentView = clip
        scrollView.documentView = imageView

        caption.font = .systemFont(ofSize: 12)
        caption.textColor = .secondaryLabelColor
        caption.alignment = .center
        caption.translatesAutoresizingMaskIntoConstraints = false

        left.addSubview(scrollView)
        left.addSubview(caption)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: left.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -4),
            caption.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            caption.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            caption.bottomAnchor.constraint(equalTo: left.bottomAnchor),
            caption.heightAnchor.constraint(equalToConstant: 24),
        ])

        let right = inspector.view
        right.translatesAutoresizingMaskIntoConstraints = false
        right.widthAnchor.constraint(equalToConstant: 280).isActive = true

        split.addArrangedSubview(left)
        split.addArrangedSubview(right)

        window.contentView = split
        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            split.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            split.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor),
        ])
    }

    func present(ids: [String], selectedID: String?) {
        self.ids = ids
        if let sel = selectedID, let i = ids.firstIndex(of: sel) {
            index = i
        } else {
            index = 0
        }
        guard !ids.isEmpty else { return }
        showCurrent()
        window?.makeKeyAndOrderFront(nil)
    }

    func move(by delta: Int) {
        guard !ids.isEmpty else { return }
        index = (index + delta + ids.count) % ids.count
        showCurrent()
    }

    private func showCurrent() {
        guard index >= 0, index < ids.count else { return }
        let id = ids[index]
        onSelectionChange?(id)
        inspector.show(item: id)
        guard let store = env.store else { return }
        let image = ThumbnailCache.loadOriginal(id: id, store: store)
        imageView.image = image
        scale = 1.0
        fitImage()
        let meta = env.item(id: id)
        caption.stringValue = "\(index + 1)/\(ids.count)  \(meta?.name ?? id)  —  Alt+滚轮缩放，方向键切换"
        window?.title = "详情 — \(meta?.name ?? id)"
    }

    private func fitImage() {
        guard let img = imageView.image else { return }
        let bounds = scrollView.contentView.bounds
        guard img.size.width > 0, img.size.height > 0, bounds.width > 0 else { return }
        let sx = bounds.width / img.size.width
        let sy = bounds.height / img.size.height
        let fit = min(sx, sy)
        let w = img.size.width * fit * scale
        let h = img.size.height * fit * scale
        imageView.frame = NSRect(x: 0, y: 0, width: w, height: h)
        imageView.imageScaling = .scaleAxesIndependently
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            let dy = event.scrollingDeltaY
            let factor: CGFloat = dy > 0 ? 1.08 : (1.0 / 1.08)
            scale = min(max(scale * factor, 0.1), 8.0)
            fitImage()
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123:
            move(by: -1)
        case 124:
            move(by: 1)
        case 53:
            closeDetail()
        default:
            super.keyDown(with: event)
        }
    }

    func closeDetail() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}
