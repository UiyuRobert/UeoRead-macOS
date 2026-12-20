import SwiftUI
import XCTest
@testable import ReaderKit

final class ReaderStyleTests: XCTestCase {
    func testHighlighterKeepsSavedColorsAndLetsTheEditorRestoreAnOlderMark() {
        let settings: Fields = ["highlightColors": .array([
            .object(["value": .string("#C0FFEE"), "label": .string("摘要")]),
            .object(["value": .string("#c0ffee")]), .object(["value": .string("invalid")]),
            .object(["value": .string("#164265")])
        ])]
        let palette = HighlightChoice.options(settings)
        XCTAssertEqual(palette.map(\.id), ["#c0ffee", "#164265"])
        XCTAssertEqual(palette.map(\.label), ["摘要", "#164265"])
        XCTAssertEqual(HighlightChoice.options(settings, including: "#c0ffee"), palette)
        XCTAssertEqual(HighlightChoice.options(settings, including: "#ab42d2").last?.id, "#ab42d2")
        XCTAssertEqual(HighlightChoice.options([:]), HighlightChoice.defaults)
        XCTAssertEqual(HighlightChoice.options(["highlightColors": .array([.object(["value": .string("###")])])]), HighlightChoice.defaults)
        XCTAssertEqual(ReaderPalette.foreground(on: "#164265"), .white)
    }

    func testMissingCoverUsesStableArtAndFallsBackToTheTitle() throws {
        var record: Fields = [
            "id": .string("1f0838ffbede49cc8f74bfb365b85315"),
            "type": .string("epub"), "title": .string("没有封面的图书"), "library": .string("books")
        ]
        let book = try XCTUnwrap(Publication(record))
        let day = Bookplate(document: book, dark: false)
        let night = Bookplate(document: book, dark: true)
        XCTAssertEqual(day.heading, book.title)
        XCTAssertEqual(day.motif, night.motif)
        XCTAssertNotEqual(day.ink, night.ink)
        record["metadata"] = .object(["venue": .string("阅读研究")])
        let updated = Bookplate(document: try XCTUnwrap(Publication(record)), dark: false)
        XCTAssertEqual(updated.heading, "阅读研究")
        XCTAssertEqual(updated.motif, day.motif)
        XCTAssertEqual(updated.paper, day.paper)
    }

    @MainActor
    func testFileEmblemsAndReadingControlsUseAvailableSymbols() {
        for name in ["doc.on.doc", "books.vertical", "square.stack", "highlighter", "sidebar.right",
                     "point.3.connected.trianglepath.dotted", "rectangle.3.group", "link"] {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }

    func testWindowMatchesReaderModesAndSystemOverrides() {
        let settings: Fields = ["appearance": .string("system"), "systemLightMode": .string("sepia"),
                                "systemDarkContrast": .string("high")]
        XCTAssertEqual(ReaderPalette(settings: settings, systemDark: false).mode, .sepia)
        XCTAssertEqual(ReaderPalette(settings: settings, systemDark: true).mode, .black)
        XCTAssertEqual(ReaderPalette(settings: ["appearance": .string("light")], systemDark: true).mode, .light)
        XCTAssertEqual(ReaderPalette(settings: ["appearance": .string("dark")], systemDark: false).mode, .dark)
        XCTAssertEqual(ReaderPalette(settings: ["appearance": .string("dark"), "pdfDarkContrast": .string("high")]).mode, .black)
    }

    func testThemePreviewsApplyTheSameModeAsTheDocumentIncludingLegacyPaper() {
        var settings: Fields = ["appearance": .string("light"), "mode": .string("sepia"), "systemLightMode": .string("sepia")]
        XCTAssertEqual(ReaderPalette(settings: settings).mode, .sepia)
        for choice in ReaderAppearance.allCases {
            settings.merge(choice.settings) { _, new in new }
            XCTAssertEqual(ReaderAppearance(settings), choice)
            if choice == .light { XCTAssertEqual(settings.text("mode"), "light") }
            if choice == .black { XCTAssertEqual(settings.text("pdfDarkContrast"), "high") }
            let mode = ReaderPalette(settings: settings).mode
            for accent in ReaderAccent.allCases {
                let hex = accent.hex(mode)
                settings["brandColors"] = .object([mode.rawValue: .string(hex)])
                let palette = ReaderPalette(settings: settings)
                XCTAssertEqual(palette.accent, Color(readerHex: hex))
                XCTAssertEqual(palette.onAccent, palette.isDark ? Color(readerHex: "#191816") : .white)
            }
        }
        XCTAssertEqual(settings.text("systemLightMode"), "sepia")
    }

    func testReadableSavedAccentsAreKeptAndUnreadableAccentsUseTheDefault() {
        let saved: Fields = ["brandColors": .object(["light": .string("#27604A"), "dark": .string("#FAAF7F")])]
        XCTAssertEqual(ReaderPalette(settings: saved).accent, Color(readerHex: "#27604A"))
        XCTAssertEqual(ReaderPalette(settings: saved, systemDark: true).accent, Color(readerHex: "#FAAF7F"))
        let washed: Fields = ["brandColors": .object(["light": .string("#FFFFFE"), "dark": .string("#111111")])]
        XCTAssertEqual(ReaderPalette(settings: washed).accent, ReaderPalette().accent)
        XCTAssertEqual(ReaderPalette(settings: washed, systemDark: true).accent, ReaderPalette(systemDark: true).accent)
        let contrast = ReaderPalette(highContrast: true)
        XCTAssertEqual(contrast.muted, contrast.secondary)
        XCTAssertNotEqual(contrast.line, ReaderPalette().line)
    }

    @MainActor
    func testSidebarTextContrastOnNormalAndSelectedRows() throws {
        func luminance(_ color: Color, over base: Color? = nil) throws -> Double {
            let foreground = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
            let background = try XCTUnwrap(NSColor(base ?? color).usingColorSpace(.sRGB))
            let opacity = foreground.alphaComponent
            func channel(_ key: KeyPath<NSColor, CGFloat>) -> Double {
                let v = foreground[keyPath: key] * opacity + background[keyPath: key] * (1 - opacity)
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(\.redComponent) + 0.7152 * channel(\.greenComponent) + 0.0722 * channel(\.blueComponent)
        }
        func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        for theme in ReaderAppearance.allCases where theme != .system {
            let mode = ReaderPalette.mode(settings: theme.settings, systemDark: false)
            for swatch in ReaderAccent.allCases {
                var settings = theme.settings
                settings["brandColors"] = .object([mode.rawValue: .string(swatch.hex(mode))])
                for high in [false, true] {
                    let p = ReaderPalette(settings: settings, highContrast: high)
                    XCTAssertGreaterThanOrEqual(try ratio(luminance(p.muted), luminance(p.rail)), 4.5)
                    XCTAssertGreaterThanOrEqual(try ratio(luminance(p.onAccent), luminance(p.accent)), 4.5)
                    XCTAssertGreaterThanOrEqual(try ratio(luminance(p.selectionInk), luminance(p.selection, over: p.rail)), 4.5,
                                                "\(theme) \(swatch) highContrast=\(high)")
                }
            }
        }
    }
}
