import AppKit
import SwiftUI

/// The tabs: All, the types most used first, Favorites and Saved, with the View button on the right.
struct FilterBar: View {
    @ObservedObject var selection: TraySelection

    var body: some View {
        HStack(spacing: 2) {
            ForEach(selection.filters, id: \.self) { filter in
                FilterPill(title: filter.label, symbol: Self.symbol(for: filter), selected: selection.filter == filter) {
                    selection.filter = filter
                }
            }
            Spacer(minLength: 8)
            ViewButton(selection: selection)
        }
    }

    private static func symbol(for filter: TrayFilter) -> String? {
        switch filter {
        case .favorites: return "star.fill"
        case .savedTrays: return "tray.2.fill"
        default: return nil
        }
    }
}

/// One tab: filled with the accent color when it is the one showing.
struct FilterPill: View {
    let title: String
    var symbol: String?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Hoverable { hovering in
            Button(action: action) {
                HStack(spacing: 4) {
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                    }
                    Text(title).font(.system(size: 12, weight: selected ? .semibold : .medium))
                }
                .foregroundStyle(selected ? Color.white : (hovering ? Color.primary : Color.secondary))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(hovering ? 0.10 : 0)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// States how the cards are ordered and grouped, and opens the options for it.
struct ViewButton: View {
    @ObservedObject var selection: TraySelection

    private var summary: String {
        (selection.sort == .recent ? "Recent" : "Most pasted") + (selection.grouping == .app ? " · By app" : "")
    }

    var body: some View {
        Hoverable { hovering in
            Button { selection.isShowingView.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: selection.sort == .recent ? "clock" : "flame.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(summary).font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(selection.isShowingView || hovering ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(Color.primary.opacity(selection.isShowingView ? 0.14 : (hovering ? 0.10 : 0.06))))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .accessibilityLabel("View options")
        .popover(isPresented: $selection.isShowingView, arrowEdge: .bottom) {
            ViewOptionsView(selection: selection)
        }
    }
}

/// Opens or closes the temporary tray; lit in the tray's colors while it is open and collecting copies.
struct TempTrayButton: View {
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Hoverable { hovering in
            Button(action: action) {
                HStack(spacing: 5) {
                    Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 11, weight: .semibold))
                    Text("Temp Tray").font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(isOpen ? Color.white : (hovering ? Color.primary : Color.secondary))
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(Capsule().fill(isOpen ? AnyShapeStyle(Design.trayGradient)
                                                  : AnyShapeStyle(Color.primary.opacity(hovering ? 0.14 : 0.08))))
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
        }
        .trayTooltip(isOpen ? "Temporary Tray is open: copies go there, not to this tray. Click to close it."
                            : "Temporary Tray: a separate tray for collecting items; copies go there while it is open",
                     .belowTrailing)
        .accessibilityLabel("Temporary Tray")
    }
}

/// Button for the footer: a quiet capsule, or a filled one for the main action.
struct BarButton: View {
    enum Style { case quiet, destructive }

    let title: String
    var symbol: String?
    var style = Style.quiet
    let action: () -> Void

    var body: some View {
        Hoverable { hovering in
            Button(action: action) {
                HStack(spacing: 4) {
                    if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
                    Text(title).font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(style == .destructive ? Color.white : (hovering ? Color.primary : Color.secondary))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(fill(hovering)))
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
        }
    }

    private func fill(_ hovering: Bool) -> Color {
        switch style {
        case .quiet: return Color.primary.opacity(hovering ? 0.14 : 0.07)
        case .destructive: return Color.red.opacity(hovering ? 1 : 0.88)
        }
    }
}

/// Heading of an app's cards when grouping by app: its icon, name and count, and a button that marks them all.
struct SectionHeaderView: View {
    let section: TraySection
    let allMarked: Bool
    let onToggleAll: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            if let icon = section.icon {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            }
            Text(section.title ?? "")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Text("\(section.cards.count)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Hoverable { hovering in
                Button(action: onToggleAll) {
                    Text(allMarked ? "Deselect" : "Select All")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(hovering ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 2)
        .frame(height: TrayView.sectionHeaderHeight, alignment: .bottom)
        .padding(.top, 2)
    }
}
