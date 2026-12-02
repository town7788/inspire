import AppKit
import Foundation
import InspireCore

/// F5 简报模式（spec S1.4）：无边框全屏、纯黑底、等比 contain 居中。
/// `←/→` 与空格切换，`Esc` 退出；单张时方向键不动（不把它变成「原地重绘」的抖动）。
final class BriefingWindowController: NSWindowController {
    var onClose: (() -> Void)?

    private let env: AppEnvironment
    private let canvas = BriefingCanvasView()
    private let caption = NSTextField(labelWithString: "")

    private var ids: [String] = []
    private var index = 0

    init(env: AppEnvironment) {
        self.env = env
        let window = BriefingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = .black
        window.isOpaque = true
        window.hasShadow = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        // 辅助窗口不进系统状态恢复：否则退出再开会被自动重新拉起。
        window.isRestorable = false
        super.init(window: window)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window else { return }
        let content = BriefingKeyView()
        content.onKey = { [weak self] keyCode in
            self?.handleKey(keyCode)
        }

        canvas.translatesAutoresizingMaskIntoConstraints = false

        caption.font = .systemFont(ofSize: 12)
        caption.textColor = NSColor.white.withAlphaComponent(0.7)
        caption.alignment = .center
        caption.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(canvas)
        content.addSubview(caption)
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: content.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            caption.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            caption.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            caption.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
        ])
        window.contentView = content
    }

    /// 从 `start` 索引起播（越界夹到合法区间）。
    func present(ids: [String], start: Int) {
        self.ids = ids
        index = ids.isEmpty ? 0 : min(max(start, 0), ids.count - 1)
        showCurrent()
        window?.setFrame(screenFrame(), display: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(window?.contentView)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeBriefing() {
        window?.orderOut(nil)
        canvas.image = nil
        onClose?()
    }

    private func move(by delta: Int) {
        guard ids.count > 1 else { return }
        index = (index + delta + ids.count) % ids.count
        showCurrent()
    }

    private func showCurrent() {
        guard index >= 0, index < ids.count else {
            canvas.image = nil
            caption.stringValue = ""
            return
        }
        let id = ids[index]
        let image = env.store.flatMap { ThumbnailCache.loadOriginal(id: id, store: $0) }
            ?? ThumbnailCache.shared.cached(id: id)
        canvas.image = image
        let name = env.item(id: id)?.name ?? id
        caption.stringValue = "\(index + 1)/\(ids.count)  \(name)"
    }

    /// 盖住菜单栏与 Dock：简报要的是全屏黑场，不是「最大化窗口」。
    private func screenFrame() -> NSRect {
        let screen = window?.screen ?? NSScreen.main
        return screen?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    }

    private func handleKey(_ keyCode: UInt16) {
        switch keyCode {
        case 53:  // Esc
            closeBriefing()
        case 123:  // ←
            move(by: -1)
        case 124:  // →
            move(by: 1)
        case 49:  // 空格
            move(by: 1)
        default:
            break
        }
    }
}

/// 无边框窗口默认 `canBecomeKey == false`：不重写这个，键盘事件永远到不了画布，
/// Esc/方向键全部失效（实测截屏验收发现）。
final class BriefingWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 简报画布：黑底 + 等比 contain，图片不缩放变形也不溢出。
final class BriefingCanvasView: NSView {
    var image: NSImage? {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let bw = bounds.width, bh = bounds.height
        guard bw > 0, bh > 0 else { return }
        let ratio = min(bw / image.size.width, bh / image.size.height)
        let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        let rect = CGRect(
            x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
            width: size.width, height: size.height)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
    }
}

/// 无边框窗口默认不当第一响应者，键盘事件会跑到背后窗口去；这里统一收口再转成 keyCode。
final class BriefingKeyView: NSView {
    var onKey: ((UInt16) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        onKey?(event.keyCode)
    }

    override func cancelOperation(_ sender: Any?) {
        onKey?(53)
    }
}
