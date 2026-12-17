import AppKit

/// What AreaCapture takes: a marked area, a whole window, or a whole screen.
/// Frames are in global screen coordinates (origin at the bottom left of the primary screen).
enum CaptureTarget: Equatable {
    case area(NSRect)
    case window(CGWindowID, frame: NSRect, owner: String?)
    case screen(NSRect)

    var frame: NSRect {
        switch self {
        case .area(let frame), .window(_, let frame, _), .screen(let frame): return frame
        }
    }

    /// What the capture HUD calls it: the app a window belongs to, or "Screen".
    var name: String {
        switch self {
        case .area: return "Area"
        case .window(_, _, let owner): return owner ?? "Window"
        case .screen: return "Screen"
        }
    }

    struct Window {
        let id: CGWindowID
        let frame: NSRect
        /// The app the window belongs to.
        let owner: String?
    }

    /// Windows of other apps on screen, front to back, from the normal level up to below the Dock.
    /// The desktop, Dock and menu bar are left out.
    static func windows() -> [Window] {
        guard let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let layer = info[kCGWindowLayer as String] as? Int, (0..<dockLevel).contains(layer),
                  (info[kCGWindowOwnerPID as String] as? pid_t) != ownPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = (info[kCGWindowBounds as String] as? NSDictionary)
                    .flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }) else { return nil }
            // Window bounds have a top-left origin.
            let frame = NSRect(x: bounds.minX, y: primary.frame.maxY - bounds.maxY, width: bounds.width, height: bounds.height)
            return Window(id: id, frame: frame, owner: info[kCGWindowOwnerName as String] as? String)
        }
    }

    /// The front window under `point`, or the whole screen where there is no window (desktop, menu bar, Dock).
    static func under(_ point: NSPoint, windows: [Window]) -> CaptureTarget? {
        if let window = windows.first(where: { $0.frame.contains(point) }) {
            return .window(window.id, frame: window.frame, owner: window.owner)
        }
        return NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }).map { .screen($0.frame) }
    }

    /// screencapture options that select the target. Windows are taken without their shadow.
    var screencaptureArguments: [String] {
        switch self {
        case .window(let id, _, _):
            return ["-o", "-l", String(id)]
        case .area(let rect), .screen(let rect):
            // -R takes top-left-origin coordinates relative to the primary screen.
            let top = (NSScreen.screens.first?.frame.maxY ?? 0) - rect.maxY
            return ["-R", [rect.minX, top, rect.width, rect.height].map { String(Int($0.rounded())) }.joined(separator: ",")]
        }
    }
}
