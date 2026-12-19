import AppKit
import Foundation
import UserNotifications

/// 互传原生通知管理器：
/// - 收到文件：弹通知（前台也展示），点主体在 Finder 高亮，动作按钮支持「打开」「复制文件」。
/// - 无窗口发送（菜单栏拖放 / 悬浮投放窗 / Finder 右键服务）：失败必通知，成功受设置开关控制。
final class TransferNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    private enum CategoryID {
        static let fileReceived = "easysign.transfer.fileReceived"
        static let sendFailed = "easysign.transfer.sendFailed"
        static let sendCompleted = "easysign.transfer.sendCompleted"
    }

    private enum ActionID {
        static let openFile = "easysign.transfer.action.open"
        static let copyFile = "easysign.transfer.action.copy"
    }

    private enum UserInfoKey {
        static let filePath = "filePath"
        static let isImage = "isImage"
        static let openMainWindow = "openMainWindow"
    }

    private let logger: LoggerService
    private let onOpenMainWindow: () -> Void
    private var isRequestingAuth = false
    private var pendingNotifications: [() -> Void] = []
    private var pendingRevealURLs: [URL] = []
    private var revealWorkItem: DispatchWorkItem?

    init(logger: LoggerService, onOpenMainWindow: @escaping () -> Void) {
        self.logger = logger
        self.onOpenMainWindow = onOpenMainWindow
        super.init()
        configureCategories()
        UNUserNotificationCenter.current().delegate = self
    }

    private func configureCategories() {
        let openAction = UNNotificationAction(identifier: ActionID.openFile, title: "打开", options: [])
        let copyAction = UNNotificationAction(identifier: ActionID.copyFile, title: "复制文件", options: [])
        let receivedCategory = UNNotificationCategory(
            identifier: CategoryID.fileReceived,
            actions: [openAction, copyAction],
            intentIdentifiers: [],
            options: []
        )
        let failedCategory = UNNotificationCategory(
            identifier: CategoryID.sendFailed,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        let doneCategory = UNNotificationCategory(
            identifier: CategoryID.sendCompleted,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([receivedCategory, failedCategory, doneCategory])
    }

    /// 查询真实授权状态；若尚未决定且正在请求授权，则将待发通知入队，避免连收多文件时抢跑丢失。
    func runWhenAuthorized(_ work: @escaping () -> Void) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self else { return }
                switch settings.authorizationStatus {
                case .authorized, .provisional:
                    work()
                case .denied:
                    self.logger.log(.warn, tool: "transfer", "系统通知权限未开启，无法弹出互传通知。")
                case .notDetermined:
                    self.pendingNotifications.append(work)
                    guard !self.isRequestingAuth else { return }
                    self.isRequestingAuth = true
                    center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
                        DispatchQueue.main.async {
                            guard let self else { return }
                            self.isRequestingAuth = false
                            let queued = self.pendingNotifications
                            self.pendingNotifications.removeAll()
                            if let error {
                                self.logger.log(.warn, tool: "transfer", "请求通知权限失败：\(error.localizedDescription)")
                                return
                            }
                            if granted {
                                queued.forEach { $0() }
                            } else {
                                self.logger.log(.warn, tool: "transfer", "用户拒绝了通知权限。")
                            }
                        }
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    private func enqueueNotification(_ req: UNNotificationRequest) {
        UNUserNotificationCenter.current().add(req) { [weak self] error in
            if let error {
                DispatchQueue.main.async {
                    self?.logger.log(.warn, tool: "transfer", "发送系统通知失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func scheduleRevealInFinder(_ url: URL) {
        pendingRevealURLs.append(url)
        revealWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let urls = self.pendingRevealURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
            self.pendingRevealURLs.removeAll()
            if !urls.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            }
        }
        revealWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    func notifyFileReceived(name: String, url: URL, isImage: Bool, peerName: String) {
        if UserDefaults.standard.bool(forKey: SettingsKey.transferAutoRevealInFinder.rawValue), !isImage {
            scheduleRevealInFinder(url)
        }

        runWhenAuthorized { [weak self] in
            guard let self else { return }
            let content = UNMutableNotificationContent()
            content.title = "来自 \(peerName)"
            content.body = self.receivedBodyText(name: name, url: url, isImage: isImage)
            content.sound = .default
            content.categoryIdentifier = CategoryID.fileReceived
            content.userInfo = [UserInfoKey.filePath: url.path, UserInfoKey.isImage: isImage]

            let req = UNNotificationRequest(identifier: "transfer.recv.\(UUID().uuidString)", content: content, trigger: nil)
            self.enqueueNotification(req)
        }
    }

    func notifySendCompleted(names: [String], peerName: String, source: TransferService.SendSource) {
        // 从主窗口直接发送时已有界面进度反馈，无需重复弹系统通知。
        guard source != .app else { return }
        let enabled = UserDefaults.standard.object(forKey: SettingsKey.transferNotifyOnSendSuccess.rawValue) as? Bool ?? true
        guard enabled else { return }

        runWhenAuthorized { [weak self] in
            guard let self else { return }
            let content = UNMutableNotificationContent()
            content.title = "已发送到 \(peerName)"
            if names.count == 1 {
                content.body = names[0]
            } else {
                content.body = "共 \(names.count) 个文件（\(names.first ?? "") 等）"
            }
            content.categoryIdentifier = CategoryID.sendCompleted

            let req = UNNotificationRequest(identifier: "transfer.sent.\(UUID().uuidString)", content: content, trigger: nil)
            self.enqueueNotification(req)
        }
    }

    func notifySendFailed(message: String, source: TransferService.SendSource) {
        guard source != .app else { return }
        runWhenAuthorized { [weak self] in
            guard let self else { return }
            let content = UNMutableNotificationContent()
            content.title = "EasySign 互传"
            content.body = message
            content.sound = .default
            content.categoryIdentifier = CategoryID.sendFailed
            content.userInfo = [UserInfoKey.openMainWindow: true]

            let req = UNNotificationRequest(identifier: "transfer.fail.\(UUID().uuidString)", content: content, trigger: nil)
            self.enqueueNotification(req)
        }
    }

    private func receivedBodyText(name: String, url: URL, isImage: Bool) -> String {
        let display = isImage ? "剪贴板图片" : name
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64 {
            let formatted = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            return "\(display)（\(formatted)）"
        }
        return display
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        DispatchQueue.main.async {
            if let path = info[UserInfoKey.filePath] as? String {
                let url = URL(fileURLWithPath: path)
                let isImage = (info[UserInfoKey.isImage] as? Bool) ?? false
                guard FileManager.default.fileExists(atPath: url.path) else {
                    self.logger.log(.warn, tool: "transfer", "通知对应的文件已不存在：\(path)")
                    completionHandler()
                    return
                }
                switch response.actionIdentifier {
                case ActionID.openFile:
                    NSWorkspace.shared.open(url)
                case ActionID.copyFile:
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    if isImage, let img = NSImage(contentsOf: url) {
                        pb.writeObjects([img])
                    } else {
                        pb.writeObjects([url as NSURL])
                    }
                default:
                    // 点击通知主体：在 Finder 中定位并高亮
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } else if (info[UserInfoKey.openMainWindow] as? Bool) == true {
                self.onOpenMainWindow()
            }
            completionHandler()
        }
    }
}
