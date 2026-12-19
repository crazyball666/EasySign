import AppKit
import Carbon.HIToolbox
import Foundation

/// 全局快捷键定义（Carbon keyCode + modifiers），支持持久化与展示。
struct TransferHotKeyShortcut: Equatable {
    let keyCode: UInt32
    let carbonModifiers: UInt32

    /// 默认使用 ⌃⌥S（可在设置中自定义录制）。
    static let defaultShortcut = TransferHotKeyShortcut(
        keyCode: UInt32(kVK_ANSI_S),
        carbonModifiers: UInt32(controlKey | optionKey)
    )

    static let keyCodeDefaultsKey = SettingsKey.transferHotKeyKeyCode.rawValue
    static let modifiersDefaultsKey = SettingsKey.transferHotKeyModifiers.rawValue

    static func load(from defaults: UserDefaults = .standard) -> TransferHotKeyShortcut {
        guard defaults.object(forKey: keyCodeDefaultsKey) != nil,
              defaults.object(forKey: modifiersDefaultsKey) != nil else {
            return .defaultShortcut
        }
        let code = UInt32(max(0, defaults.integer(forKey: keyCodeDefaultsKey)))
        let mods = UInt32(max(0, defaults.integer(forKey: modifiersDefaultsKey)))
        return mods == 0 ? .defaultShortcut : TransferHotKeyShortcut(keyCode: code, carbonModifiers: mods)
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(Int(keyCode), forKey: Self.keyCodeDefaultsKey)
        defaults.set(Int(carbonModifiers), forKey: Self.modifiersDefaultsKey)
    }

    static func clear(from defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: keyCodeDefaultsKey)
        defaults.removeObject(forKey: modifiersDefaultsKey)
    }

    static func from(event: NSEvent) -> TransferHotKeyShortcut? {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        var carbonMods: UInt32 = 0
        if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
        if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
        if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }
        if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
        guard carbonMods != 0 else { return nil }
        return TransferHotKeyShortcut(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
    }

    var displayString: String {
        var s = ""
        if carbonModifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        s += Self.keyName(for: keyCode)
        return s
    }

    private static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        default: return "Key(\(keyCode))"
        }
    }
}

/// 基于 Carbon RegisterEventHotKey 的全局快捷键控制器（无需辅助功能权限）。
/// 默认快捷键：⌃⌥S（唤起/收起互传悬浮投放窗），可在设置中自定义录制。
final class TransferHotKeyController {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private let onTrigger: () -> Void
    private let onRegistrationChanged: ((TransferHotKeyShortcut, OSStatus) -> Void)?
    private(set) var currentShortcut: TransferHotKeyShortcut = .defaultShortcut

    private static let signature: OSType = 0x4553484B // 'ESHK'
    private static let hotKeyID: UInt32 = 1

    init(
        onTrigger: @escaping () -> Void,
        onRegistrationChanged: ((TransferHotKeyShortcut, OSStatus) -> Void)? = nil
    ) {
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

    func apply(shortcut: TransferHotKeyShortcut, enabled: Bool) {
        unregister()
        currentShortcut = shortcut
        if enabled {
            register(shortcut)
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
        let target = GetEventDispatcherTarget()
        let status = InstallEventHandler(target, callback, 1, &eventType, userData, &eventHandlerRef)
        if status != noErr {
            onRegistrationChanged?(currentShortcut, status)
        }
    }

    private func register(_ shortcut: TransferHotKeyShortcut) {
        guard hotKeyRef == nil else { return }
        let id = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.carbonModifiers,
            id,
            GetEventDispatcherTarget(),
            0,
            &hotKeyRef
        )
        onRegistrationChanged?(shortcut, status)
    }

    private func unregister() {
        guard let ref = hotKeyRef else { return }
        UnregisterEventHotKey(ref)
        hotKeyRef = nil
    }
}
