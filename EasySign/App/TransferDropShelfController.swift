import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 悬浮投放窗控制器：由全局快捷键（⌃⌥S）或菜单栏按钮唤起，
/// 在鼠标光标所在屏幕就近弹出无边框置顶小窗，不抢 Finder 焦点。
final class TransferDropShelfController {
    private let service: TransferService
    private let onOpenMainWindow: () -> Void
    private var panel: DropShelfPanel?
    private let shelfState = DropShelfViewModel()
    private var visibilityToken: Int = 0
    private var autoHideWorkItem: DispatchWorkItem?

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    init(service: TransferService, onOpenMainWindow: @escaping () -> Void) {
        self.service = service
        self.onOpenMainWindow = onOpenMainWindow
    }

    func toggleNearMouse() {
        if let panel, panel.isVisible {
            hide()
        } else {
            showNearMouse()
        }
    }

    func showNearMouse() {
        visibilityToken += 1
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil

        shelfState.refreshClipboard()
        shelfState.resetTransientState()

        let panel = ensurePanel()
        let size = NSSize(width: 288, height: shelfState.clipboardPayload != nil ? 216 : 172)
        panel.setContentSize(size)

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(mouse) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)

        var originX = mouse.x - size.width / 2
        var originY = mouse.y - size.height / 2
        originX = max(visible.minX + 12, min(originX, visible.maxX - size.width - 12))
        originY = max(visible.minY + 12, min(originY, visible.maxY - size.height - 12))

        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
        panel.alphaValue = 1
        // nonactivatingPanel 下 makeKeyAndOrderFront 可正常接收 Esc 按键，同时不抢占 Finder 的 active 焦点。
        panel.makeKeyAndOrderFront(nil)
    }

    func hide(animated: Bool = false) {
        visibilityToken += 1
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil

        guard let panel else { return }
        let token = visibilityToken
        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self, weak panel] in
                guard self?.visibilityToken == token else { return }
                panel?.orderOut(nil)
                panel?.alphaValue = 1
            })
        } else {
            panel.orderOut(nil)
            panel.alphaValue = 1
        }
    }

    func handleExternalSendCompleted(names: [String], peerName: String) {
        guard let panel, panel.isVisible else { return }
        shelfState.activeTransferIDs.removeAll()
        shelfState.status = .success(names.count == 1 ? "已发送 \(names[0])" : "已发送 \(names.count) 个文件")
        let token = visibilityToken
        autoHideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.visibilityToken == token else { return }
            if case .success = self.shelfState.status {
                self.hide(animated: true)
            }
        }
        autoHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    func handleExternalSendFailed(message: String) {
        guard let panel, panel.isVisible else { return }
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
        shelfState.activeTransferIDs.removeAll()
        shelfState.status = .error(message)
    }

    private func ensurePanel() -> DropShelfPanel {
        if let panel { return panel }
        let p = DropShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: 288, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.onEscape = { [weak self] in self?.hide() }

        let view = TransferDropShelfView(
            service: service,
            model: shelfState,
            onClose: { [weak self] in self?.hide() },
            onOpenMainWindow: { [weak self] in
                self?.hide()
                self?.onOpenMainWindow()
            }
        )
        p.contentView = NSHostingView(rootView: view)
        self.panel = p
        return p
    }
}

private final class DropShelfPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

private final class DropShelfViewModel: ObservableObject {
    enum Status: Equatable {
        case idle
        case sending
        case success(String)
        case error(String)
    }

    @Published var clipboardPayload: TransferClipboardPayload?
    @Published var status: Status = .idle
    @Published var activeTransferIDs: Set<String> = []
    @Published var batchCount: Int = 0

    func refreshClipboard() {
        clipboardPayload = TransferClipboardPayload.readCurrent()
    }

    func resetTransientState() {
        activeTransferIDs.removeAll()
        batchCount = 0
        if case .idle = status { return }
        status = .idle
    }
}

private struct TransferDropShelfView: View {
    @ObservedObject var service: TransferService
    @ObservedObject var model: DropShelfViewModel
    var onClose: () -> Void
    var onOpenMainWindow: () -> Void

    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            centerContent
            if let payload = model.clipboardPayload, model.status == .idle {
                clipboardBar(payload)
            }
        }
        .padding(12)
        .frame(width: 288)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
        )
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isConnected ? Color.green : Color.secondary)
                .frame(width: 7, height: 7)
            Text(headerTitle)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Spacer()
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("关闭 (Esc)")
        }
    }

    @ViewBuilder
    private var centerContent: some View {
        switch model.status {
        case .idle:
            dropTargetArea
        case .sending:
            sendingProgressArea
        case .success(let message):
            VStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.green)
                Text(message)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 98)
        case .error(let message):
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("返回") { model.status = .idle }
                        .controlSize(.small)
                    if !isConnected {
                        Button("打开互传连接") { onOpenMainWindow() }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 98)
        }
    }

    private var dropTargetArea: some View {
        VStack(spacing: 6) {
            if !isConnected {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
                Text("未连接到设备")
                    .font(.callout.weight(.medium))
                Button("打开互传连接") {
                    onOpenMainWindow()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            } else {
                Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "arrow.up.doc.on.clipboard")
                    .font(.system(size: 24))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary)
                Text(isDropTargeted ? "松手立即发送" : "拖入文件到这里发送")
                    .font(.callout.weight(.medium))
                Button("选择文件…") {
                    openFilePicker()
                }
                .controlSize(.small)
                .buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 98)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isDropTargeted && isConnected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isDropTargeted && isConnected ? Color.accentColor : Color.secondary.opacity(0.32),
                    style: StrokeStyle(lineWidth: isDropTargeted && isConnected ? 2 : 1, dash: [5, 3])
                )
        )
        .scaleEffect(isDropTargeted && isConnected ? 1.02 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private var sendingProgressArea: some View {
        let batchTransfers = service.activeTransfers.filter { model.activeTransferIDs.contains($0.id) }
        let current = batchTransfers.first ?? service.activeTransfers.first(where: { $0.direction == .outgoing })
        let totalBytes = batchTransfers.reduce(0) { $0 + max(0, $1.total) }
        let sentBytes = batchTransfers.reduce(0) { $0 + max(0, $1.bytes) }
        let progressValue = totalBytes > 0 ? Double(sentBytes) / Double(totalBytes) : ((current?.total ?? 0) > 0 ? Double(current!.bytes) / Double(current!.total) : 0)

        return VStack(spacing: 8) {
            if let current {
                Text(model.batchCount > 1 ? "正在发送 \(model.batchCount) 个文件 · \(current.name)" : "正在发送 \(current.name)")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                ProgressView(value: progressValue)
                Text(totalBytes > 0 || current.total > 0 ? "\(Int(progressValue * 100))%" : "准备中…")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
                Text("正在准备发送…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 98)
    }

    private func clipboardBar(_ payload: TransferClipboardPayload) -> some View {
        HStack(spacing: 6) {
            Image(systemName: payload.systemImage)
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            Text(payload.summaryTitle)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("发送") {
                sendClipboardPayload(payload)
            }
            .controlSize(.small)
            .disabled(!isConnected)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentColor.opacity(0.1))
        )
    }

    private var isConnected: Bool {
        if case .connected = service.connectionState { return true }
        return false
    }

    private var headerTitle: String {
        switch service.connectionState {
        case .connected(let name): return name
        case .connecting: return "连接中…"
        case .pairing: return "配对中…"
        case .failed: return "连接失败"
        case .idle: return "未连接设备"
        }
    }

    private func sendClipboardPayload(_ payload: TransferClipboardPayload) {
        model.status = .sending
        switch payload {
        case .files(let urls):
            let res = service.sendFiles(urls, source: .dropShelf)
            model.activeTransferIDs = Set(res.transferIDs)
            model.batchCount = res.queued
            if !res.didQueueAny, let err = res.errorMessage {
                model.status = .error(err)
            }
        case .image:
            guard let data = TransferClipboardPayload.readImagePNGData() else {
                model.status = .error("无法读取剪贴板图片。")
                return
            }
            service.sendImageData(data, source: .dropShelf)
        }
    }

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            model.status = .sending
            let res = service.sendFiles(panel.urls, source: .dropShelf)
            model.activeTransferIDs = Set(res.transferIDs)
            model.batchCount = res.queued
            if !res.didQueueAny, let err = res.errorMessage {
                model.status = .error(err)
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var matched = false
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            matched = true
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock(); urls.append(url); lock.unlock()
                } else if let url = item as? URL {
                    lock.lock(); urls.append(url); lock.unlock()
                }
            }
        }
        if matched {
            group.notify(queue: .main) {
                guard !urls.isEmpty else {
                    model.status = .error("未能读取拖入的文件。")
                    return
                }
                model.status = .sending
                let res = service.sendFiles(urls, source: .dropShelf)
                model.activeTransferIDs = Set(res.transferIDs)
                model.batchCount = res.queued
                if !res.didQueueAny, let err = res.errorMessage {
                    model.status = .error(err)
                }
            }
        }
        return matched
    }
}
