import AppKit
import Foundation
import InspireCore

/// AI 最小设置（S2.5）：API key（NSSecureTextField → Keychain）、baseURL、
/// autoTagOnImport，以及「本地模型」区（models.json 清单项、状态、单项
/// 下载/校验与进度）。保存即写入并回调 onSave 让上层重建服务；
/// 本地模型装完回调 onModelInstalled，由上层重建 CompositeBackend 链。
final class AISettingsPanelController: NSWindowController {
    var onSave: (() -> Void)?
    var onModelInstalled: (() -> Void)?

    private let settings: SettingsStore
    private let keychain: any KeychainStore
    private let modelManager: ModelBundleManager?

    private let keyField = NSSecureTextField()
    private let urlField = NSTextField()
    private let readinessLabel = NSTextField(labelWithString: "")
    private let autoTagButton = NSButton(
        checkboxWithTitle: "导入后自动打标", target: nil, action: nil)

    private struct ModelRow {
        let entry: ModelBundleEntry
        let statusLabel: NSTextField
        let progressLabel: NSTextField
        let downloadButton: NSButton
        let verifyButton: NSButton
    }

    private var rowByID: [String: ModelRow] = [:]
    private var isDownloading = Set<String>()

    init(settings: SettingsStore, keychain: any KeychainStore) {
        self.settings = settings
        self.keychain = keychain
        self.modelManager = AppEnvironment.shared.ensureModelManager()
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 440),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "AI 设置"
        super.init(window: window)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: 构建

    private func buildUI() {
        guard let window else { return }
        let content = NSView()

        let keyLabel = NSTextField(labelWithString: "API key")
        keyLabel.font = .systemFont(ofSize: 11)
        keyField.placeholderString = "仅存入 Keychain，不写入 UserDefaults"
        keyField.font = .systemFont(ofSize: 12)

        let urlLabel = NSTextField(labelWithString: "Base URL")
        urlLabel.font = .systemFont(ofSize: 11)
        urlField.placeholderString = SettingsStore.defaultBaseURL
        urlField.font = .systemFont(ofSize: 12)

        autoTagButton.font = .systemFont(ofSize: 12)

        let save = NSButton(title: "保存", target: self, action: #selector(save))
        save.bezelStyle = .rounded
        save.keyEquivalent = "\r"
        save.keyEquivalentModifierMask = []
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        let clearKey = NSButton(
            title: "清除 API key", target: self, action: #selector(clearKeyTapped))
        clearKey.bezelStyle = .rounded
        let buttons = NSStackView(views: [clearKey, cancel, save])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let grid = NSStackView(views: [
            readinessLabel, keyLabel, keyField, urlLabel, urlField, autoTagButton,
        ])
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 6
        readinessLabel.font = .systemFont(ofSize: 11, weight: .medium)
        readinessLabel.textColor = .secondaryLabelColor
        readinessLabel.maximumNumberOfLines = 2
        readinessLabel.lineBreakMode = .byWordWrapping
        keyField.translatesAutoresizingMaskIntoConstraints = false
        urlField.translatesAutoresizingMaskIntoConstraints = false
        keyField.widthAnchor.constraint(equalToConstant: 440).isActive = true
        urlField.widthAnchor.constraint(equalToConstant: 440).isActive = true
        readinessLabel.translatesAutoresizingMaskIntoConstraints = false
        readinessLabel.widthAnchor.constraint(equalToConstant: 440).isActive = true

        let models = makeModelsSection()

        content.addSubview(grid)
        content.addSubview(models)
        content.addSubview(buttons)
        window.contentView = content

        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            models.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            models.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            models.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: models.bottomAnchor, constant: 16),
        ])
    }

    /// 「本地模型」区：清单三项 + 状态 + 下载/校验按钮 + 进度文本。
    private func makeModelsSection() -> NSStackView {
        let header = NSTextField(labelWithString: L10n.t("本地模型"))
        header.font = .systemFont(ofSize: 12, weight: .semibold)

        var views: [NSView] = [header]
        guard let manifest = modelManager?.manifest, !manifest.models.isEmpty else {
            let hint = NSTextField(labelWithString: L10n.t("未找到可用的 models.json，本地模型不可用"))
            hint.font = .systemFont(ofSize: 11)
            hint.textColor = .secondaryLabelColor
            views.append(hint)
            let stack = NSStackView(views: views)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            return stack
        }

        for entry in manifest.models {
            let built = makeRow(entry: entry)
            rowByID[entry.id] = built.row
            views.append(built.view)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        return stack
    }

    private func makeRow(entry: ModelBundleEntry) -> (view: NSView, row: ModelRow) {
        let size = entry.files.reduce(Int64(0)) { $0 + Int64($1.size) }
        let title = NSTextField(labelWithString:
            "\(entry.id)  ·  \(entry.task)  ·  \(Self.formatBytes(size))  ·  \(entry.license)")
        title.font = .systemFont(ofSize: 11, weight: .medium)

        let status = NSTextField(labelWithString: L10n.t("状态未知"))
        status.font = .systemFont(ofSize: 10)
        status.textColor = .secondaryLabelColor

        let progress = NSTextField(labelWithString: "")
        progress.font = .systemFont(ofSize: 10)
        progress.textColor = .labelColor

        let info = NSStackView(views: [title, status, progress])
        info.orientation = .vertical
        info.alignment = .leading
        info.spacing = 2

        let download = NSButton(
            title: "下载", target: self, action: #selector(downloadTapped(_:)))
        download.bezelStyle = .rounded
        download.identifier = NSUserInterfaceItemIdentifier(entry.id)
        let verify = NSButton(
            title: "校验", target: self, action: #selector(verifyTapped(_:)))
        verify.bezelStyle = .rounded
        verify.identifier = NSUserInterfaceItemIdentifier(entry.id)
        let actions = NSStackView(views: [download, verify])
        actions.orientation = .vertical
        actions.alignment = .leading
        actions.spacing = 6

        info.setContentHuggingPriority(.defaultLow, for: .horizontal)
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actions.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [info, actions])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: 448).isActive = true
        return (row, ModelRow(
            entry: entry, statusLabel: status, progressLabel: progress,
            downloadButton: download, verifyButton: verify))
    }

    // MARK: 状态刷新（后台校验 → 主线程刷新）

    func present() {
        // 每次打开都读当前值，避免展示过期状态。
        do {
            keyField.stringValue =
                try keychain.getSecret(account: MimoRequestBuilder.apiKeyAccount) ?? ""
        } catch {
            NSLog("read api key failed: \(error)")
            keyField.stringValue = ""
        }
        urlField.stringValue = settings.baseURL
        autoTagButton.state = settings.autoTagOnImport ? .on : .off
        refreshReadiness()
        refreshAllStatuses()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(keyField)
    }

    /// 顶部能力摘要：本地优先，API 仅补缺。运行时降级时明确说清原因，
    /// 否则「模型已装但不可用」会被误读成模型损坏。
    private func refreshReadiness() {
        let readiness = AppEnvironment.shared.taggingReadiness
        var text = "当前后端：\(readiness.summary)"
        if !OnnxRuntimeAvailability.isCompiledIn {
            text += "（ONNX 运行时未编入此构建，本地推理不可用；请用 scripts/make-app.sh 重新打包）"
        }
        readinessLabel.stringValue = text
    }

    private func refreshAllStatuses() {
        for id in rowByID.keys { refreshStatus(id: id) }
    }

    /// verify 需哈希大文件（395MB ≈ 数百毫秒）：后台算，回主线程贴结果。
    private func refreshStatus(id: String, then: (@MainActor () -> Void)? = nil) {
        guard let manager = modelManager, let row = rowByID[id] else { return }
        row.statusLabel.stringValue = "校验中…"
        Task { [weak self] in
            let verified = await Task.detached(priority: .userInitiated) {
                Self.statusText(manager: manager, id: id)
            }.value
            guard let self else { return }
            var text = verified
            if id == LocalTaggerBackend.defaultModelID {
                if text == "已装", !OnnxRuntimeAvailability.isCompiledIn {
                    text = "已装（运行时未编入，需重新打包）"
                } else if text == "已装" {
                    text = "已装 · 可离线打标，无需 API key"
                }
            }
            self.rowByID[id]?.statusLabel.stringValue = text
            then?()
        }
    }

    nonisolated private static func statusText(
        manager: ModelBundleManager, id: String
    ) -> String {
        guard let status = try? manager.verify(modelID: id) else {
            return "校验失败：清单无此条目"
        }
        switch status {
        case .ok:
            return "已装"
        case .notInstalled:
            return "未装"
        case .hashMismatch(let mismatches):
            let paths = mismatches.map(\.path).joined(separator: ", ")
            return "校验失败（哈希不符：\(paths)）"
        case .sizeMismatch(let mismatches):
            let paths = mismatches.map(\.path).joined(separator: ", ")
            return "校验失败（大小不符：\(paths)）"
        }
    }

    nonisolated private static func formatBytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    // MARK: 下载 / 校验（后台队列 + 主线程刷 UI）

    @objc private func downloadTapped(_ sender: NSButton) {
        guard let rawID = sender.identifier?.rawValue else { return }
        let id = rawID
        guard !isDownloading.contains(id),
            let manager = modelManager,
            let entry = manager.manifest?.models.first(where: { $0.id == id })
        else { return }
        isDownloading.insert(id)
        let row = rowByID[id]
        row?.downloadButton.isEnabled = false
        row?.verifyButton.isEnabled = false
        row?.progressLabel.stringValue = "准备下载…"

        let progress: @Sendable (ModelDownloadProgress) -> Void = { [weak self] p in
            Task { @MainActor in
                guard let self, let row = self.rowByID[id] else { return }
                if let total = p.totalBytes, total > 0 {
                    let percent = Int(p.receivedBytes * 100 / total)
                    row.progressLabel.stringValue = "下载中 \(percent)%（"
                        + "\(Self.formatBytes(p.receivedBytes)) / "
                        + "\(Self.formatBytes(total))）"
                } else {
                    row.progressLabel.stringValue =
                        "下载中 \(Self.formatBytes(p.receivedBytes))"
                }
            }
        }

        Task { [weak self] in
            do {
                try await Task.detached(priority: .utility) { () async throws -> Void in
                    _ = try await manager.download(entry: entry, progress: progress)
                }.value
                self?.finishDownload(id: id, error: nil)
            } catch {
                NSLog("model download \(id) failed: \(error)")
                self?.finishDownload(id: id, error: error)
            }
        }
    }

    private func finishDownload(id: String, error: Error?) {
        isDownloading.remove(id)
        guard let row = rowByID[id] else { return }
        row.downloadButton.isEnabled = true
        row.verifyButton.isEnabled = true
        row.progressLabel.stringValue =
            error.map { "下载失败：\($0)" } ?? "下载完成"
        refreshStatus(id: id) { [weak self] in
            guard let self, error == nil,
                id == LocalTaggerBackend.defaultModelID,
                let manager = self.modelManager,
                let status = try? manager.verify(modelID: id),
                case .ok = status
            else { return }
            // tagger 已装 → 上层重建 CompositeBackend 链。
            self.onModelInstalled?()
        }
    }

    @objc private func verifyTapped(_ sender: NSButton) {
        guard let rawID = sender.identifier?.rawValue else { return }
        refreshStatus(id: rawID) { [weak self] in
            guard let self, let row = self.rowByID[rawID],
                row.statusLabel.stringValue == "已装",
                rawID == LocalTaggerBackend.defaultModelID
            else { return }
            self.onModelInstalled?()
        }
    }

    // MARK: 设置项

    @objc private func save() {
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            // 留空视为不修改，避免误清已有 key。
            if !key.isEmpty {
                try keychain.setSecret(key, account: MimoRequestBuilder.apiKeyAccount)
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "保存 API key 失败"
            alert.informativeText = "\(error)"
            alert.runModal()
            return
        }
        let url = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.baseURL = url.isEmpty ? SettingsStore.defaultBaseURL : url
        settings.autoTagOnImport = autoTagButton.state == .on
        window?.orderOut(nil)
        onSave?()
    }

    @objc private func cancel() {
        window?.orderOut(nil)
    }

    /// 立即删除 Keychain 中的 API key（key 每请求时读取，删除即生效）。
    @objc private func clearKeyTapped() {
        do {
            try keychain.deleteSecret(account: MimoRequestBuilder.apiKeyAccount)
            keyField.stringValue = ""
        } catch {
            let alert = NSAlert()
            alert.messageText = "清除 API key 失败"
            alert.informativeText = "\(error)"
            alert.runModal()
        }
    }
}
