import Foundation
import Carbon

private var gHotkeyAction: ((UInt32) -> Void)?

private func hotkeyEventHandler(_ call: EventHandlerCallRef?,
                                _ event: EventRef?,
                                _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event = event else { return noErr }
    var hkID = EventHotKeyID()
    let err = GetEventParameter(event,
                                EventParamName(kEventParamDirectObject),
                                EventParamType(typeEventHotKeyID),
                                nil,
                                MemoryLayout<EventHotKeyID>.size,
                                nil,
                                &hkID)
    if err == noErr {
        gHotkeyAction?(hkID.id)
    }
    return noErr
}

/// Carbon 全局热键：不需要辅助功能权限，系统级生效。
final class HotkeyManager {
    private var refs: [EventHotKeyRef] = []
    private var handlerRef: EventHandlerRef?

    func install(handler: @escaping (UInt32) -> Void) {
        gHotkeyAction = handler
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotkeyEventHandler, 1, &spec, nil, &handlerRef)
    }

    @discardableResult
    func add(id: UInt32, keyCode: Int, modifiers: Int) -> Bool {
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x4C524543), id: id) // 'LREC'
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hkID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref = ref {
            refs.append(ref)
            return true
        }
        return false
    }

    deinit {
        for r in refs { UnregisterEventHotKey(r) }
        if let h = handlerRef { RemoveEventHandler(h) }
    }
}
