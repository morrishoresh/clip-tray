import AppKit
import Carbon

/// The system-wide shortcut that opens the tray; ⇧⌘V unless changed. Kept across launches.
/// A new one is recorded from the next key-down the tray sees while `isRecording`.
final class TrayShortcut: ObservableObject {
    struct Combo: Codable, Equatable {
        /// Virtual key code (kVK_…).
        var keyCode: Int
        /// Carbon modifier flags (cmdKey, shiftKey, …).
        var modifiers: Int
        /// Key as shown, e.g. "V" or "Space".
        var key: String

        static let standard = Combo(keyCode: kVK_ANSI_V, modifiers: cmdKey | shiftKey, key: "V")

        /// In the system's modifier order, e.g. "⌃⌥⇧⌘V".
        var display: String { parts.joined() }

        /// Modifier symbols in the system's order, then the key, e.g. ["⇧", "⌘", "V"].
        var parts: [String] {
            [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
                .filter { modifiers & $0.0 != 0 }.map(\.1) + [key]
        }
    }

    @Published private(set) var combo: Combo
    /// False when another app holds `combo`.
    @Published private(set) var isRegistered = false
    @Published private(set) var isRecording = false
    /// Why the last recorded combination was refused.
    @Published private(set) var problem: String?

    private static let defaultsKey = "trayShortcut"
    private var hotKey: HotKey?
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        combo = UserDefaults.standard.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(Combo.self, from: $0) } ?? .standard
        register()
    }

    /// The current shortcut stops working until recording ends, so pressing it can be recorded again.
    func startRecording() {
        hotKey = nil
        problem = nil
        isRecording = true
    }

    func cancelRecording() {
        guard isRecording else { return }
        isRecording = false
        problem = nil
        register()
    }

    func resetToStandard() {
        cancelRecording()
        set(.standard)
    }

    /// Records `event` as the new shortcut while recording. Returns false when not recording.
    func record(_ event: NSEvent) -> Bool {
        guard isRecording else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if Int(event.keyCode) == kVK_Escape, flags.isEmpty {
            cancelRecording()
            return true
        }
        guard !flags.isDisjoint(with: [.command, .option, .control]) else {
            problem = "Include ⌘, ⌥ or ⌃"
            return true
        }
        var modifiers = 0
        if flags.contains(.command) { modifiers |= cmdKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.control) { modifiers |= controlKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        let new = Combo(keyCode: Int(event.keyCode), modifiers: modifiers, key: Self.keyName(event))
        let old = combo
        if set(new) {
            isRecording = false
            problem = nil
        } else {
            set(old)
            hotKey = nil
            problem = "\(new.display) is used by another app"
        }
        return true
    }

    @discardableResult
    private func set(_ new: Combo) -> Bool {
        combo = new
        if let data = try? JSONEncoder().encode(new) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
        return register()
    }

    @discardableResult
    private func register() -> Bool {
        // Released first, so registering the same combination again succeeds.
        hotKey = nil
        hotKey = HotKey(keyCode: combo.keyCode, modifiers: combo.modifiers, action: action)
        isRegistered = hotKey != nil
        return isRegistered
    }

    private static let specialKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    /// The key without modifiers applied, so ⇧1 shows as 1, not !.
    private static func keyName(_ event: NSEvent) -> String {
        specialKeys[Int(event.keyCode)] ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? "?"
    }
}
