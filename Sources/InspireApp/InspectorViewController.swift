import AppKit
import Foundation
import InspireCore

/// 右侧检查器（ui-p0 S2.2）：预览 → 标题 → 星级 → 主色 → 注释 → 链接 → 标签 chips
/// → 文件夹 chips → AI 元数据 → 基本信息 → 导出原件。
/// 标题/注释/链接一律失焦提交（Enter 同义），提交目标是「编辑开始时那条素材」，
/// 因为选中集可能在失焦过程中就已经换了。
final class InspectorViewController: NSViewController {
    /// 星级沿用选中集语义（详情窗与主网格选中同步，这里拿不到 id 也无歧义）。
    var onStarChange: ((Int) -> Void)?
    var onTitleCommit: ((String, String) -> Void)?
    var onAnnotationCommit: ((String, String) -> Void)?
    var onURLCommit: ((String, String) -> Void)?
    var onTagAdd: ((String, [String]) -> Void)?
    var onTagRemove: ((String, String) -> Void)?
    var onFolderAdd: ((String, String) -> Void)?
    var onFolderRemove: ((String, String) -> Void)?
    var onExportOriginal: ((String) -> Void)?
    var onCopyHex: ((String) -> Void)?
    /// 点击色块/色名：按该色全库筛选（M5 S3）。
    var onColorFilter: ((String) -> Void)?

    private static let columnWidth: CGFloat = 240
    private static let chipFont = NSFont.systemFont(ofSize: 11)

    private let env: AppEnvironment
    private let stack = NSStackView()
    private let scrollView = NSScrollView()
    private let previewContainer = NSView()
    private let previewImageView = NSImageView()
    private let previewPlaceholder = NSTextField(labelWithString: "—")

    private let titleField = NSTextField()
    private let starRow = NSStackView()
    private let paletteStack = NSStackView()
    private let annotationScroll = NSScrollView()
    private let annotationView = NSTextView()
    private let annotationPlaceholder = NSTextField(labelWithString: L10n.t("添加注释"))
    private let urlField = NSTextField()
    private let tagChips = NSStackView()
    private let folderChips = NSStackView()
    private let tagInput = NSTextField()
    private let tagAddButton = NSButton()
    private let folderAddButton = NSButton()
    private let exportButton = NSButton()
    private let sizeLabel = NSTextField(labelWithString: "—")
    private let formatLabel = NSTextField(labelWithString: "—")
    private let bytesLabel = NSTextField(labelWithString: "—")
    private let timeLabel = NSTextField(labelWithString: "—")
    private let shaLabel = NSTextField(labelWithString: "—")
    private let integrityLabel = NSTextField(labelWithString: "—")
    private let aiStack = NSStackView()
    private let pluginStack = NSStackView()
    /// 检查器插件面板必须强持有，否则窗口关闭前就被释放。
    private var inspectorPanels: [PluginInspectorPanelController] = []

    private var starButtons: [NSButton] = []
    private var currentID: String?
    /// 编辑开始时锁定的素材 ID（见类注释）。
    private var editingID: String?
    /// NSTextView 没有 currentEditor：注释区是否在编辑只能自己记。
    private var isEditingAnnotation = false
    /// 标签输入收尾中：失焦提交 → 隐藏输入框 → 又触发失焦，必须挡一层重入。
    private var isFinishingTagInput = false
    /// 上次渲染出的值：提交前比对，避免 Enter + 失焦双份写盘。
    private var shownName = ""
    private var shownAnnotation = ""
    private var shownURL = ""
    /// 关窗/退出兜底（M1）：编辑中的内容不会自己失焦，得靠通知补提交。
    private var hasLifecycleObservers = false

    init(env: AppEnvironment) {
        self.env = env
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView()

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false

        titleField.placeholderString = "标题"
        titleField.font = .boldSystemFont(ofSize: 13)
        titleField.delegate = self
        titleField.target = self
        titleField.action = #selector(titleCommitted)
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true

        starRow.orientation = .horizontal
        starRow.spacing = 2
        for i in 1...5 {
            let b = NSButton(title: "★", target: self, action: #selector(starClicked(_:)))
            b.tag = i
            b.bezelStyle = .inline
            b.font = .systemFont(ofSize: 16)
            starButtons.append(b)
            starRow.addArrangedSubview(b)
        }
        let clear = NSButton(title: "0", target: self, action: #selector(starClicked(_:)))
        clear.tag = 0
        clear.bezelStyle = .inline
        clear.toolTip = "清除星级"
        starButtons.append(clear)
        starRow.addArrangedSubview(clear)

        paletteStack.orientation = .vertical
        paletteStack.spacing = 4
        paletteStack.alignment = .leading

        urlField.placeholderString = "http://"
        urlField.font = .systemFont(ofSize: 11)
        urlField.delegate = self
        urlField.target = self
        urlField.action = #selector(urlCommitted)
        urlField.translatesAutoresizingMaskIntoConstraints = false
        urlField.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true

        tagInput.placeholderString = "标签名，回车确认"
        tagInput.font = .systemFont(ofSize: 11)
        tagInput.delegate = self
        tagInput.target = self
        tagInput.action = #selector(tagInputCommitted)
        tagInput.isHidden = true
        tagInput.translatesAutoresizingMaskIntoConstraints = false
        tagInput.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true

        for flow in [tagChips, folderChips] {
            flow.orientation = .vertical
            flow.spacing = 4
            flow.alignment = .leading
            flow.translatesAutoresizingMaskIntoConstraints = false
        }

        tagAddButton.title = "＋ 添加标签"
        tagAddButton.bezelStyle = .inline
        tagAddButton.font = .systemFont(ofSize: 11)
        tagAddButton.alignment = .left
        tagAddButton.target = self
        tagAddButton.action = #selector(tagAddClicked)
        tagAddButton.translatesAutoresizingMaskIntoConstraints = false

        folderAddButton.title = "＋ 添加文件夹"
        folderAddButton.bezelStyle = .inline
        folderAddButton.font = .systemFont(ofSize: 11)
        folderAddButton.alignment = .left
        folderAddButton.target = self
        folderAddButton.action = #selector(folderAddClicked(_:))
        folderAddButton.translatesAutoresizingMaskIntoConstraints = false

        exportButton.title = "导出原件…"
        exportButton.bezelStyle = .rounded
        exportButton.target = self
        exportButton.action = #selector(exportClicked)
        exportButton.translatesAutoresizingMaskIntoConstraints = false
        exportButton.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true

        aiStack.orientation = .vertical
        aiStack.spacing = 3
        aiStack.alignment = .leading
        aiStack.translatesAutoresizingMaskIntoConstraints = false
        aiStack.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true

        pluginStack.orientation = .vertical
        pluginStack.spacing = 4
        pluginStack.alignment = .leading
        pluginStack.translatesAutoresizingMaskIntoConstraints = false
        pluginStack.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true

        for label in [sizeLabel, formatLabel, bytesLabel, timeLabel, shaLabel, integrityLabel] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 1
        }

        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.wantsLayer = true
        previewContainer.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        previewContainer.layer?.cornerRadius = 6

        previewImageView.imageScaling = .scaleProportionallyUpOrDown
        previewImageView.translatesAutoresizingMaskIntoConstraints = false

        previewPlaceholder.alignment = .center
        previewPlaceholder.font = .systemFont(ofSize: 28)
        previewPlaceholder.textColor = .tertiaryLabelColor
        previewPlaceholder.translatesAutoresizingMaskIntoConstraints = false

        previewContainer.addSubview(previewImageView)
        previewContainer.addSubview(previewPlaceholder)
        NSLayoutConstraint.activate([
            previewContainer.heightAnchor.constraint(equalToConstant: 200),
            previewContainer.widthAnchor.constraint(equalToConstant: Self.columnWidth),
            previewImageView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
            previewImageView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
            previewImageView.topAnchor.constraint(equalTo: previewContainer.topAnchor),
            previewImageView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
            previewPlaceholder.centerXAnchor.constraint(equalTo: previewContainer.centerXAnchor),
            previewPlaceholder.centerYAnchor.constraint(equalTo: previewContainer.centerYAnchor),
        ])

        let annotationContainer = makeAnnotationScroll()

        stack.addArrangedSubview(previewContainer)
        stack.addArrangedSubview(section("标题"))
        stack.addArrangedSubview(titleField)
        stack.addArrangedSubview(section("星级"))
        stack.addArrangedSubview(starRow)
        stack.addArrangedSubview(section("主色（点击复制）"))
        stack.addArrangedSubview(paletteStack)
        stack.addArrangedSubview(section("注释"))
        stack.addArrangedSubview(annotationContainer)
        stack.addArrangedSubview(section("链接"))
        stack.addArrangedSubview(urlField)
        stack.addArrangedSubview(section("标签"))
        stack.addArrangedSubview(tagChips)
        stack.addArrangedSubview(tagInput)
        stack.addArrangedSubview(tagAddButton)
        stack.addArrangedSubview(section("文件夹"))
        stack.addArrangedSubview(folderChips)
        stack.addArrangedSubview(folderAddButton)
        stack.addArrangedSubview(section("AI 打标"))
        stack.addArrangedSubview(aiStack)
        stack.addArrangedSubview(section("基本信息"))
        stack.addArrangedSubview(sizeLabel)
        stack.addArrangedSubview(formatLabel)
        stack.addArrangedSubview(bytesLabel)
        stack.addArrangedSubview(timeLabel)
        stack.addArrangedSubview(section("SHA-256"))
        stack.addArrangedSubview(shaLabel)
        stack.addArrangedSubview(integrityLabel)
        stack.addArrangedSubview(section("插件"))
        stack.addArrangedSubview(pluginStack)
        stack.addArrangedSubview(exportButton)

        // NSStackView 非 flipped：直接当 documentView 时内容变长会把视口顶到底部，
        // 选中素材后看不到缩略图/标题。套一层 flipped 容器把原点拉回左上。
        let document = FlippedDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.documentView = document

        root.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        view = root
        renderInspectorPlugins()
        showEmpty()
    }

    private func section(_ title: String) -> NSTextField {
        let f = NSTextField(labelWithString: title)
        f.font = .boldSystemFont(ofSize: 11)
        f.textColor = .tertiaryLabelColor
        return f
    }

    /// 注释区：NSTextView 无 placeholder，用叠在上层的 label 在空文本时顶替。
    private func makeAnnotationScroll() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        annotationView.isEditable = true
        annotationView.isRichText = false
        annotationView.font = .systemFont(ofSize: 12)
        annotationView.delegate = self
        annotationView.allowsUndo = true
        annotationView.textContainerInset = NSSize(width: 4, height: 4)
        // NSTextView 作 documentView 时不能用 Auto Layout 尺寸（会退化成 0×0，
        // 看着有边框却点不进去）：按经典 NSScrollView 方案给 frame + autoresizing。
        annotationView.isVerticallyResizable = true
        annotationView.isHorizontallyResizable = false
        annotationView.autoresizingMask = [.width]
        annotationView.minSize = NSSize(width: 0, height: 0)
        annotationView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        annotationView.textContainer?.widthTracksTextView = true
        annotationView.textContainer?.containerSize = NSSize(
            width: Self.columnWidth, height: CGFloat.greatestFiniteMagnitude)
        annotationView.frame = NSRect(
            x: 0, y: 0, width: Self.columnWidth - 2, height: 80)

        annotationPlaceholder.font = .systemFont(ofSize: 12)
        annotationPlaceholder.textColor = .placeholderTextColor
        annotationPlaceholder.translatesAutoresizingMaskIntoConstraints = false

        annotationScroll.translatesAutoresizingMaskIntoConstraints = false
        annotationScroll.hasVerticalScroller = true
        annotationScroll.borderType = .bezelBorder
        annotationScroll.documentView = annotationView
        annotationScroll.drawsBackground = true

        container.addSubview(annotationScroll)
        container.addSubview(annotationPlaceholder)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 84),
            container.widthAnchor.constraint(equalToConstant: Self.columnWidth),
            annotationScroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            annotationScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            annotationScroll.topAnchor.constraint(equalTo: container.topAnchor),
            annotationScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            annotationPlaceholder.leadingAnchor.constraint(
                equalTo: container.leadingAnchor, constant: 9),
            annotationPlaceholder.topAnchor.constraint(
                equalTo: container.topAnchor, constant: 6),
        ])
        return container
    }

    // MARK: - 渲染

    /// 编辑中的内容平时靠失焦提交；窗口关闭/应用退出不会失焦，只能在通知里补一手（M1）。
    /// 观察者随检查器常驻（与主窗同生命周期），不摘除；回调只弱引用 self。
    override func viewDidAppear() {
        super.viewDidAppear()
        guard !hasLifecycleObservers else { return }
        hasLifecycleObservers = true
        let center = NotificationCenter.default
        if let window = view.window {
            center.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                // 通知投递在主队列，闭包本身 nonisolated——显式断言。
                MainActor.assumeIsolated { self?.commitPendingEdit() }
            }
        }
        center.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.commitPendingEdit() }
        }
    }

    func showEmpty() {
        commitPendingEdit()
        currentID = nil
        editingID = nil
        isEditingAnnotation = false
        previewImageView.image = nil
        previewPlaceholder.isHidden = false
        shownName = ""
        shownAnnotation = ""
        shownURL = ""
        titleField.stringValue = ""
        titleField.placeholderString = "未选中素材"
        titleField.isEditable = false
        annotationView.string = ""
        annotationPlaceholder.isHidden = false
        urlField.stringValue = ""
        urlField.isEditable = false
        tagInput.stringValue = ""
        tagInput.isHidden = true
        sizeLabel.stringValue = "—"
        formatLabel.stringValue = "—"
        bytesLabel.stringValue = "—"
        timeLabel.stringValue = "—"
        shaLabel.stringValue = "—"
        integrityLabel.stringValue = Self.integrityText(env: env)
        exportButton.isEnabled = false
        folderAddButton.isEnabled = false
        setStars(0)
        paletteStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        renderChips(tagChips, entries: [])
        renderChips(folderChips, entries: [])
        renderAI(nil, placeholder: "—")
    }

    func show(item id: String) {
        guard let meta = env.item(id: id) else {
            showEmpty()
            return
        }
        // 切素材前先收掉上一份编辑：否则渲染新素材会把用户刚输入的内容直接盖掉。
        commitPendingEdit()
        currentID = id
        loadPreview(id: id)

        shownName = meta.name
        if titleField.currentEditor() == nil {
            titleField.stringValue = meta.name
        }
        titleField.placeholderString = "标题"
        titleField.isEditable = true

        shownAnnotation = meta.annotation
        if !isEditingAnnotation {
            annotationView.string = meta.annotation
        }
        annotationPlaceholder.isHidden = !meta.annotation.isEmpty

        shownURL = meta.url
        if urlField.currentEditor() == nil {
            urlField.stringValue = meta.url
        }
        urlField.isEditable = true

        sizeLabel.stringValue = "\(meta.width) × \(meta.height) px"
        formatLabel.stringValue = meta.ext.uppercased()
        bytesLabel.stringValue = ByteCountFormat.string(meta.size)
        timeLabel.stringValue =
            "创建 \(TimeFormat.string(meta.btime)) · 修改 \(TimeFormat.string(meta.mtime))"
        setStars(meta.star ?? 0)

        let inspire = env.inspire(id: id)
        shaLabel.stringValue = inspire?.sha256 ?? "—"
        integrityLabel.stringValue = Self.integrityText(env: env)

        exportButton.isEnabled = true
        folderAddButton.isEnabled = !env.folders.isEmpty

        paletteStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let colors = inspire?.palette10 ?? []
        if colors.isEmpty {
            paletteStack.addArrangedSubview(NSTextField(labelWithString: L10n.t("无色板")))
        } else {
            for c in colors.prefix(10) {
                paletteStack.addArrangedSubview(makeSwatch(c))
            }
        }

        // 显示中文名，payload 仍是原始标签：删除/筛选都按原始值走。
        renderChips(
            tagChips,
            entries: meta.tags.map {
                (title: TagVocabulary.displayName(for: $0), payload: $0)
            })
        renderChips(
            folderChips,
            entries: meta.folders.map { (title: folderName($0), payload: $0) })
        renderAI(inspire?.ai)
        renderInspectorPlugins()
    }

    /// 巡检完成后刷新（菜单「库 ▸ 完整性巡检」回调）。
    func refreshIntegrity() {
        integrityLabel.stringValue = Self.integrityText(env: env)
    }

    private func folderName(_ id: String) -> String {
        env.folders.first { $0.id == id }?.name ?? id
    }

    /// 顶部预览：异步加载库内缩略图（无则原图降级，ThumbnailCache 已实现）；
    /// 回调校验 currentID 防快速切换选中时旧图覆盖新图。
    private func loadPreview(id: String) {
        guard let store = env.store else {
            previewImageView.image = nil
            previewPlaceholder.isHidden = false
            return
        }
        previewPlaceholder.isHidden = false
        ThumbnailCache.shared.request(id: id, store: store) { [weak self] image in
            guard let self, self.currentID == id else { return }
            self.previewImageView.image = image
            self.previewPlaceholder.isHidden = image != nil
        }
    }

    /// 完整性区 = 库级真实巡检结果（上次巡检时间 + 通过/失败 + 计数），
    /// 不再只显单素材 lastCheck 时间（消 M2 残余 M15）。
    private static func integrityText(env: AppEnvironment) -> String {
        guard let store = env.store,
            let record = IntegrityCheckStore.load(from: store)
        else {
            return "未巡检（库 ▸ 完整性巡检）"
        }
        guard record.checkedAt > 0 else { return "未巡检（库 ▸ 完整性巡检）" }
        let verdict = record.isClean ? "通过" : "失败"
        return "上次巡检 \(TimeFormat.string(record.checkedAt)) · \(verdict)"
            + "（通过 \(record.okCount) · 损坏 \(record.mismatchCount + record.unreadableCount)"
            + " · 丢失 \(record.missingCount)）"
    }

    // MARK: - chips

    private func renderChips(_ flow: NSStackView, entries: [(title: String, payload: String)]) {
        flow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !entries.isEmpty else {
            let empty = NSTextField(labelWithString: "—")
            empty.font = .systemFont(ofSize: 11)
            empty.textColor = .secondaryLabelColor
            flow.addArrangedSubview(empty)
            return
        }
        let isTag = flow === tagChips
        var rows: [[NSView]] = [[]]
        var rowWidth: CGFloat = 0
        for entry in entries {
            let width = chipWidth(entry.title)
            if rowWidth > 0, rowWidth + width > Self.columnWidth {
                rows.append([])
                rowWidth = 0
            }
            let chip = makeChip(
                title: entry.title, payload: entry.payload,
                remove: isTag ? #selector(removeTagClicked(_:)) : #selector(removeFolderClicked(_:)))
            rows[rows.count - 1].append(chip)
            rowWidth += width + 4
        }
        for row in rows where !row.isEmpty {
            let rowStack = NSStackView()
            rowStack.orientation = .horizontal
            rowStack.spacing = 4
            rowStack.alignment = .centerY
            for chip in row { rowStack.addArrangedSubview(chip) }
            flow.addArrangedSubview(rowStack)
        }
    }

    private func chipWidth(_ title: String) -> CGFloat {
        let text = (title as NSString).size(withAttributes: [.font: Self.chipFont]).width
        return min(Self.columnWidth, ceil(text) + 28)
    }

    private func makeChip(title: String, payload: String, remove: Selector) -> NSView {
        let chip = NSView()
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.wantsLayer = true
        chip.layer?.cornerRadius = 4
        chip.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.4).cgColor

        let label = NSTextField(labelWithString: title)
        label.font = Self.chipFont
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        let close = NSButton(title: "✕", target: self, action: remove)
        close.isBordered = false
        close.font = .systemFont(ofSize: 9)
        close.contentTintColor = .secondaryLabelColor
        close.identifier = NSUserInterfaceItemIdentifier(payload)
        close.toolTip = "移除"
        close.translatesAutoresizingMaskIntoConstraints = false

        chip.addSubview(label)
        chip.addSubview(close)
        NSLayoutConstraint.activate([
            chip.widthAnchor.constraint(equalToConstant: chipWidth(title)),
            chip.heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -3),
            close.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 14),
            label.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -2),
        ])
        return chip
    }

    // MARK: - AI 打标区（S2.5）

    private func renderAI(_ ai: AIAnalysis?, placeholder: String = "未打标") {
        aiStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let ai else {
            aiStack.addArrangedSubview(aiLine(placeholder, secondary: true))
            return
        }

        if ai.status != .done {
            var text: String
            switch ai.status {
            case .failed: text = "状态: 失败"
            case .skipped: text = "状态: 跳过"
            case .pending: text = "状态: 等待"
            case .running: text = "状态: 运行中"
            case .done: text = ""
            }
            if let error = ai.error, !error.isEmpty {
                text += "（\(error)）"
            }
            aiStack.addArrangedSubview(aiLine(text, secondary: true))
        }

        if !ai.objects.isEmpty {
            // 标签只露名字：置信度是模型内部量，对找图没有意义（M5 S2）。
            let names = ai.objects.map(\.label).joined(separator: "、")
            let line = aiLine("物品: \(names)")
            line.toolTip = ai.objects.map {
                "\($0.label) \(String(format: "%.0f%%", $0.confidence * 100))"
            }.joined(separator: "\n")
            aiStack.addArrangedSubview(line)
        }

        if let style = ai.style {
            var text = "风格: "
            text += style.labels.isEmpty ? "—" : style.labels.joined(separator: "、")
            if let mood = style.mood, !mood.isEmpty {
                text += " · 氛围: \(mood)"
            }
            aiStack.addArrangedSubview(aiLine(text))
        }

        if let holiday = ai.holiday {
            if holiday.isHoliday, let name = holiday.name {
                var text = "节日: \(name)"
                if !holiday.evidence.isEmpty {
                    text += " · 依据: \(holiday.evidence.joined(separator: "、"))"
                }
                aiStack.addArrangedSubview(aiLine(text))
            } else {
                aiStack.addArrangedSubview(aiLine("节日: 否"))
            }
        }

        for font in ai.fonts {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 6
            let main = NSTextField(labelWithString: font.name)
            main.font = .systemFont(ofSize: 11)
            main.toolTip = "相似度 \(String(format: "%.0f%%", font.confidence * 100))"
            // 字体维红线：只做「相似推荐」，不作确证表述（S2.4）；展示前消毒兜底。
            let note = NSTextField(
                labelWithString: PromptSanitizer.sanitizeFontNote(font.note ?? ""))
            note.font = .systemFont(ofSize: 10)
            note.textColor = .secondaryLabelColor
            row.addArrangedSubview(main)
            row.addArrangedSubview(note)
            aiStack.addArrangedSubview(row)
        }

        aiStack.addArrangedSubview(
            aiLine("后端 \(ai.backend) · \(TimeFormat.string(ai.analyzedAt))", secondary: true))
    }

    // MARK: - 检查器插件（v0.1.2 S2.2）

    private func renderInspectorPlugins() {
        pluginStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let records: [PluginRecord]
        do {
            records = try PluginStore().list()
                .filter { $0.enabled && $0.manifest.kind == .inspector }
        } catch {
            NSLog("inspector: plugin list failed: \(error)")
            records = []
        }
        guard !records.isEmpty else {
            let empty = NSTextField(labelWithString: L10n.t("无检查器插件"))
            empty.font = .systemFont(ofSize: 10)
            empty.textColor = .secondaryLabelColor
            pluginStack.addArrangedSubview(empty)
            return
        }
        for record in records {
            let button = NSButton(
                title: record.manifest.name, target: self,
                action: #selector(openInspectorPlugin(_:)))
            button.bezelStyle = .rounded
            button.font = .systemFont(ofSize: 11)
            button.identifier = NSUserInterfaceItemIdentifier(record.manifest.id)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true
            pluginStack.addArrangedSubview(button)
        }
    }

    @objc private func openInspectorPlugin(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let store = PluginStore()
        do {
            guard let record = try store.list().first(where: { $0.manifest.id == id })
            else { return }
            let panel = PluginInspectorPanelController(store: store, record: record)
            panel.selectedIDsProvider = { [weak self] in
                guard let self, let current = self.currentID else { return [] }
                return [current]
            }
            panel.onLibraryMutated = { [weak self] in
                guard let self else { return }
                do {
                    try self.env.reloadLibraryData()
                } catch {
                    NSLog("inspector plugin reload failed: \(error)")
                }
                if let current = self.currentID { self.show(item: current) }
            }
            panel.onClose = { [weak self, weak panel] in
                guard let self, let panel else { return }
                self.inspectorPanels.removeAll { $0 === panel }
            }
            inspectorPanels.append(panel)
            panel.present(relativeTo: view.window)
        } catch {
            NSLog("inspector plugin open failed: \(error)")
        }
    }

    private func aiLine(_ text: String, secondary: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        if secondary {
            label.textColor = .secondaryLabelColor
        }
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = Self.columnWidth
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true
        return label
    }

    private func makeSwatch(_ color: NamedColor) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = (NSColor.fromInspireHex(color.hex) ?? .gray).cgColor
        box.layer?.cornerRadius = 3
        box.layer?.borderWidth = 1
        box.layer?.borderColor = NSColor.separatorColor.cgColor
        box.translatesAutoresizingMaskIntoConstraints = false
        // 占比只进 tooltip：色板是找图入口，不是统计面板（M5 S2）。
        box.toolTip = "\(color.name) \(color.hex) · 占比 \(String(format: "%.0f%%", color.pct))"
        box.identifier = NSUserInterfaceItemIdentifier(color.hex)
        let label = NSTextField(labelWithString: "\(color.name)  \(color.hex)")
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.toolTip = box.toolTip
        label.identifier = NSUserInterfaceItemIdentifier(color.hex)
        label.translatesAutoresizingMaskIntoConstraints = false
        let button = NSButton(title: "复制", target: self, action: #selector(copySwatch(_:)))
        button.bezelStyle = .inline
        button.toolTip = "复制 \(color.hex)"
        button.identifier = NSUserInterfaceItemIdentifier(color.hex)
        button.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(box)
        row.addSubview(label)
        row.addSubview(button)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            box.widthAnchor.constraint(equalToConstant: 28),
            box.heightAnchor.constraint(equalToConstant: 18),
            box.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: box.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            button.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
            row.heightAnchor.constraint(equalToConstant: 22),
            row.widthAnchor.constraint(equalToConstant: Self.columnWidth),
        ])
        // 点击色块/色名 = 按此色全库筛选（M5 S3）。复制留在右侧按钮与右键菜单，
        // 否则「点颜色」只会复制，永远进不到找图路径。
        let tap = NSClickGestureRecognizer(target: self, action: #selector(swatchFilterTapped(_:)))
        label.addGestureRecognizer(tap)
        box.addGestureRecognizer(
            NSClickGestureRecognizer(target: self, action: #selector(swatchFilterTapped(_:))))
        let menu = makeSwatchMenu(hex: color.hex)
        box.menu = menu
        label.menu = menu
        return row
    }

    private func makeSwatchMenu(hex: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let filter = NSMenuItem(
            title: "按此颜色筛选", action: #selector(swatchFilterMenu(_:)), keyEquivalent: "")
        filter.target = self
        filter.representedObject = hex
        menu.addItem(filter)
        let copy = NSMenuItem(
            title: "复制 HEX", action: #selector(swatchCopyMenu(_:)), keyEquivalent: "")
        copy.target = self
        copy.representedObject = hex
        menu.addItem(copy)
        return menu
    }

    private func setStars(_ value: Int) {
        for b in starButtons {
            b.state = b.tag <= value && b.tag > 0 ? .on : .off
            if b.tag == 0 {
                b.title = value == 0 ? "0✓" : "0"
            }
        }
    }

    // MARK: - 提交

    @objc private func titleCommitted() {
        commitTitle()
    }

    @objc private func urlCommitted() {
        commitURL()
    }

    private func commitTitle() {
        guard let id = editingID ?? currentID else { return }
        let value = liveText(of: titleField).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value != shownName else { return }
        shownName = value
        onTitleCommit?(id, value)
    }

    private func commitURL() {
        guard let id = editingID ?? currentID else { return }
        let value = liveText(of: urlField).trimmingCharacters(in: .whitespacesAndNewlines)
        guard value != shownURL else { return }
        shownURL = value
        onURLCommit?(id, value)
    }

    /// 编辑中的文本在字段编辑器里，`stringValue` 可能还没同步（关窗时尤其明显）。
    private func liveText(of field: NSTextField) -> String {
        (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
    }

    /// 「编辑中」的内容同步落盘：关窗/退出/切素材三处共用。
    /// 字段编辑器还挂着时不解 editingID —— 迟到的 endEditing 要靠它定位原素材，
    /// 提前解锁会把旧文本写进刚选中的新素材。
    private func commitPendingEdit() {
        guard editingID != nil else { return }
        commitAnnotation()
        commitTitle()
        commitURL()
        // 注释的文本视图本身就是模型，提交后即可退出编辑态（切素材要重渲染新注释）。
        isEditingAnnotation = false
        if titleField.currentEditor() == nil, urlField.currentEditor() == nil {
            editingID = nil
        }
    }

    private func commitAnnotation() {
        guard let id = editingID ?? currentID else { return }
        let raw = annotationView.string
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        annotationPlaceholder.isHidden = !raw.isEmpty
        guard value != shownAnnotation else { return }
        shownAnnotation = value
        // 落盘值已裁首尾空白：视图同步成同一值，避免「看着有换行、库里没有」。
        if raw != value { annotationView.string = value }
        onAnnotationCommit?(id, value)
    }

    @objc private func tagInputCommitted() {
        guard let id = currentID, !isFinishingTagInput else { return }
        isFinishingTagInput = true
        defer { isFinishingTagInput = false }
        let raw = tagInput.stringValue
        tagInput.stringValue = ""
        hideTagInput()
        let tags = raw.split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tags.isEmpty else { return }
        onTagAdd?(id, tags)
    }

    @objc private func tagAddClicked() {
        guard currentID != nil else { return }
        tagInput.isHidden = false
        view.window?.makeFirstResponder(tagInput)
    }

    private func hideTagInput() {
        tagInput.isHidden = true
        if tagInput.currentEditor() != nil {
            // 传 nil 会把窗口的 firstResponder 清空（按键无处可去，整窗像失焦）；
            // 退到根视图，焦点留在检查器里。根视图拒绝时退到窗口，至少不悬在隐藏控件上。
            guard let window = view.window else { return }
            if !window.makeFirstResponder(view) {
                window.makeFirstResponder(window)
            }
        }
    }

    /// 失焦 = 确认（与标题/注释同语义）：输入框里有内容就不该静默丢弃。
    private func endTagInput() {
        guard !tagInput.stringValue.trimmingCharacters(in: .whitespaces).isEmpty else {
            hideTagInput()
            return
        }
        tagInputCommitted()
    }

    @objc private func removeTagClicked(_ sender: NSButton) {
        guard let id = currentID, let tag = sender.identifier?.rawValue, !tag.isEmpty else {
            return
        }
        onTagRemove?(id, tag)
    }

    @objc private func removeFolderClicked(_ sender: NSButton) {
        guard let id = currentID, let folderID = sender.identifier?.rawValue, !folderID.isEmpty
        else { return }
        onFolderRemove?(id, folderID)
    }

    /// 文件夹只能从已有树里选（OrganizeService 对不存在的 folderID 直接报错）。
    @objc private func folderAddClicked(_ sender: NSButton) {
        guard let id = currentID else { return }
        let assigned = Set(env.item(id: id)?.folders ?? [])
        let menu = NSMenu()
        let candidates = env.folders.filter { !assigned.contains($0.id) }
        if candidates.isEmpty {
            let item = NSMenuItem(title: L10n.t("无可添加的文件夹"), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        } else {
            for folder in candidates {
                let item = NSMenuItem(
                    title: folder.name, action: #selector(folderChosen(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = folder.id
                menu.addItem(item)
            }
        }
        menu.popUp(
            positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func folderChosen(_ sender: NSMenuItem) {
        guard let id = currentID, let folderID = sender.representedObject as? String else { return }
        onFolderAdd?(id, folderID)
    }

    @objc private func exportClicked() {
        guard let id = currentID else { return }
        onExportOriginal?(id)
    }

    @objc private func starClicked(_ sender: NSButton) {
        guard currentID != nil else { return }
        onStarChange?(sender.tag)
        setStars(sender.tag)
    }

    @objc private func copySwatch(_ sender: NSButton) {
        guard let hex = sender.identifier?.rawValue, !hex.isEmpty else { return }
        copyHex(hex)
    }

    private func copyHex(_ hex: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hex, forType: .string)
        onCopyHex?(hex)
    }

    @objc private func swatchFilterTapped(_ sender: NSClickGestureRecognizer) {
        guard let hex = sender.view?.identifier?.rawValue, !hex.isEmpty else { return }
        onColorFilter?(hex)
    }

    @objc private func swatchFilterMenu(_ sender: NSMenuItem) {
        guard let hex = sender.representedObject as? String else { return }
        onColorFilter?(hex)
    }

    @objc private func swatchCopyMenu(_ sender: NSMenuItem) {
        guard let hex = sender.representedObject as? String else { return }
        copyHex(hex)
    }
}

// MARK: - 失焦提交

extension InspectorViewController: NSTextFieldDelegate {
    func controlTextDidBeginEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field !== tagInput else { return }
        editingID = currentID
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === tagInput {
            endTagInput()
            return
        }
        // 回车/失去焦点同义；值没变则 commitXxx 内部直接返回。
        if field === titleField {
            commitTitle()
        } else if field === urlField {
            commitURL()
        }
        editingID = nil
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
        guard control === tagInput, selector == #selector(NSResponder.cancelOperation(_:)) else {
            return false
        }
        tagInput.stringValue = ""
        hideTagInput()
        return true
    }
}

extension InspectorViewController: NSTextViewDelegate {
    func textDidBeginEditing(_ notification: Notification) {
        editingID = currentID
        isEditingAnnotation = true
    }

    func textDidEndEditing(_ notification: Notification) {
        commitAnnotation()
        isEditingAnnotation = false
        editingID = nil
    }

    func textDidChange(_ notification: Notification) {
        annotationPlaceholder.isHidden = !annotationView.string.isEmpty
    }
}

/// NSScrollView 的文档视图：flipped 让滚动原点在左上（否则内容增长时视口停在底部）。
private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}
