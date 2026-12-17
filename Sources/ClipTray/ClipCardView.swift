import AppKit
import SwiftUI

/// One clipboard item in the grid: source app and age on top, the content, its type and size below.
/// The card under the pointer (or reached with the arrow keys) is `focused` and shows its actions; a card the user marked
/// shows its place in the marking order in an accent-colored circle and rim.
struct ClipCard: View {
    @ObservedObject var item: ClipItem
    let size: TileSize
    /// Names the source app in the header; off under an app's own heading, where the type goes there instead.
    var showsSource = true
    let focused: Bool
    /// Some card is marked: every card shows its selection circle, and the unmarked ones recede.
    let selecting: Bool
    /// Position in the marking order, if marked.
    let markNumber: Int?
    let onToggleMark: () -> Void
    let onDelete: () -> Void
    let onCopy: () -> Void
    let onFavorite: () -> Void

    private var marked: Bool { markNumber != nil }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ClipPreview(item: item, size: size)
                .frame(width: size.previewWidth, height: size.previewHeight)
                .background(RoundedRectangle(cornerRadius: Design.previewRadius, style: .continuous).fill(previewFill))
                .clipShape(RoundedRectangle(cornerRadius: Design.previewRadius, style: .continuous))
            footer
        }
        .frame(width: size.cardWidth, height: size.cardHeight, alignment: .top)
        .background(background)
        .clipShape(shape)
        .overlay(shape.strokeBorder(rimColor, lineWidth: marked ? 2.5 : (focused ? 1.5 : 0.5)))
        .opacity(selecting && !marked && !focused ? 0.55 : 1)
        .shadow(color: .black.opacity(focused ? 0.28 : 0.10), radius: focused ? 7 : 2, y: focused ? 3 : 1)
        .animation(.easeOut(duration: 0.12), value: focused)
        .animation(.easeOut(duration: 0.15), value: marked)
        .animation(.easeOut(duration: 0.15), value: selecting)
        .contentShape(Rectangle())
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            if focused {
                markCircle
                Spacer(minLength: 0)
                actionButton("doc.on.doc", label: "Copy to Clipboard", action: onCopy)
                actionButton(item.isFavorite ? "star.fill" : "star", label: item.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                             tint: item.isFavorite ? .yellow : nil, action: onFavorite)
                actionButton("trash", label: "Delete", hoverTint: .red, action: onDelete)
            } else {
                if selecting {
                    markCircle
                } else {
                    sourceIcon
                }
                Text(showsSource ? (item.sourceName ?? item.kind.label) : item.kind.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 2)
                if item.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Color.yellow)
                }
                Text(item.age)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: size.headerHeight)
        .background(alignment: .top) {
            // The type's color: a thin bar on the card's top edge over a faint wash.
            ZStack(alignment: .top) {
                (marked ? Color.accentColor : item.kind.color).opacity(marked ? 0.22 : 0.12)
                Rectangle().fill(marked ? Color.accentColor : item.kind.color).frame(height: 2.5)
            }
        }
    }

    @ViewBuilder private var sourceIcon: some View {
        if let icon = item.sourceIcon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 18, height: 18)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
        } else {
            KindBadge(kind: item.kind, side: 18)
        }
    }

    /// Circle that marks the card: empty while it is not, then its number in the marking order.
    private var markCircle: some View {
        Hoverable { hovering in
            Button(action: onToggleMark) {
                ZStack {
                    Circle().fill(marked ? Color.accentColor : Color.primary.opacity(hovering ? 0.18 : 0.07))
                    Circle().strokeBorder(marked ? Color.white.opacity(0.9) : Color.primary.opacity(hovering ? 0.6 : 0.35), lineWidth: 1.3)
                    if let markNumber {
                        Text("\(markNumber)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    } else if hovering {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .heavy))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 20, height: 20)
                .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
        }
        .accessibilityLabel(marked ? "Deselect" : "Select")
    }

    private func actionButton(_ symbol: String, label: String, tint: Color? = nil, hoverTint: Color? = nil,
                              action: @escaping () -> Void) -> some View {
        Hoverable { hovering in
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(hovering ? (hoverTint ?? tint ?? Color.primary) : (tint ?? Color.secondary))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(hovering ? 0.16 : 0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
        }
        .accessibilityLabel(label)
    }

    // MARK: - Footer and surfaces

    private var footer: some View {
        HStack(spacing: 5) {
            Image(systemName: item.kind.symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(item.kind.color)
            Text(item.summary)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: size.footerHeight)
    }

    private var rimColor: Color {
        marked ? Color.accentColor : (focused ? Color.accentColor.opacity(0.6) : Design.hairline)
    }

    private var previewFill: Color {
        item.kind == .image ? Color.primary.opacity(0.06) : Color(nsColor: .textBackgroundColor).opacity(0.75)
    }

    private var background: some View {
        let tint = marked ? Color.accentColor : item.kind.color
        return shape
            .fill(Color.primary.opacity(focused ? 0.09 : 0.06))
            .overlay(shape.fill(LinearGradient(colors: [tint.opacity(marked ? 0.20 : 0.08), tint.opacity(marked ? 0.10 : 0.01)],
                                               startPoint: .top, endPoint: .bottom)))
    }
}

/// What the item holds, drawn to suit its type: text as it reads, a link by its host, an image whole, files by their icon.
struct ClipPreview: View {
    @ObservedObject var item: ClipItem
    let size: TileSize

    var body: some View {
        switch item.kind {
        case .image: image
        case .files: files
        case .url: link
        case .text: text
        case .other:
            Image(systemName: "questionmark.square.dashed")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var image: some View {
        if let thumbnail = item.thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(4)
        } else {
            Image(systemName: "photo").font(.system(size: 28)).foregroundStyle(.secondary)
        }
    }

    private var files: some View {
        VStack(spacing: 4) {
            if let thumbnail = item.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: size.previewHeight - 38)
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            }
            Text(item.title)
                .font(.system(size: max(10, size.textSize - 1), weight: .medium))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The host in bold, then the rest of the address.
    private var link: some View {
        let url = item.url
        let host = (url?.host ?? item.text ?? "").replacingOccurrences(of: "www.", with: "", options: .anchored)
        var rest = url?.path ?? ""
        if rest == "/" { rest = "" }
        if let query = url?.query { rest += "?" + query }
        return VStack(alignment: .leading, spacing: 5) {
            Image(systemName: "link")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(ClipItem.Kind.url.color))
            Text(host)
                .font(.system(size: size.textSize, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .truncationMode(.middle)
            if !rest.isEmpty {
                Text(rest)
                    .font(.system(size: max(10, size.textSize - 1.5)))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(9)
    }

    @ViewBuilder private var text: some View {
        let shown = String((item.text ?? "").prefix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
        if shown.count <= 28, !shown.contains("\n") {
            // A word or an ID: large, so it reads at a glance.
            Text(shown)
                .font(.system(size: size.textSize * 1.35, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.6)
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text(shown)
                .font(.system(size: size.textSize, design: Self.looksLikeCode(shown) ? .monospaced : .default))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(8)
                // Fades where the text is cut off.
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.78),
                                             .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        }
    }

    /// Several lines with braces, semicolons, arrows or indentation.
    private static func looksLikeCode(_ text: String) -> Bool {
        guard text.contains("\n") else { return false }
        let markers = ["{", "}", ";", "=>", "->", "();", "    "]
        return markers.filter { text.contains($0) }.count >= 2
    }
}
