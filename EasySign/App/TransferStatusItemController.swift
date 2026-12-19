import AppKit
import Combine
import SwiftUI

/// 读取剪贴板中的可发送内容（轻量检测，不立即在主线程执行全量 PNG 重编码）。
enum TransferClipboardPayload: Equatable {
    case files([URL])
    case image

    var summaryTitle: String {
        switch self {
        case .files(let urls):
            if urls.count == 1 {
                return urls[0].lastPathComponent
            }
            return "\(urls[0].lastPathComponent) 等 \(urls.count) 个文件"
        case .image:
            return "剪贴板图片"
        }
    }

    var systemImage: String {
        switch self {
        case .files: return "doc.on.clipboard"
        case .image: return "photo.on.rectangle"
        }
    }

    /// 轻量检测：只检查类型与 URL，不在弹窗打开瞬间做大图 PNG 编解码。
    static func readCurrent() -> TransferClipboardPayload? {
        let pb = NSPasteboard.general
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if pb.canReadObject(forClasses: [NSURL.self], options: options),
           let urls = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            let valid = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !valid.isEmpty {
                return .files(valid)
            }
        }
        let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff]
        if pb.availableType(from: imageTypes) != nil {
            return .image
        }
        return nil
    }

    /// 真正点击发送时才读取/编码 PNG 数据（优先复用原生 PNG，避免二次编解码）。
    static func readImagePNGData() -> Data? {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png), !png.isEmpty {
            return png
        }
        if let image = NSImage(pasteboard: pb),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return png
        }
        return nil
    }
}

/// 菜单栏状态图标 + 文件拖放目标 + Popover 控制器（替代不支持拖放的 SwiftUI MenuBarExtra）。
final class TransferStatusItemController: NSObject, NSPopoverDelegate {
    private let service: TransferService
    private let onOpenMainWindow: () -> Void
    private let onToggleDropShelf: () -> Void
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var cancellables: Set<AnyCancellable> = []
    private var hostingController: NSHostingController<TransferMenuBar>?

    init(
        service: TransferService,
        onOpenMainWindow: @escaping () -> Void,
        onToggleDropShelf: @escaping () -> Void
    ) {
        self.service = service
        self.onOpenMainWindow = onOpenMainWindow
        self.onToggleDropShelf = onToggleDropShelf
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configureStatusItem()
        configurePopover()
        observeService()
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.image = makeStatusImage(isConnected: false, isTransferring: false)
        button.toolTip = "EasySign 互传（可拖入文件直接发送）"
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        let dropView = StatusItemDropView(frame: button.bounds)
        dropView.autoresizingMask = [.width, .height]
        dropView.onClick = { [weak self] in
            self?.togglePopover(nil)
        }
        dropView.onDragStateChanged = { [weak button] active in
            button?.highlight(active)
        }
        dropView.onFilesDropped = { [weak self] urls in
            self?.handleDroppedFiles(urls)
        }
        button.addSubview(dropView)
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let view = TransferMenuBar(
            service: service,
            onOpenMainWindow: { [weak self] in
                self?.closePopover()
                self?.onOpenMainWindow()
            },
            onShowDropShelf: { [weak self] in
                self?.closePopover()
                self?.onToggleDropShelf()
            },
            onDismiss: { [weak self] in
                self?.closePopover()
            }
        )
        let hc = NSHostingController(rootView: view)
        self.hostingController = hc
        popover.contentViewController = hc
    }

    private var lastIconKey: String?

    private func observeService() {
        Publishers.CombineLatest(service.$connectionState, service.$activeTransfers)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state, transfers in
                guard let self, let button = self.statusItem.button else { return }
                let connected: Bool
                let tip: String
                switch state {
                case .connected(let name):
                    connected = true
                    tip = "EasySign 互传：已连接 \(name)（拖入文件直接发送）"
                case .connecting:
                    connected = false
                    tip = "EasySign 互传：连接中…"
                case .pairing:
                    connected = false
                    tip = "EasySign 互传：配对中…"
                case .failed(let msg):
                    connected = false
                    tip = "EasySign 互传：\(msg)"
                case .idle:
                    connected = false
                    tip = "EasySign 互传：未连接"
                }
                let isTransferring = !transfers.isEmpty
                let key = "\(connected)|\(isTransferring)|\(tip)"
                guard key != self.lastIconKey else { return }
                self.lastIconKey = key
                button.image = self.makeStatusImage(isConnected: connected, isTransferring: isTransferring)
                button.contentTintColor = nil
                button.alphaValue = (connected || isTransferring) ? 1.0 : 0.72
                button.toolTip = tip
            }
            .store(in: &cancellables)
    }

    private func makeStatusImage(isConnected: Bool, isTransferring: Bool) -> NSImage? {
        if isTransferring {
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
            let img = NSImage(systemSymbolName: "arrow.up.arrow.down.circle.fill", accessibilityDescription: "互传传输中")?
                .withSymbolConfiguration(config)
            img?.isTemplate = true
            return img
        }
        if let brand = NSImage(named: "MenuBarIcon")?.copy() as? NSImage {
            brand.size = NSSize(width: 18, height: 18)
            brand.isTemplate = true
            return brand
        }
        let symbolName = isConnected ? "arrow.left.arrow.right.circle.fill" : "arrow.left.arrow.right"
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "互传")?
            .withSymbolConfiguration(config)
        img?.isTemplate = true
        return img
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            closePopover()
        } else {
            // 确保 Popover 每次打开都刷新剪贴板预览
            NotificationCenter.default.post(name: .transferPopoverWillShow, object: nil)
            NSApp.activate(ignoringOtherApps: false)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func closePopover() {
        popover.performClose(nil)
    }

    private func handleDroppedFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        service.sendFiles(urls, source: .statusBar)
    }
}

extension Notification.Name {
    static let transferPopoverWillShow = Notification.Name("easysign.transfer.popoverWillShow")
}

/// 叠在 NSStatusBarButton 上的拖拽接收层：保留正常 hitTest 以确保 AppKit 派发拖拽事件，
/// 同时把普通左/右键点击转发给 Popover 切换回调。
private final class StatusItemDropView: NSView {
    var onClick: (() -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?
    var onFilesDropped: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onClick?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAcceptFileURLs(in: sender) else { return [] }
        onDragStateChanged?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAcceptFileURLs(in: sender) else { return [] }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragStateChanged?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDragStateChanged?(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        canAcceptFileURLs(in: sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDragStateChanged?(false)
        let urls = extractFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onFilesDropped?(urls)
        return true
    }

    private func canAcceptFileURLs(in info: NSDraggingInfo) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: options)
    }

    private func extractFileURLs(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }
}
