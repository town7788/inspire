import AppKit
import Foundation
import InspireCore

/// 空格快速预览可缩放画布（S2.3）：滚轮/捏合 0.2×–8× 以指针为锚、
/// 双击 1×↔2×、放大后拖拽平移；绘制走 aspect-fit + scale/pan 变换。
final class ZoomPreviewView: NSView {
    var image: NSImage? {
        didSet {
            if oldValue !== image {
                scale = 1
                pan = .zero
            }
            needsDisplay = true
        }
    }

    private var scale: CGFloat = 1
    private var pan = CGPoint.zero
    private var isPanning = false

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    private static let minScale: CGFloat = 0.2
    private static let maxScale: CGFloat = 8

    /// 图像在 scale=1（aspect-fit 居中）时的绘制矩形。
    private func fitRect() -> CGRect? {
        guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
        let bw = bounds.width, bh = bounds.height
        guard bw > 0, bh > 0 else { return nil }
        let ratio = min(bw / image.size.width, bh / image.size.height)
        let w = image.size.width * ratio
        let h = image.size.height * ratio
        return CGRect(
            x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    /// 当前绘制矩形（fit × scale + pan）。
    private func drawRect() -> CGRect? {
        guard let fit = fitRect() else { return nil }
        let w = fit.width * scale
        let h = fit.height * scale
        return CGRect(
            x: fit.midX + pan.x - w / 2, y: fit.midY + pan.y - h / 2,
            width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        guard let image, let r = drawRect() else { return }
        image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
    }

    /// 以视图坐标点 anchor 缩放到 newScale：锚点下的图像位置保持不动。
    private func zoom(to newScale: CGFloat, anchor: CGPoint) {
        let clamped = min(max(newScale, Self.minScale), Self.maxScale)
        guard let fit = fitRect() else {
            scale = clamped
            needsDisplay = true
            return
        }
        let c = CGPoint(x: fit.midX, y: fit.midY)
        // 旧锚点图像坐标 q = (anchor - c - pan) / scale + c；
        // 新 pan' 使 anchor 仍映射到 q：pan' = anchor - c - (anchor - c - pan) * (clamped/scale)。
        let factor = clamped / scale
        pan.x = anchor.x - c.x - (anchor.x - c.x - pan.x) * factor
        pan.y = anchor.y - c.y - (anchor.y - c.y - pan.y) * factor
        scale = clamped
        if abs(scale - 1) < 0.001 {
            scale = 1
            pan = .zero
        }
        clampPan()
        needsDisplay = true
    }

    /// 防图像完全拖出可视区（仍可拖回）。
    private func clampPan() {
        guard let fit = fitRect() else { return }
        let halfW = fit.width * scale / 2
        let halfH = fit.height * scale / 2
        let loX = bounds.minX - fit.midX - halfW
        let hiX = bounds.maxX - fit.midX + halfW
        let loY = bounds.minY - fit.midY - halfH
        let hiY = bounds.maxY - fit.midY + halfH
        pan.x = min(max(pan.x, loX), hiX)
        pan.y = min(max(pan.y, loY), hiY)
    }

    override func scrollWheel(with event: NSEvent) {
        guard image != nil else { return }
        let anchor = convert(event.locationInWindow, from: nil)
        // 滚轮/触控板滚动均走 deltaY；指数映射保证双向连续。
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        let factor = exp(delta * 0.01)
        zoom(to: scale * factor, anchor: anchor)
    }

    override func magnify(with event: NSEvent) {
        guard image != nil else { return }
        let anchor = convert(event.locationInWindow, from: nil)
        zoom(to: scale * (1 + event.magnification), anchor: anchor)
    }

    override func mouseDown(with event: NSEvent) {
        guard image != nil else { return }
        if event.clickCount == 2 {
            let anchor = convert(event.locationInWindow, from: nil)
            // 双击 1×↔2×（S2.3）。
            zoom(to: abs(scale - 1) < 0.01 ? 2 : 1, anchor: anchor)
            return
        }
        // 放大时才允许拖拽平移。
        isPanning = scale > 1
    }

    override func mouseDragged(with event: NSEvent) {
        guard isPanning else { return }
        pan.x += event.deltaX
        pan.y += event.deltaY
        clampPan()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        isPanning = false
    }
}

/// 空格快速预览：自绘 NSPanel 全图；方向键切换，Esc 退出。
final class PreviewPanelController: NSWindowController {
    private let env: AppEnvironment
    private let zoomView = ZoomPreviewView()
    private let caption = NSTextField(labelWithString: "")
    private var ids: [String] = []
    private var index: Int = 0
    var onClose: (() -> Void)?
    var onRequestSelection: ((String) -> Void)?

    init(env: AppEnvironment) {
        self.env = env
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "快速预览"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .black
        panel.isOpaque = true
        super.init(window: panel)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let panel = window else { return }
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false

        zoomView.wantsLayer = true
        zoomView.layer?.backgroundColor = NSColor.black.cgColor
        zoomView.translatesAutoresizingMaskIntoConstraints = false

        caption.textColor = .white
        caption.font = .systemFont(ofSize: 13)
        caption.alignment = .center
        caption.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(zoomView)
        content.addSubview(caption)
        panel.contentView = content

        NSLayoutConstraint.activate([
            zoomView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            zoomView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            zoomView.topAnchor.constraint(equalTo: content.topAnchor),
            zoomView.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -8),
            caption.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            caption.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            caption.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            caption.heightAnchor.constraint(equalToConstant: 28),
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
        showImage(at: index)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func move(by delta: Int) {
        guard !ids.isEmpty else { return }
        index = (index + delta + ids.count) % ids.count
        showImage(at: index)
    }

    func closePreview() {
        window?.orderOut(nil)
        onClose?()
    }

    private func showImage(at i: Int) {
        guard i >= 0, i < ids.count else { return }
        let id = ids[i]
        onRequestSelection?(id)
        guard let store = env.store else { return }
        // 预览允许读原图（非滚动路径）
        let image = ThumbnailCache.loadOriginal(id: id, store: store)
            ?? ThumbnailCache.shared.cached(id: id)
        // 换图重置缩放/平移（ZoomPreviewView.image didSet）。
        zoomView.image = image
        let meta = env.item(id: id)
        caption.stringValue = "\(i + 1)/\(ids.count)  \(meta?.name ?? id)"
    }

    override func cancelOperation(_ sender: Any?) {
        closePreview()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:  // Esc
            closePreview()
        case 123:
            move(by: -1)
        case 124:
            move(by: 1)
        case 49:  // space toggle close
            closePreview()
        default:
            super.keyDown(with: event)
        }
    }
}
