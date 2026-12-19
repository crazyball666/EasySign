import Carbon.HIToolbox
import Foundation

/// 基于 Carbon RegisterEventHotKey 的全局快捷键控制器（无需辅助功能权限）。
/// 默认快捷键：⌃⌥S（唤起/收起互传悬浮投放窗）。
final class TransferHotKeyController {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private let onTrigger: () -> Void
    private let onRegistrationChanged: ((OSStatus) -> Void)?

    private static let signature: OSType = 0x4553484B // 'ESHK'
    private static let hotKeyID: UInt32 = 1

    init(onTrigger: @escaping () -> Void, onRegistrationChanged: ((OSStatus) -> Void)? = nil) {
        self.onTrigger = onTrigger
        self.onRegistrationChanged = onRegistrationChanged
        installHandlerIfNeeded()
    }

    deinit {
        unregister()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            register()
        } else {
            unregister()
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return noErr }
            var hkID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            if status == noErr && hkID.signature == TransferHotKeyController.signature && hkID.id == TransferHotKeyController.hotKeyID {
                let controller = Unmanaged<TransferHotKeyController>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    controller.onTrigger()
                }
            }
            return noErr
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, userData, &eventHandlerRef)
        if status != noErr {
            onRegistrationChanged?(status)
        }
    }

    private func register() {
        guard hotKeyRef == nil else { return }
        let id = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        let modifiers = UInt32(controlKey | optionKey)
        let keyCode = UInt32(kVK_ANSI_S)
        let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        onRegistrationChanged?(status)
    }

    private func unregister() {
        guard let ref = hotKeyRef else { return }
        UnregisterEventHotKey(ref)
        hotKeyRef = nil
    }
}
