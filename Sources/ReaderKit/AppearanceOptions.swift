import SwiftUI

@MainActor
struct AppearanceOptions: View {
    let model: LibraryModel
    @Environment(\.readerPalette) private var colors
    @State private var original: Fields

    init(model: LibraryModel) {
        self.model = model
        _original = State(initialValue: model.settings.fields("brandColors"))
    }

    var body: some View {
        let appearance = ReaderAppearance(model.settings)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ForEach(ReaderAppearance.allCases, id: \.self) { choice in
                    let active = appearance == choice
                    Button {
                        if !active { model.updateSettings(choice.settings) }
                    } label: {
                        VStack(spacing: 7) {
                            ThemeThumbnail(choice: choice, settings: model.settings)
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(colors.line, lineWidth: 0.75))
                                .padding(3)
                                .overlay(RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(active ? colors.accent : .clear, lineWidth: 2))
                            Text(choice.rawValue).font(.system(size: 12, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? colors.accent : colors.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(choice.rawValue)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            HStack(spacing: 8) {
                let current = colors.mode
                Text("强调色")
                Text(modeName).font(.callout).foregroundStyle(colors.muted)
                Spacer()
                let saved = original.text(current.rawValue)
                if ReaderPalette.accessibleAccent(saved, dark: colors.isDark),
                   !ReaderAccent.allCases.contains(where: { $0.hex(current) == saved.uppercased() }) {
                    swatch("原有自定义颜色", hex: saved)
                }
                ForEach(ReaderAccent.allCases, id: \.self) { accent in
                    swatch(accent.rawValue, hex: accent.hex(current), reset: accent == .clay)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func swatch(_ name: String, hex: String, reset: Bool = false) -> some View {
        ReaderSwatch(name: name, hex: hex, selected: Color(readerHex: hex) == colors.accent) {
            var saved = model.settings.fields("brandColors")
            saved[colors.mode.rawValue] = reset ? nil : .string(hex)
            model.setSetting("brandColors", .object(saved))
        }.help(reset ? "恢复\(modeName)默认色" : name)
    }

    private var modeName: String {
        switch colors.mode {
        case .light: ReaderAppearance.light.rawValue
        case .sepia: ReaderAppearance.sepia.rawValue
        case .dark: ReaderAppearance.graphite.rawValue
        case .black: ReaderAppearance.black.rawValue
        }
    }
}

/// The miniature window uses the saved accent and system light/dark preferences.
private struct ThemeThumbnail: View {
    let choice: ReaderAppearance
    let settings: Fields

    var body: some View {
        let preview = settings.merging(choice.settings) { _, value in value }
        Canvas { context, size in
            let w = size.width, h = size.height
            func paint(_ palette: ReaderPalette, rightHalf: Bool = false) {
                var layer = context
                if rightHalf { layer.clip(to: Path(CGRect(x: w / 2, y: 0, width: w / 2, height: h))) }
                func fill(_ color: Color, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat = 0) {
                    let rect = CGRect(x: x * w, y: y * h, width: width * w, height: height * h)
                    layer.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
                }
                fill(palette.canvas, 0, 0, 1, 1)
                fill(palette.rail, 0, 0, 0.3, 1)
                fill(palette.line, 0.3, 0, 0.012, 1)
                for i in 0..<3 {
                    fill(palette.muted.opacity(0.55), 0.047 + CGFloat(i) * 0.065, 0.1, 0.033, 0.05, 2)
                }
                fill(palette.accent, 0.042, 0.26, 0.213, 0.117, 2)
                fill(palette.ink.opacity(0.19), 0.06, 0.48, 0.15, 0.05, 2)
                fill(palette.ink.opacity(0.19), 0.06, 0.64, 0.18, 0.05, 2)
                fill(palette.ink.opacity(0.76), 0.39, 0.14, 0.24, 0.075, 2)
                for row in 0..<3 {
                    let y = 0.33 + CGFloat(row) * 0.21
                    fill(palette.accent.opacity(0.45), 0.39, y, 0.08, 0.139, 1.5)
                    fill(palette.ink.opacity(0.34), 0.51, y + 0.01, row == 1 ? 0.3 : 0.39, 0.05, 1.5)
                    fill(palette.ink.opacity(0.16), 0.51, y + 0.092, 0.23, 0.037, 1.5)
                }
            }
            paint(ReaderPalette(settings: preview))
            if choice == .system { paint(ReaderPalette(settings: preview, systemDark: true), rightHalf: true) }
        }
        .frame(height: 56)
        .accessibilityHidden(true)
    }
}
