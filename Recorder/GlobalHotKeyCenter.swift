import Carbon
import Foundation

/// System-wide global hotkeys via Carbon `RegisterEventHotKey` (works in any full-screen app without Accessibility permission).
@MainActor
final class GlobalHotKeyCenter {
    enum Action: UInt32, CaseIterable, Sendable {
        case toggleRecording = 1
        case togglePause = 2
        case addBookmark = 3
        case toggleMiniMode = 4

        var keyCode: UInt32 {
            switch self {
            case .toggleRecording: UInt32(kVK_ANSI_R)
            case .togglePause: UInt32(kVK_ANSI_P)
            case .addBookmark: UInt32(kVK_ANSI_K)
            case .toggleMiniMode: UInt32(kVK_ANSI_M)
            }
        }

        var modifiers: UInt32 {
            UInt32(controlKey | optionKey | cmdKey)
        }

        var shortcutHint: String {
            switch self {
            case .toggleRecording: "⌃⌥⌘R"
            case .togglePause: "⌃⌥⌘P"
            case .addBookmark: "⌃⌥⌘K"
            case .toggleMiniMode: "⌃⌥⌘M"
            }
        }
    }

    private static let signature: OSType = 0x5348594E // 'SHYN'
    private static weak var sharedInstance: GlobalHotKeyCenter?

    private var handler: (@MainActor (Action) -> Void)?
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []

    func register(handler: @escaping @MainActor (Action) -> Void) {
        unregister()
        self.handler = handler
        Self.sharedInstance = self

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return noErr }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr,
                      hotKeyID.signature == GlobalHotKeyCenter.signature,
                      let action = GlobalHotKeyCenter.Action(rawValue: hotKeyID.id) else {
                    return noErr
                }
                Task { @MainActor in
                    GlobalHotKeyCenter.sharedInstance?.dispatch(action)
                }
                return noErr
            },
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )
        guard status == noErr else { return }

        for action in Action.allCases {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.rawValue)
            if RegisterEventHotKey(action.keyCode, action.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr,
               let ref {
                hotKeyRefs.append(ref)
            }
        }
    }

    func unregister() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        handler = nil
    }

    private func dispatch(_ action: Action) {
        handler?(action)
    }
}
