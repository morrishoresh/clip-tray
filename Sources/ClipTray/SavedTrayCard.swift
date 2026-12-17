import SwiftUI

/// A saved temporary tray in the Saved tab: up to four of its items, its age, and Open and Delete. Double-click opens it.
struct SavedTrayCard: View {
    let tray: SavedTray
    let size: TileSize
    let onOpen: () -> Void
    let onDelete: () -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous) }

    var body: some View {
        Hoverable { hovering in
            VStack(spacing: 0) {
                header(hovering: hovering)
                mosaic
                    .frame(width: size.previewWidth, height: size.previewHeight)
                    .background(RoundedRectangle(cornerRadius: Design.previewRadius, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.75)))
                    .clipShape(RoundedRectangle(cornerRadius: Design.previewRadius, style: .continuous))
                footer
            }
            .frame(width: size.cardWidth, height: size.cardHeight, alignment: .top)
            .background(shape.fill(Color.primary.opacity(hovering ? 0.09 : 0.06))
                .overlay(shape.fill(LinearGradient(colors: [Color.orange.opacity(0.08), Color.orange.opacity(0.01)],
                                                   startPoint: .top, endPoint: .bottom))))
            .clipShape(shape)
            .overlay(shape.strokeBorder(hovering ? Color.accentColor.opacity(0.6) : Design.hairline, lineWidth: hovering ? 1.5 : 0.5))
            .shadow(color: .black.opacity(hovering ? 0.28 : 0.10), radius: hovering ? 7 : 2, y: hovering ? 3 : 1)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .contentShape(Rectangle())
        }
        .onTapGesture(count: 2, perform: onOpen)
        .contextMenu {
            Button("Open", action: onOpen)
            Button("Delete", action: onDelete)
        }
    }

    private func header(hovering: Bool) -> some View {
        HStack(spacing: 6) {
            SymbolBadge(symbol: "tray.full.fill", color: .orange, side: 18)
            Text("Saved Tray")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(1)
            Spacer(minLength: 2)
            if hovering {
                Hoverable { buttonHover in
                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(buttonHover ? Color.red : Color.secondary)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.primary.opacity(buttonHover ? 0.16 : 0.08)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressStyle())
                }
                .accessibilityLabel("Delete Saved Tray")
            } else {
                Text(ClipItem.age(of: tray.date))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: size.headerHeight)
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                Color.orange.opacity(0.12)
                Rectangle().fill(Design.trayGradient).frame(height: 2.5)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 5) {
            Image(systemName: "tray.full.fill")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Color.orange)
            Text("\(tray.items.count) \(tray.items.count == 1 ? "item" : "items")")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: onOpen) {
                Text("Open")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: size.footerHeight)
    }

    /// Up to four items in a 2×2 grid.
    private var mosaic: some View {
        GeometryReader { geo in
            let side = min((geo.size.width - 6) / 2, (geo.size.height - 6) / 2) - 3
            let shown = Array(tray.items.prefix(4))
            VStack(spacing: 6) {
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 6) {
                        ForEach(0..<2, id: \.self) { column in
                            let index = row * 2 + column
                            if index < shown.count {
                                TempTile(item: shown[index], side: side)
                            } else {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                    .frame(width: side, height: side)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
