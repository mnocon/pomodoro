import AppKit
import Carbon.HIToolbox

/// Registers the global ⌃⌥⌘P (primary) and ⌃⌥⌘S (secondary extend/snooze)
/// hotkeys via Carbon's RegisterEventHotKey, which works without Accessibility
/// permission and from an unbundled binary (unlike a CGEventTap).
final class HotkeyManager {
    private static let signature: OSType = 0x504D_4452 // 'PMDR'
    private static let primaryID: UInt32 = 1
    private static let secondaryID: UInt32 = 2

    var onPrimaryHotkey: (() -> Void)?
    var onSecondaryHotkey: (() -> Void)?

    private var primaryHotKeyRef: EventHotKeyRef?
    private var secondaryHotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    init() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr, hotKeyID.signature == HotkeyManager.signature else {
                return noErr
            }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            switch hotKeyID.id {
            case HotkeyManager.primaryID:
                DispatchQueue.main.async { manager.onPrimaryHotkey?() }
            case HotkeyManager.secondaryID:
                DispatchQueue.main.async { manager.onSecondaryHotkey?() }
            default:
                break
            }
            return noErr
        }, 1, &eventSpec, selfPtr, &handlerRef)

        let modifiers = UInt32(controlKey | optionKey | cmdKey)

        let primaryHotKeyID = EventHotKeyID(signature: Self.signature, id: Self.primaryID)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_P),
            modifiers,
            primaryHotKeyID,
            GetApplicationEventTarget(),
            0,
            &primaryHotKeyRef
        )

        let secondaryHotKeyID = EventHotKeyID(signature: Self.signature, id: Self.secondaryID)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_S),
            modifiers,
            secondaryHotKeyID,
            GetApplicationEventTarget(),
            0,
            &secondaryHotKeyRef
        )
    }

    deinit {
        if let primaryHotKeyRef { UnregisterEventHotKey(primaryHotKeyRef) }
        if let secondaryHotKeyRef { UnregisterEventHotKey(secondaryHotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
