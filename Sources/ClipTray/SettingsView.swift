import SwiftUI

/// Settings popover opened by the footer's gear button.
struct SettingsView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var selection: TraySelection
    @ObservedObject var usage: UsageStats
    @ObservedObject var shortcut: TrayShortcut
    @Binding var launchAtLogin: Bool
    let setCapacity: (Int) -> Void
    /// Closes the popover and opens the custom history size field in the footer.
    let onCustomCapacity: () -> Void
    /// Closes the popover and records a new shortcut in the footer.
    let onChangeShortcut: () -> Void
    /// Mirrors `CaptureThumbnail.lifetime`, so the chips update when one is picked.
    @StateObject private var thumbnailSetting = ThumbnailSetting()
    private var lifetime: TimeInterval {
        get { thumbnailSetting.lifetime }
        nonmutating set { thumbnailSetting.lifetime = newValue }
    }

    var body: some View {
        VStack(spacing: 10) {
            card {
                row("Launch at Login", symbol: "power", color: .green) {
                    Toggle("", isOn: $launchAtLogin)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            }
            card {
                row("History", symbol: "clock.arrow.circlepath", color: .blue, detail: "Items kept besides favorites") {
                    EmptyView()
                }
                HStack(spacing: 4) {
                    ForEach(Array(Set(ClipboardStore.capacityChoices + [store.capacity])).sorted(), id: \.self) { capacity in
                        Chip(title: "\(capacity)", selected: store.capacity == capacity) { setCapacity(capacity) }
                    }
                    Chip(title: "Custom…", selected: false, action: onCustomCapacity)
                }
                .padding(.leading, Self.indent)
                Divider().padding(.leading, Self.indent)
                row("Tile Size", symbol: "square.grid.2x2.fill", color: .purple, detail: selection.tileSize.label) {
                    HStack(spacing: 4) {
                        ForEach(Array(TileSize.allCases.enumerated()), id: \.element) { index, size in
                            TileSizeButton(side: 8 + CGFloat(index) * 3, selected: selection.tileSize == size) {
                                selection.tileSize = size
                            }
                            .help(size.label)
                        }
                    }
                }
            }
            card {
                row("Capture Thumbnail", symbol: "photo.on.rectangle.angled", color: .teal,
                    detail: lifetime == 0 ? "Off" : "Shown after a ⌘⌘ capture; drag it into an app") {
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
                .padding(.leading, Self.indent)
            }
            card {
                row("Open Tray", symbol: "keyboard", color: .gray,
                    detail: shortcut.isRegistered ? "Shortcut from any app" : "Used by another app") {
                    HStack(spacing: 3) {
                        if !shortcut.isRegistered {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.multicolor)
                                .help("\(shortcut.combo.display) is used by another app")
                        }
                        ForEach(Array(shortcut.combo.parts.enumerated()), id: \.offset) { Keycap(label: $0.element) }
                    }
                }
                HStack(spacing: 4) {
                    Chip(title: "Change…", selected: false, action: onChangeShortcut)
                    Chip(title: "Reset to \(TrayShortcut.Combo.standard.display)", selected: false) { shortcut.resetToStandard() }
                        .disabled(shortcut.combo == .standard && shortcut.isRegistered)
                }
                .padding(.leading, Self.indent)
            }
            card {
                row("Learned Order", symbol: "brain", color: .pink, detail: "Types and apps by use") {
                    Chip(title: "Reset", selected: false) {
                        usage.reset()
                        selection.sortFilterKinds()
                    }
                    .disabled(usage.isEmpty)
                }
            }
        }
        .padding(12)
        .frame(width: 330)
    }

    /// Left edge of a row's text, past its icon.
    private static let indent: CGFloat = 32

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func row<Trailing: View>(_ title: String, symbol: String, color: Color, detail: String? = nil,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            SettingsIcon(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium))
                if let detail {
                    Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// White symbol on a rounded square of `color`, as in System Settings.
private struct SettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(LinearGradient(colors: [color.opacity(0.8), color], startPoint: .top, endPoint: .bottom)))
            .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
    }
}

/// Small capsule button; filled with the accent color when `selected`.
private struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(selected ? Color.white : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.08)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Square drawn at the size of the tile it picks.
private struct TileSizeButton: View {
    let side: CGFloat
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: side / 4, style: .continuous)
                .fill(selected ? Color.white : Color.primary.opacity(0.5))
                .frame(width: side, height: side)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Color.accentColor : Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// One key of a shortcut, drawn as a key cap.
private struct Keycap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .frame(minWidth: 20, minHeight: 20)
            .padding(.horizontal, label.count > 1 ? 4 : 0)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                    .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
            )
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
    }
}

/// Dims while pressed.
private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

private final class ThumbnailSetting: ObservableObject {
    @Published var lifetime = CaptureThumbnail.lifetime
}
