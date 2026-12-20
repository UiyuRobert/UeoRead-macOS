import SwiftUI

enum ReaderAppearance: String, CaseIterable {
    case system = "跟随系统", light = "浅色", sepia = "纸张", graphite = "石墨", black = "纯黑"

    init(_ settings: Fields) {
        switch settings.text("appearance", "system") {
        case "dark": self = settings.text("pdfDarkContrast") == "high" ? .black : .graphite
        case "sepia": self = .sepia
        // Older releases used the light appearance with a paper document mode.
        case "light": self = settings.text("mode") == "sepia" ? .sepia : .light
        default: self = .system
        }
    }

    var settings: Fields {
        switch self {
        case .system: return ["appearance": .string("system")]
        case .light, .sepia:
            let name: Value = .string(self == .light ? "light" : "sepia")
            return ["appearance": name, "mode": name]
        case .graphite, .black:
            return ["appearance": .string("dark"), "mode": .string("dark"),
                    "pdfDarkContrast": .string(self == .black ? "high" : "soft")]
        }
    }
}

enum ReaderAccent: String, CaseIterable {
    case clay = "陶土", pine = "松绿", blue = "靛蓝", violet = "紫藤", rose = "玫瑰", ink = "墨色"

    func hex(_ mode: ReaderPalette.Mode) -> String {
        let dark = mode == .dark || mode == .black
        switch self {
        case .clay: return dark ? "#F3A17B" : mode == .sepia ? "#A04A27" : "#AF502C"
        case .pine: return dark ? "#85C9AE" : "#276A57"
        case .blue: return dark ? "#92BDF2" : "#395E9C"
        case .violet: return dark ? "#C6A6EA" : "#74509B"
        case .rose: return dark ? "#F69FB4" : "#A04260"
        case .ink: return dark ? "#D6D3D0" : "#414345"
        }
    }
}

/// The window, native controls and document share the four saved appearance keys.
struct ReaderPalette: Equatable {
    enum Mode: String { case light, sepia, dark, black }

    let mode: Mode
    let canvas: Color
    let rail: Color
    let chrome: Color
    let raised: Color
    let ink: Color
    let secondary: Color
    let muted: Color
    let line: Color
    let accent: Color
    let selectionInk: Color
    let onAccent: Color
    let positive: Color
    let gold: Color
    let highContrast: Bool

    var isDark: Bool { mode == .dark || mode == .black }
    var selection: Color { accent.opacity(highContrast ? 0.21 : isDark ? 0.16 : 0.105) }
    var hover: Color { ink.opacity(isDark ? 0.085 : 0.05) }
    var well: Color { ink.opacity(isDark ? 0.08 : 0.046) }

    static func mode(settings: Fields, systemDark: Bool) -> Mode {
        switch ReaderAppearance(settings) {
        case .graphite: return .dark
        case .black: return .black
        case .light: return .light
        case .sepia: return .sepia
        case .system:
            if systemDark { return settings.text("systemDarkContrast") == "high" ? .black : .dark }
            return settings.text("systemLightMode") == "sepia" ? .sepia : .light
        }
    }

    init(settings: Fields = [:], systemDark: Bool = false, highContrast: Bool = false) {
        let mode = Self.mode(settings: settings, systemDark: systemDark)
        self.mode = mode
        self.highContrast = highContrast
        let dark = mode == .dark || mode == .black
        func color(_ light: String, _ paper: String, _ graphite: String, _ black: String) -> Color {
            switch mode {
            case .light: return Color(readerHex: light)
            case .sepia: return Color(readerHex: paper)
            case .dark: return Color(readerHex: graphite)
            case .black: return Color(readerHex: black)
            }
        }
        canvas = color("#FDFDFC", "#FAF7EF", "#242322", "#141414")
        rail = color("#F4F3EF", "#F0EADE", "#1E1D1C", "#0E0E0E")
        chrome = color("#F7F6F3", "#F5EFE4", "#201F1E", "#101010")
        raised = color("#FFFFFF", "#FFFDF7", "#343230", "#242424")
        ink = color("#272623", "#393329", "#F1EDE8", "#F3F3F3")
        secondary = color("#5D5953", "#615746", "#C2BBB3", "#C5C5C5")
        muted = highContrast ? secondary : color("#6F6B65", "#706551", "#AAA39B", "#ACACAC")
        line = ink.opacity(highContrast ? 0.27 : dark ? 0.13 : 0.11)
        positive = color("#34715C", "#476A4C", "#91CAAC", "#8BCEAF")
        gold = color("#B57517", "#A16014", "#F0B85B", "#F0B85B")
        let saved = settings.fields("brandColors").text(mode.rawValue)
        let defaultAccent = ReaderAccent.clay.hex(mode)
        let chosen = Self.accessibleAccent(saved, dark: dark) ? saved : defaultAccent
        accent = Color(readerHex: chosen)
        // The selected row has an accent wash. Lift text toward white in dark
        // appearances and deepen it on light backgrounds without changing the stored swatch.
        let strength = highContrast ? 0.34 : 0.16
        selectionInk = Color(readerHex: chosen, shift: dark ? strength : -strength)
        onAccent = Self.foreground(on: chosen)
    }

    static func foreground(on hex: String) -> Color {
        luminance(hex) > 0.18 ? Color(readerHex: "#191816") : .white
    }

    private static func luminance(_ hex: String) -> Double {
        let rgb = UInt32(hex.dropFirst(), radix: 16) ?? 0
        func channel(_ bits: Int) -> Double {
            let v = Double((rgb >> bits) & 255) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    static func accessibleAccent(_ value: String, dark: Bool) -> Bool {
        guard value.hasPrefix("#"), value.utf8.count == 7, value.dropFirst().allSatisfy(\.isHexDigit) else { return false }
        let y = luminance(value)
        return dark ? y >= 0.36 : y <= 0.16
    }
}

private struct ReaderPaletteKey: EnvironmentKey {
    static let defaultValue = ReaderPalette()
}

extension EnvironmentValues {
    var readerPalette: ReaderPalette {
        get { self[ReaderPaletteKey.self] }
        set { self[ReaderPaletteKey.self] = newValue }
    }
}

extension Color {
    init(readerHex hex: String, shift: Double = 0) {
        let raw = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let rgb = UInt32(raw, radix: 16) ?? 0xfacc15
        func channel(_ bits: Int) -> Double {
            Double((rgb >> bits) & 255) / 255 * (1 - abs(shift)) + max(0, shift)
        }
        self.init(.sRGB, red: channel(16), green: channel(8), blue: channel(0), opacity: 1)
    }
}

struct ToolButton: View {
    let icon: String
    let label: String
    private let active: Bool
    private let action: () -> Void
    @Environment(\.readerPalette) private var colors
    @State private var hovered = false

    init(_ icon: String, _ label: String, active: Bool = false, action: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.active = active
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? colors.selectionInk : hovered ? colors.ink : colors.secondary)
                .frame(width: 30, height: 29)
                .background(active ? colors.selection : hovered ? colors.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(label)
        .onHover { hovered = $0 }
    }
}

struct SidebarEdge: View {
    @Environment(\.readerPalette) private var colors
    let leading: Bool

    var body: some View {
        LinearGradient(colors: [.black.opacity(colors.isDark ? 0.15 : 0.04), .clear],
                       startPoint: leading ? .leading : .trailing, endPoint: leading ? .trailing : .leading)
            .frame(width: 6).allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct ReaderActionStyle: ButtonStyle {
    @Environment(\.readerPalette) private var colors
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(colors.onAccent)
            .padding(.horizontal, 13).frame(height: 32)
            .background(colors.accent, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).fill(.black.opacity(configuration.isPressed ? 0.13 : 0)))
            .opacity(enabled ? 1 : 0.5)
            .contentShape(Rectangle())
    }
}
