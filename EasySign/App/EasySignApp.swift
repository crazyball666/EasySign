//
//  EasySignApp.swift
//  EasySign
//
//  Created by crazyball on 2024/7/13.
//

import SwiftUI
import AppKit

@main
struct EasySignApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var hub: ServiceHub

    init() {
        // 互传默认值：历史保留 7 天、默认不自动在 Finder 弹出、无窗口发送成功弹通知、开启 ⌃⌥S 悬浮投放窗。
        UserDefaults.standard.register(defaults: [
            SettingsKey.transferRetentionDays.rawValue: 7,
            SettingsKey.transferAutoRevealInFinder.rawValue: false,
            SettingsKey.transferNotifyOnSendSuccess.rawValue: true,
            SettingsKey.transferHotKeyEnabled.rawValue: true,
        ])
        let h = ServiceHub.live()
        h.validate()
        h.transfer.start()
        h.update.maybeAutoCheckOnLaunch()
        // 清理崩溃/强退遗留的重签工作区(defer 在强退时不执行,会积累数 GB)。
        DispatchQueue.global(qos: .utility).async { PathManager.cleanupStaleResignWorkspaces() }
        _hub = State(initialValue: h)
        appDelegate.configure(hub: h)
    }

    var body: some Scene {
        Window("EasySign", id: "main") {
            RootView(hub: hub)
                .modifier(UpdateSheet(service: hub.update))
                .modifier(MainWindowOpenBridge())
        }
        .windowResizability(.contentSize)
        .commands { UpdateCommands(update: hub.update) }

        Settings {
            SettingsView(settings: hub.settings, transfer: hub.transfer, update: hub.update)
        }
    }
}

// 外观统一走 NSApp.appearance:SwiftUI 的 preferredColorScheme(nil) 在 macOS
// 上不会清除窗口残留的强制外观(深色 → 跟随系统会卡在中间态),而
// NSApp.appearance = nil 可靠地恢复跟随系统,且一次作用于所有窗口。
extension GlassThemePreference {
    static var stored: GlassThemePreference {
        GlassThemePreference(rawValue: UserDefaults.standard.string(forKey: SettingsKey.interfaceTheme.rawValue) ?? "") ?? .system
    }

    func applyToApp() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct UpdateCommands: Commands {
    let update: UpdateService
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("检查更新…") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                update.checkForUpdates(silent: false)
            }
        }
    }
}

/// 把更新 sheet 与"已是最新/错误"提示挂到主窗口。
struct UpdateSheet: ViewModifier {
    @ObservedObject var service: UpdateService
    func body(content: Content) -> some View {
        content
            .sheet(item: $service.availableUpdate) { info in
                UpdateView(service: service, update: info)
            }
            .alert("已是最新版本", isPresented: $service.upToDateNotice) {
                Button("好") { }
            }
            .alert("检查更新", isPresented: Binding(
                get: { service.lastCheckError != nil },
                set: { if !$0 { service.lastCheckError = nil } }
            )) { Button("好") { } } message: { Text(service.lastCheckError ?? "") }
    }
}

extension Notification.Name {
    static let transferOpenMainWindow = Notification.Name("easysign.transfer.openMainWindow")
    static let transferSelectTool = Notification.Name("easysign.transfer.selectTool")
    static let transferMainWindowDidAppear = Notification.Name("easysign.transfer.mainWindowDidAppear")
    static let transferHotKeySettingChanged = Notification.Name("easysign.transfer.hotKeySettingChanged")
}

/// 接收 AppKit 层发来的「打开主窗口」请求，转发给 SwiftUI 的 openWindow(id: "main")。
private struct MainWindowOpenBridge: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .transferOpenMainWindow)) { _ in
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

/// 关闭最后一个窗口时不退出 App —— 互传/剪贴板同步需要常驻后台。
/// 保留 Dock 图标(不设置 LSUIElement),窗口可从菜单栏/通知/悬浮窗可靠重新打开。
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var transferService: TransferService?
    private var statusItemController: TransferStatusItemController?
    private var notificationManager: TransferNotificationManager?
    private var dropShelfController: TransferDropShelfController?
    private var hotKeyController: TransferHotKeyController?
    private var hotKeyObserver: NSObjectProtocol?
    private var mainWindowObserver: NSObjectProtocol?
    private weak var mainWindow: NSWindow?

    func configure(hub: ServiceHub) {
        guard transferService == nil else { return }
        self.transferService = hub.transfer
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        GlassThemePreference.stored.applyToApp()
        NSApp.servicesProvider = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        mainWindowObserver = NotificationCenter.default.addObserver(
            forName: .transferMainWindowDidAppear,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, let window = note.object as? NSWindow else { return }
            self.mainWindow = window
            window.delegate = self
        }
        setupTransferShell()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = hotKeyObserver {
            NotificationCenter.default.removeObserver(obs)
            hotKeyObserver = nil
        }
        if let obs = mainWindowObserver {
            NotificationCenter.default.removeObserver(obs)
            mainWindowObserver = nil
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 拦截主窗口关闭改为隐藏，确保 SwiftUI 视图层级与事件桥接始终存活，可随时从菜单栏/通知重开。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === mainWindow {
            sender.orderOut(nil)
            return false
        }
        return true
    }

    private func setupTransferShell() {
        guard let service = transferService, statusItemController == nil else { return }

        let openMain: () -> Void = { [weak self] in
            if let transferId = ToolRegistry.allTools.first(where: { $0 is TransferTool })?.id {
                NotificationCenter.default.post(name: .transferSelectTool, object: transferId)
            }
            if let window = self?.mainWindow ?? NSApp.windows.first(where: { $0.title == "EasySign" }) {
                self?.mainWindow = window
                window.delegate = self
                window.makeKeyAndOrderFront(nil)
            } else {
                NotificationCenter.default.post(name: .transferOpenMainWindow, object: nil)
            }
            NSApp.activate(ignoringOtherApps: true)
        }

        let notifications = TransferNotificationManager(logger: service.logger, onOpenMainWindow: openMain)
        let dropShelf = TransferDropShelfController(service: service, onOpenMainWindow: openMain)
        let statusItem = TransferStatusItemController(
            service: service,
            onOpenMainWindow: openMain,
            onToggleDropShelf: { [weak dropShelf] in
                dropShelf?.toggleNearMouse()
            }
        )
        let hotKey = TransferHotKeyController(
            onTrigger: { [weak dropShelf, weak service] in
                let shortcut = TransferHotKeyShortcut.load()
                service?.logger.log(.info, tool: "transfer", "全局快捷键 \(shortcut.displayString) 已触发悬浮投放窗")
                dropShelf?.toggleNearMouse()
            },
            onRegistrationChanged: { [weak service] shortcut, status in
                if status != noErr {
                    service?.logger.log(.warn, tool: "transfer", "全局快捷键 \(shortcut.displayString) 注册失败（可能已被其他应用占用），OSStatus=\(status)")
                } else {
                    service?.logger.log(.info, tool: "transfer", "全局快捷键 \(shortcut.displayString) 注册成功")
                }
            }
        )
        let hotKeyEnabled = UserDefaults.standard.object(forKey: SettingsKey.transferHotKeyEnabled.rawValue) as? Bool ?? true
        hotKey.apply(shortcut: TransferHotKeyShortcut.load(), enabled: hotKeyEnabled)

        hotKeyObserver = NotificationCenter.default.addObserver(
            forName: .transferHotKeySettingChanged,
            object: nil,
            queue: .main
        ) { [weak hotKey] _ in
            let enabled = UserDefaults.standard.object(forKey: SettingsKey.transferHotKeyEnabled.rawValue) as? Bool ?? true
            hotKey?.apply(shortcut: TransferHotKeyShortcut.load(), enabled: enabled)
        }

        service.onFileReceived = { [weak notifications] name, url, isImage, peerName in
            notifications?.notifyFileReceived(name: name, url: url, isImage: isImage, peerName: peerName)
        }
        service.onSendCompleted = { [weak notifications, weak dropShelf] names, peerName, source in
            if source == .dropShelf {
                dropShelf?.handleExternalSendCompleted(names: names, peerName: peerName)
                // 悬浮窗可见时已有绿色对勾反馈，避免重复弹系统成功通知。
                if dropShelf?.isVisible == true { return }
            }
            notifications?.notifySendCompleted(names: names, peerName: peerName, source: source)
        }
        service.onSendFailed = { [weak notifications, weak dropShelf] message, source in
            if source == .dropShelf {
                dropShelf?.handleExternalSendFailed(message: message)
            }
            notifications?.notifySendFailed(message: message, source: source)
        }

        self.notificationManager = notifications
        self.dropShelfController = dropShelf
        self.statusItemController = statusItem
        self.hotKeyController = hotKey
    }

    /// Finder 右键 → 服务 →「通过 EasySign 发送」回调入口（NSServices）。
    @objc func sendFilesViaService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        var urls = (pboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
        if urls.isEmpty, let paths = pboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            urls = paths.map { URL(fileURLWithPath: $0) }
        }
        guard !urls.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            self?.transferService?.sendFiles(urls, source: .finderService)
        }
    }
}
