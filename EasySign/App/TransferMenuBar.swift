import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 菜单栏 Popover 内容：连接状态、拖放发送区、剪贴板快捷发送、
/// 活跃传输进度、最近 5 条可点击/可拖出记录、打开接收目录与主窗口。
struct TransferMenuBar: View {
    @ObservedObject var service: TransferService
    var onOpenMainWindow: () -> Void
    var onShowDropShelf: () -> Void
    var onDismiss: () -> Void

    @State private var isDropTargeted = false
    @State private var clipboardPayload: TransferClipboardPayload?
    @State private var statusFeedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            dropZone
            if let payload = clipboardPayload {
                clipboardBanner(payload)
            }
            if let code = service.pendingPairingCode, !isConnected {
                HStack(spacing: 6) {
                    Image(systemName: "key.fill").foregroundStyle(.orange)
                    Text("配对码：\(code)")
                        .font(.callout.monospacedDigit().weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.12)))
            }
            if !service.activeTransfers.isEmpty {
                activeTransfersSection
            }
            if let feedback = statusFeedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)
            }
            Divider()
            recentHistorySection
            Divider()
            footerActions
        }
        .padding(12)
        .frame(width: 328)
        .onAppear { refreshClipboard() }
        .onReceive(NotificationCenter.default.publisher(for: .transferPopoverWillShow)) { _ in
            statusFeedback = nil
            refreshClipboard()
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer()
            Button {
                onShowDropShelf()
            } label: {
                Image(systemName: "rectangle.stack.badge.plus")
            }
            .buttonStyle(.borderless)
            .help("弹出悬浮投放窗")
        }
    }

    private var dropZone: some View {
        Button {
            openFilePicker()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "arrow.up.doc")
                    .font(.title3)
                    .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isDropTargeted ? "松手立即发送" : "拖文件到此处，或点击选择")
                        .font(.callout.weight(.medium))
                    Text(isConnected ? "支持多选，或直接甩到菜单栏图标上" : "当前未连接，点击右下「主窗口」连接")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isDropTargeted ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [5, 3])
                    )
            )
        }
        .buttonStyle(.plain)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private func clipboardBanner(_ payload: TransferClipboardPayload) -> some View {
        HStack(spacing: 8) {
            Image(systemName: payload.systemImage)
                .foregroundStyle(Color.accentColor)
            Text("剪贴板：\(payload.summaryTitle)")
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
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
    }

    private var activeTransfersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(service.activeTransfers) { p in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("\(p.direction == .incoming ? "↓" : "↑") \(p.name)")
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(p.total > 0 ? "\(Int(Double(p.bytes) / Double(p.total) * 100))%" : "—")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: p.total > 0 ? Double(p.bytes) / Double(p.total) : 0)
                        .controlSize(.small)
                }
            }
        }
    }

    private var recentHistorySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("最近记录")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("打开接收目录") {
                    NSWorkspace.shared.open(TransferPaths.receiveDirectory)
                    onDismiss()
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            if service.history.isEmpty {
                Text("暂无收发记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ForEach(service.history.prefix(5)) { item in
                    popoverHistoryRow(item)
                }
            }
        }
    }

    private func popoverHistoryRow(_ item: TransferItem) -> some View {
        let baseRow = HStack(spacing: 8) {
            Image(systemName: item.direction == .incoming ? "arrow.down.circle.fill" : "arrow.up.circle")
                .foregroundStyle(item.direction == .incoming ? Color.green : Color.accentColor)
                .font(.callout)
            VStack(alignment: .leading, spacing: 1) {
                Text(preview(item))
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(item.peerName) · \(item.timestamp.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            rowActionButtons(item)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.03)))
        .contentShape(Rectangle())
        .onTapGesture { primaryAction(for: item) }

        if let url = item.localURL, FileManager.default.fileExists(atPath: url.path) {
            return AnyView(baseRow.onDrag {
                NSItemProvider(object: url as NSURL)
            })
        }
        return AnyView(baseRow)
    }

    @ViewBuilder
    private func rowActionButtons(_ item: TransferItem) -> some View {
        switch item.kind {
        case .text:
            Button {
                copyText(item.preview)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("复制文本")
        case .file, .image:
            if let url = item.localURL, FileManager.default.fileExists(atPath: url.path) {
                Button {
                    copyFile(url, isImage: item.kind == .image)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help(item.kind == .image ? "复制图片" : "复制文件")

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    onDismiss()
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("在 Finder 显示")

                Button {
                    NSWorkspace.shared.open(url)
                    onDismiss()
                } label: {
                    Image(systemName: "arrow.up.right.square")
                }
                .buttonStyle(.borderless)
                .help("打开")
            }
        }
    }

    private var footerActions: some View {
        HStack {
            Toggle("共享剪贴板", isOn: $service.clipboardSyncEnabled)
                .toggleStyle(.checkbox)
                .font(.caption)
            Spacer()
            Button("主窗口") {
                onOpenMainWindow()
            }
            .buttonStyle(.borderless)
            .font(.caption)
            Text("·").foregroundStyle(.tertiary)
            Button("退出") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }

    // MARK: - Actions

    private var isConnected: Bool {
        if case .connected = service.connectionState { return true }
        return false
    }

    private var statusColor: Color {
        switch service.connectionState {
        case .connected: return .green
        case .connecting, .pairing: return .orange
        case .failed: return .red
        case .idle: return .secondary
        }
    }

    private var statusText: String {
        switch service.connectionState {
        case .idle: return "未连接"
        case .connecting: return "连接中…"
        case .pairing: return "配对中…"
        case let .connected(name): return "已连接 \(name)"
        case let .failed(msg): return msg
        }
    }

    private func preview(_ item: TransferItem) -> String {
        let s = item.preview.replacingOccurrences(of: "\n", with: " ")
        return s.count > 36 ? String(s.prefix(36)) + "…" : s
    }

    private func refreshClipboard() {
        clipboardPayload = TransferClipboardPayload.readCurrent()
    }

    private func primaryAction(for item: TransferItem) {
        switch item.kind {
        case .text:
            copyText(item.preview)
        case .file, .image:
            if let url = item.localURL, FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                onDismiss()
            }
        }
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusFeedback = "已复制文本到剪贴板"
    }

    private func copyFile(_ url: URL, isImage: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if isImage, let img = NSImage(contentsOf: url) {
            pb.writeObjects([img])
            statusFeedback = "已复制图片"
        } else {
            pb.writeObjects([url as NSURL])
            statusFeedback = "已复制文件，可直接 ⌘V 粘贴"
        }
    }

    private func sendClipboardPayload(_ payload: TransferClipboardPayload) {
        switch payload {
        case .files(let urls):
            let res = service.sendFiles(urls, source: .statusBar)
            statusFeedback = res.didQueueAny ? "已开始发送 \(res.queued) 个文件" : res.errorMessage
        case .image:
            guard let data = TransferClipboardPayload.readImagePNGData() else {
                statusFeedback = "无法读取剪贴板图片。"
                return
            }
            service.sendImageData(data, source: .statusBar)
            statusFeedback = "已开始发送剪贴板图片"
        }
    }

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        onDismiss()
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            _ = service.sendFiles(panel.urls, source: .statusBar)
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
                let res = service.sendFiles(urls, source: .statusBar)
                statusFeedback = res.didQueueAny ? "已开始发送 \(res.queued) 个文件" : res.errorMessage
            }
        }
        return matched
    }
}
