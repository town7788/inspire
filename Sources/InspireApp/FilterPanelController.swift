import AppKit
import Foundation
import InspireCore

/// 筛选面板：格式/尺寸/评分/时间/标签/文件夹 → ItemFilter。
final class FilterPanelController: NSWindowController {
    var onApply: ((ItemFilter) -> Void)?
    var onClear: (() -> Void)?
    /// 把当前表单内容保存为智能相册（不关闭筛选结果，交由上层弹名称输入）。
    var onSaveSmartAlbum: ((ItemFilter) -> Void)?

    private let extField = NSTextField()
    private let minWidthField = NSTextField()
    private let maxWidthField = NSTextField()
    private let minHeightField = NSTextField()
    private let maxHeightField = NSTextField()
    private let minARField = NSTextField()
    private let maxARField = NSTextField()
    private let minSizeField = NSTextField()
    private let maxSizeField = NSTextField()
    private let minStarField = NSTextField()
    private let maxStarField = NSTextField()
    private let tagsField = NSTextField()
    /// 文件夹条件用下拉：原来要求用户手填 `folderID,folderID`，没人知道该填什么。
    /// 选中即按子树命中（`SearchService.filter` 会把 folderIDs 展开成后代集合）。
    private let folderPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    /// 或条件组（一层）：与主条件取交集，组内任一命中即可。
    private let orTagsField = NSTextField()
    private let orMinStarField = NSTextField()
    private var availableFolders: [FolderRecord] = []
    private let createdFromField = NSTextField()
    private let createdToField = NSTextField()
    private let modifiedFromField = NSTextField()
    private let modifiedToField = NSTextField()
    private let tagMode = NSSegmentedControl(
        labels: ["AND（全部）", "OR（任一）"], trackingMode: .selectOne, target: nil,
        action: nil)
    private let includeDeleted = NSButton(checkboxWithTitle: "包含回收站", target: nil, action: nil)

    private let landscapeToggle = NSButton(
        checkboxWithTitle: "横图 landscape", target: nil, action: nil)
    private let portraitToggle = NSButton(
        checkboxWithTitle: "竖图 portrait", target: nil, action: nil)
    private let squareToggle = NSButton(
        checkboxWithTitle: "方图 square", target: nil, action: nil)
    private let colorHexField = NSTextField()
    private let colorThresholdField = NSTextField()
    private let annotationField = NSTextField()
    private let urlField = NSTextField()
    private let excludeExtsField = NSTextField()
    private let excludeTagsField = NSTextField()

    init() {
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 820),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "筛选"
        super.init(window: window)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func labeled(_ title: String, _ field: NSTextField, placeholder: String = "") {
        // helper used during build
        field.placeholderString = placeholder
        _ = title
    }

    private func buildUI() {
        guard let window else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false

        func label(_ s: String) -> NSTextField {
            let t = NSTextField(labelWithString: s)
            t.font = .boldSystemFont(ofSize: 12)
            return t
        }
        func row(_ title: String, _ fields: NSTextField...) -> NSStackView {
            let r = NSStackView(views: [label(title)] + fields)
            r.orientation = .horizontal
            r.spacing = 8
            for f in fields {
                f.translatesAutoresizingMaskIntoConstraints = false
                f.widthAnchor.constraint(equalToConstant: 88).isActive = true
            }
            return r
        }

        labeled("ext", extField, placeholder: "png,jpg,…")
        labeled("minW", minWidthField, placeholder: "最小宽")
        labeled("maxW", maxWidthField, placeholder: "最大宽")
        labeled("minH", minHeightField, placeholder: "最小高")
        labeled("maxH", maxHeightField, placeholder: "最大高")
        labeled("minAR", minARField, placeholder: "如 1.33")
        labeled("maxAR", maxARField, placeholder: "如 1.78")
        labeled("minKB", minSizeField, placeholder: "最小 KB")
        labeled("maxKB", maxSizeField, placeholder: "最大 KB")
        labeled("minStar", minStarField, placeholder: "0")
        labeled("maxStar", maxStarField, placeholder: "5")
        labeled("tags", tagsField, placeholder: "tag1, tag2")
        labeled("from", createdFromField, placeholder: "YYYY-MM-DD")
        labeled("to", createdToField, placeholder: "YYYY-MM-DD")
        labeled("mfrom", modifiedFromField, placeholder: "YYYY-MM-DD")
        labeled("mto", modifiedToField, placeholder: "YYYY-MM-DD")
        labeled("color", colorHexField, placeholder: "#FF8800")
        labeled("threshold", colorThresholdField, placeholder: "0.10")
        labeled("annotation", annotationField, placeholder: "注释包含子串")
        labeled("url", urlField, placeholder: "链接包含子串")
        labeled("noext", excludeExtsField, placeholder: "gif,mp4,…")
        labeled("notag", excludeTagsField, placeholder: "tag1, tag2")
        tagMode.selectedSegment = 0

        stack.addArrangedSubview(label(L10n.t("格式")))
        stack.addArrangedSubview(extField)
        stack.addArrangedSubview(label(L10n.t("尺寸（px）")))
        stack.addArrangedSubview(row(L10n.t("宽"), minWidthField, maxWidthField))
        stack.addArrangedSubview(row(L10n.t("高"), minHeightField, maxHeightField))
        stack.addArrangedSubview(label(L10n.t("宽高比（min ≤ w/h ≤ max）")))
        stack.addArrangedSubview(row(L10n.t("范围"), minARField, maxARField))
        stack.addArrangedSubview(label(L10n.t("形状（多选，空 = 不限）")))
        let shapeRow = NSStackView(views: [landscapeToggle, portraitToggle, squareToggle])
        shapeRow.orientation = .horizontal
        shapeRow.spacing = 12
        stack.addArrangedSubview(shapeRow)
        stack.addArrangedSubview(label(L10n.t("颜色（hex + OKLab 距离阈值，留空阈值用 0.10）")))
        let colorRow = NSStackView(views: [
            label("hex"), colorHexField, label("≤"), colorThresholdField,
        ])
        colorRow.orientation = .horizontal
        colorRow.spacing = 8
        colorHexField.translatesAutoresizingMaskIntoConstraints = false
        colorHexField.widthAnchor.constraint(equalToConstant: 96).isActive = true
        colorThresholdField.translatesAutoresizingMaskIntoConstraints = false
        colorThresholdField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        stack.addArrangedSubview(colorRow)
        stack.addArrangedSubview(label(L10n.t("大小（KB）")))
        stack.addArrangedSubview(row(L10n.t("范围"), minSizeField, maxSizeField))
        stack.addArrangedSubview(label(L10n.t("评分")))
        stack.addArrangedSubview(row("★", minStarField, maxStarField))
        stack.addArrangedSubview(label(L10n.t("标签（逗号分隔）")))
        stack.addArrangedSubview(tagMode)
        stack.addArrangedSubview(tagsField)
        stack.addArrangedSubview(label(L10n.t("文件夹（含子文件夹）")))
        stack.addArrangedSubview(folderPopUp)
        stack.addArrangedSubview(label(L10n.t("或条件组（任一命中即可，与上面条件取交集）")))
        stack.addArrangedSubview(row(L10n.t("标签任一"), orTagsField))
        stack.addArrangedSubview(row("★ ≥", orMinStarField))
        stack.addArrangedSubview(label(L10n.t("创建时间（epoch ms 或 YYYY-MM-DD）")))
        stack.addArrangedSubview(row(L10n.t("起"), createdFromField, createdToField))
        stack.addArrangedSubview(label(L10n.t("修改时间（epoch ms 或 YYYY-MM-DD）")))
        stack.addArrangedSubview(row(L10n.t("起"), modifiedFromField, modifiedToField))
        stack.addArrangedSubview(label(L10n.t("注释 / 链接（子串，大小写不敏感）")))
        stack.addArrangedSubview(annotationField)
        stack.addArrangedSubview(urlField)
        stack.addArrangedSubview(label(L10n.t("排除扩展名（逗号分隔）")))
        stack.addArrangedSubview(excludeExtsField)
        stack.addArrangedSubview(label(L10n.t("排除标签（命中任一即排除）")))
        stack.addArrangedSubview(excludeTagsField)
        stack.addArrangedSubview(includeDeleted)

        let apply = NSButton(title: "应用", target: self, action: #selector(applyFilter))
        apply.bezelStyle = .rounded
        let clear = NSButton(title: "清除", target: self, action: #selector(clearFilter))
        clear.bezelStyle = .rounded
        let saveAlbum = NSButton(
            title: "保存为智能相册…", target: self, action: #selector(saveAsSmartAlbum))
        saveAlbum.bezelStyle = .rounded
        let buttons = NSStackView(views: [clear, saveAlbum, apply])
        buttons.orientation = .horizontal
        buttons.spacing = 12
        stack.addArrangedSubview(buttons)

        for f in [extField, minWidthField, maxWidthField, minHeightField, maxHeightField,
                  minARField, maxARField, minSizeField, maxSizeField,
                  minStarField, maxStarField, tagsField, folderPopUp, orTagsField,
                  orMinStarField, createdFromField,
                  createdToField, modifiedFromField, modifiedToField,
                  annotationField, urlField, excludeExtsField, excludeTagsField]
        {
            f.translatesAutoresizingMaskIntoConstraints = false
            f.widthAnchor.constraint(equalToConstant: 360).isActive = true
        }

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.documentView = stack

        window.contentView = scroll
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
    }

    private func intOrNil(_ f: NSTextField) -> Int? {
        let s = f.stringValue.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        return Int(s)
    }

    private func doubleOrNil(_ f: NSTextField) -> Double? {
        let s = f.stringValue.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        return Double(s)
    }

    /// 大小输入按 KB 计，映射到 ItemFilter 的字节字段。
    private func bytesOrNil(_ f: NSTextField) -> Int64? {
        guard let kb = intOrNil(f) else { return nil }
        return Int64(kb) * 1024
    }

    private func int64OrNil(_ f: NSTextField) -> Int64? {
        let s = f.stringValue.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if let ms = Int64(s) { return ms }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        if let d = fmt.date(from: s) {
            return Int64(d.timeIntervalSince1970 * 1000)
        }
        return nil
    }

    private func textOrNil(_ f: NSTextField) -> String? {
        let s = f.stringValue.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    /// 逗号分隔列表 → 去空白去空项（格式/标签/文件夹/排除项同口径）。
    private func listValues(_ f: NSTextField) -> [String] {
        f.stringValue.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    @objc private func saveAsSmartAlbum() {
        let filter = currentFilter()
        window?.orderOut(nil)
        onSaveSmartAlbum?(filter)
    }

    @objc private func applyFilter() {
        let filter = currentFilter()
        window?.orderOut(nil)
        onApply?(filter)
    }

    /// 表单 → ItemFilter（应用与保存智能相册共用同一份映射）。
    private func currentFilter() -> ItemFilter {
        var filter = ItemFilter()
        let exts = listValues(extField).map { $0.lowercased() }
        if !exts.isEmpty { filter.exts = Set(exts) }
        filter.minWidth = intOrNil(minWidthField)
        filter.maxWidth = intOrNil(maxWidthField)
        filter.minHeight = intOrNil(minHeightField)
        filter.maxHeight = intOrNil(maxHeightField)
        filter.minAspectRatio = doubleOrNil(minARField)
        filter.maxAspectRatio = doubleOrNil(maxARField)
        filter.minSize = bytesOrNil(minSizeField)
        filter.maxSize = bytesOrNil(maxSizeField)
        filter.minStar = intOrNil(minStarField)
        filter.maxStar = intOrNil(maxStarField)

        var shapes: Set<AspectShape> = []
        if landscapeToggle.state == .on { shapes.insert(.landscape) }
        if portraitToggle.state == .on { shapes.insert(.portrait) }
        if squareToggle.state == .on { shapes.insert(.square) }
        filter.shapes = shapes
        filter.colorHex = textOrNil(colorHexField)
        if let threshold = doubleOrNil(colorThresholdField) {
            filter.colorThreshold = threshold
        }
        filter.annotationContains = textOrNil(annotationField)
        filter.urlContains = textOrNil(urlField)
        filter.excludeExts = Set(listValues(excludeExtsField).map { $0.lowercased() })
        filter.excludeTags = Set(listValues(excludeTagsField))

        let tags = listValues(tagsField)
        if !tags.isEmpty {
            // AND/OR 切换：0 = 全部（tagsAll），1 = 任一（tagsAny）。
            if tagMode.selectedSegment == 1 {
                filter.tagsAny = tags
            } else {
                filter.tagsAll = tags
            }
        }
        if let folderID = folderPopUp.selectedItem?.representedObject as? String {
            filter.folderIDs = [folderID]
        }
        let orTags = listValues(orTagsField)
        let orMinStar = intOrNil(orMinStarField)
        if !orTags.isEmpty || orMinStar != nil {
            var group = ItemFilter()
            if !orTags.isEmpty {
                group.tagsAny = orTags
                group.includeTagDescendants = filter.includeTagDescendants
            }
            group.minStar = orMinStar
            filter.anyOf = [group]
        }
        filter.createdFrom = int64OrNil(createdFromField)
        filter.createdTo = int64OrNil(createdToField)
        filter.modifiedFrom = int64OrNil(modifiedFromField)
        filter.modifiedTo = int64OrNil(modifiedToField)
        filter.includeDeleted = includeDeleted.state == .on
        return filter
    }

    /// 由上层在展示前灌入文件夹树；顺序即侧栏顺序，缩进用前缀表示层级。
    func setFolders(_ folders: [FolderRecord]) {
        availableFolders = folders
        folderPopUp.removeAllItems()
        folderPopUp.addItem(withTitle: "不限")
        folderPopUp.lastItem?.representedObject = nil
        let names = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.name) })
        let parents = Dictionary(
            uniqueKeysWithValues: folders.flatMap { folder in
                folder.children.map { ($0, folder.id) }
            })
        func depth(_ id: String) -> Int {
            var level = 0
            var cursor = parents[id]
            var guardCount = 0
            while let current = cursor, guardCount < 32 {
                level += 1
                cursor = parents[current]
                guardCount += 1
            }
            return level
        }
        for folder in folders {
            let indent = String(repeating: "　", count: depth(folder.id))
            folderPopUp.addItem(withTitle: indent + (names[folder.id] ?? folder.id))
            folderPopUp.lastItem?.representedObject = folder.id
        }
    }

    @objc private func clearFilter() {
        window?.orderOut(nil)
        onClear?()
    }

    func present() {
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
