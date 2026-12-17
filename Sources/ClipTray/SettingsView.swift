import AppKit
import SwiftUI

/// Settings popover opened by the toolbar's gear button.
struct SettingsView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var selection: TraySelection
    @ObservedObject var usage: UsageStats
    @Binding var launchAtLogin: Bool
    let setCapacity: (Int) -> Void
    /// Closes the popover and opens the custom history size field in the footer.
    let onCustomCapacity: () -> Void
    let onQuit: () -> Void
    /// Mirrors `CaptureThumbnail.lifetime`, so the chips update when one is picked.
    @StateObject private var thumbnailSetting = ThumbnailSetting()
    @StateObject private var permissions = PermissionState()

    private var lifetime: TimeInterval {
        get { thumbnailSetting.lifetime }
        nonmutating set { thumbnailSetting.lifetime = newValue }
    }

    var body: some View {
        VStack(spacing: 10) {
            SettingsCard {
                SettingsRow("Launch at Login", symbol: "power", color: .green) {
                    Toggle("", isOn: $launchAtLogin)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            }
            SettingsCard {
                SettingsRow("History", symbol: "clock.arrow.circlepath", color: .blue, detail: "Items kept besides favorites") {
                    EmptyView()
                }
                HStack(spacing: 4) {
                    ForEach(Array(Set(ClipboardStore.capacityChoices + [store.capacity])).sorted(), id: \.self) { capacity in
                        Chip(title: "\(capacity)", selected: store.capacity == capacity) { setCapacity(capacity) }
                    }
                    Chip(title: "Custom…", selected: false, action: onCustomCapacity)
                }
                .padding(.leading, SettingsRow<EmptyView>.indent)
                Divider().padding(.leading, SettingsRow<EmptyView>.indent)
                SettingsRow("Learned Order", symbol: "brain", color: .pink, detail: "Types and apps, most used first") {
                    Chip(title: "Reset", selected: false) {
                        usage.reset()
                        selection.sortFilterKinds()
                    }
                    .disabled(usage.isEmpty)
                }
            }
            SettingsCard {
                SettingsRow("Screen Capture", symbol: "camera.viewfinder", color: .teal, detail: "Tap a key twice, hold it, then drag or click") {
                    EmptyView()
                }
                VStack(spacing: 6) {
                    ShortcutRow(keys: "⌘⌘", title: "Copy an image", detail: "Drag an area, or click a window")
                    ShortcutRow(keys: "⌥⌥", title: "Copy the text", detail: "The words in the area or window")
                    ShortcutRow(keys: "⌘⌘ V", title: "Paste as plain text", detail: "Without the formatting")
                }
                .padding(.leading, SettingsRow<EmptyView>.indent)
                Divider().padding(.leading, SettingsRow<EmptyView>.indent)
                SettingsRow("Thumbnail", symbol: "photo.on.rectangle.angled", color: .teal,
                            detail: lifetime == 0 ? "Off" : "Stays after a capture; drag it into an app") {
                    EmptyView()
                }
                HStack(spacing: 4) {
                    ForEach(CaptureThumbnail.lifetimeChoices, id: \.self) { seconds in
                        Chip(title: seconds == 0 ? "Off" : "\(Int(seconds)) s", selected: lifetime == seconds) {
                            lifetime = seconds
                            CaptureThumbnail.lifetime = seconds
                        }
                    }
                }
                .padding(.leading, SettingsRow<EmptyView>.indent)
                if !permissions.accessibility || !permissions.screenRecording {
                    Divider().padding(.leading, SettingsRow<EmptyView>.indent)
                    VStack(spacing: 6) {
                        if !permissions.accessibility {
                            PermissionRow(title: "Accessibility", detail: "Needed for ⌘⌘ and ⌥⌥",
                                          action: permissions.openAccessibility)
                        }
                        if !permissions.screenRecording {
                            PermissionRow(title: "Screen Recording", detail: "Needed to capture the screen",
                                          action: permissions.openScreenRecording)
                        }
                    }
                    .padding(.leading, SettingsRow<EmptyView>.indent)
                }
            }
            HStack {
                Text("ClipTray")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                BarButton(title: "Quit ClipTray", symbol: "power", action: onQuit)
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .frame(width: 340)
        .onAppear { permissions.refresh() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in permissions.refresh() }
    }
}

/// Rounded block that groups related rows.
struct SettingsCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder _ content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// An icon, a title with a line of detail under it, and controls on the right.
struct SettingsRow<Trailing: View>: View {
    /// Left edge of a row's text, past its icon.
    static var indent: CGFloat { 32 }

    let title: String
    let symbol: String
    let color: Color
    var detail: String?
    private let trailing: Trailing

    init(_ title: String, symbol: String, color: Color, detail: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.symbol = symbol
        self.color = color
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 10) {
            SymbolBadge(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium))
                if let detail {
                    Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

/// A shortcut: its keys, what it does, and how to use it.
private struct ShortcutRow: View {
    let keys: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(keys.split(separator: " ").map(String.init), id: \.self) { KeyCap($0) }
            }
            .frame(width: 54, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 11, weight: .medium))
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }
}

/// A permission the capture needs and ClipTray lacks, with a button that opens its pane in System Settings.
private struct PermissionRow: View {
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Color.orange).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(title) is off").font(.system(size: 11, weight: .medium))
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Chip(title: "Open Settings", selected: false, action: action)
        }
    }
}

/// Whether the permissions the capture shortcuts need are granted; read again while the popover is open.
final class PermissionState: ObservableObject {
    @Published private(set) var accessibility = AXIsProcessTrusted()
    @Published private(set) var screenRecording = CGPreflightScreenCaptureAccess()

    func refresh() {
        let trusted = AXIsProcessTrusted(), recording = CGPreflightScreenCaptureAccess()
        if trusted != accessibility { accessibility = trusted }
        if recording != screenRecording { screenRecording = recording }
    }

    func openAccessibility() {
        // Shows the system prompt, which also adds ClipTray to the list.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        open("Privacy_Accessibility")
    }

    func openScreenRecording() {
        CGRequestScreenCaptureAccess()
        open("Privacy_ScreenCapture")
    }

    private func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private final class ThumbnailSetting: ObservableObject {
    @Published var lifetime = CaptureThumbnail.lifetime
}
