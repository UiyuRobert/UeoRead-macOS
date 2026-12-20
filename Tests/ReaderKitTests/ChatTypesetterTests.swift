import AppKit
import XCTest
@testable import ReaderKit

final class ChatTypesetterTests: XCTestCase {
    static func engine() throws -> ChatTypesetter {
        let runtime = ProcessInfo.processInfo.environment["UEOREAD_TEST_RESOURCES"].map {
            URL(fileURLWithPath: $0).appendingPathComponent("markdown")
        }
        let local = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/markdown")
        guard let directory = [runtime, local].compactMap({ $0 }).first(where: {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("native-markdown.js").path)
        }) else { throw XCTSkip("Build the packaged Markdown resources first.") }
        return ChatTypesetter(directory: directory)
    }

    func testFormulaDelimitersHeadingsAndSourcesInSavedAndLiveText() async throws {
        let renderer = try Self.engine()
        let tex = #"\Delta_i = \log p(a_i \mid s_i) - \log q_{\theta}(a_i \mid s_i)."#
        let input = """
        ### 逐词比较

        前缀 \\(s_i\\) 与动作 \\(a_i\\) 的关系如下。
        \\[
        \(tex)
        \\]
        **比较** [S337] 和 [S12]。
        """
        for streaming in [true, false] {
            let page = try await renderer.typeset(ChatText(value: input, sources: ["S337"], streaming: streaming))
            XCTAssertEqual(page.blocks.map(\.type), [.heading, .paragraph, .math, .paragraph])
            XCTAssertEqual(page.blocks.first?.level, 3)
            XCTAssertEqual(page.blocks.last?.runs?.compactMap(\.source), ["S337"])
            XCTAssertEqual(page.drawings.count, 3)
            XCTAssertNotNil(page.drawings[.init("s_i", .inline)])
            let drawing = try XCTUnwrap(page.drawings[.init(tex, .display)])
            XCTAssertGreaterThan(drawing.width, 8)
            XCTAssertLessThan(drawing.width, 30)
            XCTAssertTrue(drawing.svg.contains("<path"))
            XCTAssertTrue(drawing.display)
            XCTAssertFalse(drawing.svg.contains("<script"))
        }
    }

    @MainActor
    func testNativeVectorOutputIsReadableByAppKit() async throws {
        let engine = try Self.engine()
        let page = try await engine.typeset(ChatText(value: #"\(s_i\) 和 $\mathbb{E}[X]$ 以及 $\frac{1}{2}$"#))
        XCTAssertEqual(page.drawings.count, 3)
        for drawing in page.drawings.values {
            let image = try XCTUnwrap(NSImage(data: Data(drawing.svg.utf8)))
            XCTAssertGreaterThan(image.size.width, 0)
            XCTAssertGreaterThan(image.size.height, 0)
            XCTAssertLessThan(image.size.width, 200)
        }
        let plain = ChatTypesetter(directory: nil)
        do {
            _ = try await plain.typeset(ChatText(value: "a"))
            XCTFail("Missing parser should report an error for text fallback")
        } catch ChatTypesetter.Failure.resource {}
    }

    func testMathInTableCodeAndMalformedFormulaDoNotInterfere() async throws {
        let renderer = try Self.engine()
        let raw = ##"""
        | 名称 | 取值 |
        | --- | --- |
        | 期望 | $\mathbb{E}[X]$ |

        > **保留** $x_1$

        1. 有误 $\frac{a$，正常 $x^2$

        ~~~latex
        \[x^2\]
        ~~~
        """##
        let page = try await renderer.typeset(ChatText(value: raw))
        XCTAssertEqual(page.blocks.map(\.type), [.table, .paragraph, .paragraph, .code])
        XCTAssertEqual(page.blocks.first?.rows?.count, 2)
        XCTAssertEqual(page.blocks.dropFirst().first?.quoted, true)
        XCTAssertEqual(page.blocks.dropFirst(2).first?.marker, "1.")
        XCTAssertEqual(page.blocks.last?.value, #"\[x^2\]"#)
        XCTAssertNotNil(page.drawings[.init("x^2", .inline)])
        XCTAssertNil(page.drawings[.init(#"\frac{a"#, .inline)])
        let glyph = try XCTUnwrap(page.drawings[.init(#"\mathbb{E}[X]"#, .inline)])
        XCTAssertTrue(glyph.svg.contains("data-c=\"1D53C\""), "Expected bundled double-struck glyph")
    }

    func testOfflineCodeHighlightingUsesOriginalUTF16RangesInBothThemes() async throws {
        let engine = try Self.engine()
        let source = "# 示例 😀\ndef foo(x):\n    return x + 1"
        let spans = try await engine.highlight(ChatCode(value: source, language: "python"))
        let keyword = try XCTUnwrap(spans.first(where: {
            (source as NSString).substring(with: NSRange(location: $0.start, length: $0.length)) == "return"
        }))
        XCTAssertNotEqual(keyword.day, keyword.night)
        let plain = try await engine.highlight(ChatCode(value: "anything", language: "not-a-language"))
        XCTAssertTrue(plain.isEmpty)
        let long = try await engine.highlight(ChatCode(value: String(repeating: "x", count: 24_001), language: "js"))
        XCTAssertTrue(long.isEmpty)
    }

    func testIsolatedScriptsOnlyAndNoPersistentUserCode() async throws {
        let renderer = try Self.engine()
        let untrusted = """
        <script>globalThis.stolen = 1</script>

        [link](javascript:alert) ![alt](https://example.org/pixel.png) [x](#neoread-evidence?source=S9)
        """
        let page = try await renderer.typeset(ChatText(value: untrusted, sources: ["S9"]))
        let runs = page.blocks.flatMap { $0.runs ?? [] }
        XCTAssertTrue(runs.allSatisfy { $0.href == nil && $0.source == nil })
        XCTAssertFalse(runs.map(\.text).joined().contains("example.org"))
        await renderer.releaseResources()
        let after = try await renderer.typeset(ChatText(value: "标题\n===="))
        XCTAssertEqual(after.blocks.first?.type, .heading)
    }
}
