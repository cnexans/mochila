import LecturasCore
import SwiftUI

/// The app logo (the icon «C», 26 pt, corner radius 7) — header of the library.
struct LogoView: View {
    var size: CGFloat = 26
    var body: some View {
        Image("Logo")
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 7 / 26, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A filter chip (32 pt, rounded): selected chips use accent soft with an accent border (mockup Main).
struct Chip: View {
    var title: String
    var count: Int?
    var selected: Bool
    var dark = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(AppFont.ui(13, .medium))
                if let count {
                    Text(Format.number(count)).font(AppFont.ui(13, .regular)).foregroundStyle(selected ? Theme.accentText : Theme.text2)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .foregroundStyle(dark ? Theme.bar : (selected ? Theme.accentText : Theme.text))
            .background(Capsule().fill(dark ? Theme.text : (selected ? Theme.accentSoft : Theme.bar)))
            .overlay(Capsule().strokeBorder(dark ? Color.clear : (selected ? Theme.accent : Theme.chipBorder), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count.map { "\(title), \($0) libros" } ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Small pill on dark backgrounds (Focus chips under the title).
struct DarkPill: View {
    var text: String
    var body: some View {
        Text(text)
            .font(AppFont.ui(12, .medium))
            .foregroundStyle(Color.white.opacity(0.92))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .frame(minHeight: 22)
            .background(Capsule().fill(Color.white.opacity(0.16)))
    }
}

/// Accent filled button («+ Cargar», «Guardar y siguiente»).
struct AccentButtonStyle: ButtonStyle {
    var height: CGFloat = 38
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AppFont.ui(14, .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 16)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent.opacity(configuration.isPressed ? 0.85 : 1)))
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// Bordered secondary button («Abrir en Libreta», «Solo esta hoja»).
struct BorderedButtonStyle: ButtonStyle {
    var height: CGFloat = 38
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AppFont.ui(14, .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.bar.opacity(configuration.isPressed ? 0.7 : 1)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.chipBorder))
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// Square icon button of the bars (40 pt; `active` uses accent soft, mockup Reader).
struct IconButton: View {
    var systemName: String
    var label: String
    var active = false
    var size: CGFloat = 40
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .medium))
                .frame(width: size, height: size)
                .foregroundStyle(active ? Theme.accent : Theme.text)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(active ? Theme.accentSoft : Color.clear))
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Segmented control in the mockups' style (Focus / Cuadrícula, Del libro / Generada, Panel / Calco).
struct Segmented<T: Hashable>: View {
    var options: [(T, String)]
    @Binding var selection: T
    var disabled: Set<T> = []
    var ids: [T: String] = [:]
    /// The group's accessibility label («Vista»); each option keeps its own title.
    var label: String? = nil

    var body: some View {
        group
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label ?? "")
    }

    private var group: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, title in
                let on = selection == value
                Button { if !disabled.contains(value) { selection = value } } label: {
                    Text(title)
                        .font(AppFont.ui(13, on ? .semibold : .medium))
                        .foregroundStyle(disabled.contains(value) ? Theme.text2.opacity(0.5) : (on ? Theme.text : Theme.text2))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Theme.paper : Color.clear)
                            .shadow(color: .black.opacity(on ? 0.12 : 0), radius: 1, y: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityIdentifier(ids[value] ?? "")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.chip))
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// A section caption («SEGUIR LEYENDO», «HOJA ACTUAL»).
struct SectionCaption: View {
    var text: String
    var trailing: String?
    var body: some View {
        HStack(spacing: 8) {
            Text(text.uppercased()).font(AppFont.ui(12, .semibold)).kerning(0.6).foregroundStyle(Theme.text2)
            if let trailing { Text(trailing).font(AppFont.ui(12)).foregroundStyle(Theme.text2) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The undo banner («Libro eliminado · Deshacer»).
struct BannerView: View {
    var text: String
    var actionTitle: String?
    var action: () -> Void
    var dismiss: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text(text).font(AppFont.ui(13, .medium)).foregroundStyle(Color.white)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .font(AppFont.ui(13, .semibold))
                    .foregroundStyle(Color(hex: 0xA9C1F2))
                    .accessibilityIdentifier(AXID.bannerUndo)
            }
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                .buttonStyle(.plain)
                .foregroundStyle(Color.white.opacity(0.7))
                .accessibilityLabel("Cerrar aviso")
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(Capsule().fill(Color(hex: 0x2A2927)))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.banner)
    }
}

/// Text with search matches marked (UTF-16 ranges, yellow at 60 %).
struct MarkedText: View {
    var text: String
    var matches: [[Int]]
    var font: Font
    var color: Color = Theme.text

    var body: some View {
        Text(attributed).font(font).foregroundStyle(color)
    }

    var attributed: AttributedString {
        var a = AttributedString(text)
        let ns = text as NSString
        for m in matches where m.count == 2 {
            let r = NSRange(location: max(0, m[0]), length: max(0, min(m[1], ns.length) - m[0]))
            guard r.length > 0, let sr = Range(r, in: text), let ar = Range(sr, in: a) else { continue }
            a[ar].backgroundColor = Theme.mark
        }
        return a
    }
}

/// A book cover from the cache (book image or generated), with the mockups' shadow.
struct CoverView: View {
    let book: Book
    let location: LecturasLocation
    var width: CGFloat
    var shadow = true
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?

    var body: some View {
        let h = width * CoverRenderer.aspect
        let px = Int(width * max(scale, 1))
        ZStack {
            if let img = image ?? CoverCache.shared.cached(book, pixelWidth: px) {
                Image(decorative: img, scale: CGFloat(img.width) / width)
                    .resizable()
                    .interpolation(.high)
            } else {
                let c = CoverRenderer.corners(width: width)
                UnevenRoundedRectangle(topLeadingRadius: c.left, bottomLeadingRadius: c.left, bottomTrailingRadius: c.right,
                                       topTrailingRadius: c.right, style: .continuous)
                    .fill(Color(hexString: book.coverColor) ?? Theme.chip)
            }
        }
        .frame(width: width, height: h)
        .shadow(color: .black.opacity(shadow ? 0.28 : 0), radius: shadow ? width * 0.06 : 0, y: shadow ? width * 0.05 : 0)
        .task(id: CoverCache.key(book, px: CoverCache.bucket(px))) {
            if let c = CoverCache.shared.cached(book, pixelWidth: px) { image = c; return }
            CoverCache.shared.load(book, location: location, pixelWidth: px) { image = $0 }
        }
        .accessibilityLabel(book.title)
    }
}

extension View {
    /// Applies `transform` when `condition` holds.
    @ViewBuilder func `if`<V: View>(_ condition: Bool, _ transform: (Self) -> V) -> some View {
        if condition { transform(self) } else { self }
    }
}
