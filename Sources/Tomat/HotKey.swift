import Carbon.HIToolbox

/// A few fixed global shortcuts. Carbon's RegisterEventHotKey works system-wide
/// without asking for Accessibility permission.
enum HotkeyPreset: String, CaseIterable, Identifiable {
    case off, ctrlOptSpace, shiftCmdSpace, ctrlOptP

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .ctrlOptSpace: "⌃⌥Space"
        case .shiftCmdSpace: "⇧⌘Space"
        case .ctrlOptP: "⌃⌥P"
        }
    }

    fileprivate var carbon: (key: UInt32, modifiers: UInt32)? {
        switch self {
        case .off: nil
        case .ctrlOptSpace: (UInt32(kVK_Space), UInt32(controlKey | optionKey))
        case .shiftCmdSpace: (UInt32(kVK_Space), UInt32(shiftKey | cmdKey))
        case .ctrlOptP: (UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey))
        }
    }
}

@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    var onPress: () -> Void = {}
    private var ref: EventHotKeyRef?
    private var handlerInstalled = false

    func apply(_ preset: HotkeyPreset) {
        if let ref {
            UnregisterEventHotKey(ref)
            self.ref = nil
        }
        guard let combo = preset.carbon else { return }
        installHandler()
        let id = EventHotKeyID(signature: OSType(0x544D_4154), id: 1) // "TMAT"
        RegisterEventHotKey(combo.key, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
    }

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            MainActor.assumeIsolated { HotKeyCenter.shared.onPress() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
