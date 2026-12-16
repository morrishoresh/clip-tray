import AppKit

/// ⌘⌘V: tap ⌘, press it again and hold, then press V to paste the clipboard's text without its formatting.
/// A session event tap swallows that V, so the app never sees a plain ⌘V; ClipTray then pastes the plain text itself.
/// Needs Accessibility, as the area-capture shortcut does.
final class PlainTextPaste {
    /// Whether ⌘⌘ is held now, so a V press is ⌘⌘V.
    var isArmed: () -> Bool = { false }
    /// Called on the main thread for ⌘⌘V.
    var onPaste: () -> Void = {}

    private static let vKey: Int64 = 9
    private var tap: CFMachPort?

    func start() {
        guard tap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: plainTextPasteCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            // Accessibility not granted yet; checks again until it is.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.start() }
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        case .keyDown:
            guard event.getIntegerValueField(.keyboardEventKeycode) == Self.vKey,
                  event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
                  event.flags.contains(.maskCommand), isArmed() else { return pass }
            onPaste()
            return nil
        default:
            return pass
        }
    }
}

private func plainTextPasteCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                    refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<PlainTextPaste>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
