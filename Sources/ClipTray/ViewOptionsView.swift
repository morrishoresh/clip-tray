import SwiftUI

/// Popover opened by the View button: how the cards are ordered, grouped and sized.
struct ViewOptionsView: View {
    @ObservedObject var selection: TraySelection

    var body: some View {
        VStack(spacing: 10) {
            SettingsCard {
                SettingsRow("Order", symbol: "arrow.up.arrow.down", color: .blue,
                            detail: selection.sort == .recent ? "Newest first" : "Most pasted first") {
                    HStack(spacing: 4) {
                        Chip(title: "Recent", selected: selection.sort == .recent) { selection.sort = .recent }
                        Chip(title: "Most Pasted", selected: selection.sort == .mostPasted) { selection.sort = .mostPasted }
                    }
                }
                Divider().padding(.leading, SettingsRow<EmptyView>.indent)
                SettingsRow("Group", symbol: "square.stack.3d.up.fill", color: .orange,
                            detail: selection.grouping == .app ? "By app, most used first" : "One list") {
                    HStack(spacing: 4) {
                        Chip(title: "None", selected: selection.grouping == .none) { selection.grouping = .none }
                        Chip(title: "By App", selected: selection.grouping == .app) { selection.grouping = .app }
                    }
                }
            }
            SettingsCard {
                SettingsRow("Card Size", symbol: "square.grid.2x2.fill", color: .purple, detail: selection.tileSize.label) {
                    HStack(spacing: 4) {
                        ForEach(Array(TileSize.allCases.enumerated()), id: \.element) { index, size in
                            TileSizeButton(side: 8 + CGFloat(index) * 3, selected: selection.tileSize == size) {
                                selection.tileSize = size
                            }
                            .accessibilityLabel(size.label)
                        }
                    }
                }
                Divider().padding(.leading, SettingsRow<EmptyView>.indent)
                SettingsRow("Favorites", symbol: "star.fill", color: .yellow,
                            detail: selection.showsFavoritesInOtherTabs ? "Also shown in All and the type tabs" : "Only in the Favorites tab") {
                    Toggle("", isOn: $selection.showsFavoritesInOtherTabs)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            }
        }
        .padding(12)
        .frame(width: 340)
    }
}

/// Square drawn at the size of the card it picks.
private struct TileSizeButton: View {
    let side: CGFloat
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Hoverable { hovering in
            Button(action: action) {
                RoundedRectangle(cornerRadius: side / 4, style: .continuous)
                    .fill(selected ? Color.white : Color.primary.opacity(0.5))
                    .frame(width: side, height: side)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? Color.accentColor : Color.primary.opacity(hovering ? 0.14 : 0.08)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
    }
}
