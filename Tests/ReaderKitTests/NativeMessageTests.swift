import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import ReaderKit

final class NativeMessageTests: XCTestCase {
    @MainActor
    func testReflowFollowsTheAnswerUntilTheReaderScrollsBack() {
        let scroll = AnswerScroll()
        XCTAssertFalse(scroll.track(.init(height: 200, viewport: 400, offset: 0)))
        XCTAssertTrue(scroll.track(.init(height: 520, viewport: 400, offset: 0)))
        XCTAssertFalse(scroll.track(.init(height: 520, viewport: 400, offset: 120)))
        XCTAssertFalse(scroll.track(.init(height: 520, viewport: 400, offset: 80)))
        XCTAssertFalse(scroll.following)
        XCTAssertFalse(scroll.track(.init(height: 600, viewport: 400, offset: 80)))
        XCTAssertFalse(scroll.track(.init(height: 600, viewport: 400, offset: 190)))
        XCTAssertTrue(scroll.following)
        XCTAssertTrue(scroll.track(.init(height: 610, viewport: 400, offset: 190)))
        scroll.resume()
        XCTAssertTrue(scroll.track(.init(height: 900, viewport: 400, offset: 0)))
    }

    @MainActor
    func testReplacingAStreamCancelsOldLayoutAndKeepsTheLatestAnswer() async throws {
        _ = NSApplication.shared
        let engine = try ChatTypesetterTests.engine()
        let state = MessagePresentation()
        func stream(_ value: String) {
            state.update(ChatText(value: value, streaming: true), using: engine, api: nil)
        }
        stream("### 正在生成")
        for i in 0..<20 { stream("### 正在生成" + String(repeating: "字", count: i)) }
        stream("### 新回答\n\n\\(a+b=c\\)")
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while state.layout?.equations.count != 1 && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let draft = try XCTUnwrap(state.layout)
        XCTAssertEqual(draft.blocks.first?.runs?.first?.text, "新回答")
        XCTAssertGreaterThan(try XCTUnwrap(draft.equations[.init("a+b=c", .inline)]).drawing.width, 3)
        stream("### 新回答\n\n\\(a+b=c\\) 预览")
        state.update(ChatText(value: "### 已保存\n\n$z^2$ [S1]", sources: ["S1"]), using: engine, api: nil)
        while state.layout?.blocks.first?.runs?.first?.text != "已保存" && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(state.layout?.blocks.first?.runs?.first?.text, "已保存")
        XCTAssertEqual(state.layout?.blocks.last?.runs?.last?.source, "S1")
        XCTAssertNotNil(state.layout?.equations[.init("z^2", .inline)])
        XCTAssertNil(state.layout?.equations[.init("a+b=c", .inline)])
        state.cancel()
    }

    @MainActor
    func testTableColumnsAccommodateAnUnbreakableMathAttachment() async throws {
        _ = NSApplication.shared
        let engine = try ChatTypesetterTests.engine()
        let tex = #"\mathbb{E}_{x\sim p}\left[\log p(x)-\log q_{\theta}(x)\right]"#
        let page = try await engine.typeset(ChatText(value: "|名称|公式|备注|\n|---|---|---|\n|期望|$\(tex)$|示例|"))
        let layout = MessageLayout(page)
        let rows = try XCTUnwrap(layout.blocks.first?.rows)
        let equation = try XCTUnwrap(layout.equations[.init(tex, .inline)])
        let widths = layout.columnWidths(rows, available: 232, size: 16)
        XCTAssertEqual(widths.count, 3)
        XCTAssertGreaterThan(widths[1], widths[0])
        XCTAssertGreaterThanOrEqual(widths[1] - 20, equation.size(16 * 1.08).width)
        XCTAssertEqual(widths[0], widths[2])
    }

    @MainActor
    func testNarrowConversationUsesNativeViewsAndScrollableOverflow() async throws {
        _ = NSApplication.shared
        let engine = try ChatTypesetterTests.engine()
        let source = ChatText(value: """
            ### 实验结果

            \\(x_1+x_2\\) 和 \\(y_1\\)。
            \\[
            \\sum_{i=1}^n \\log p(x_i|x_{i-1}) - \\log q(x_i|x_{i-1}) + \\sqrt{\\tfrac{1}{2}} = \\alpha
            \\]

            ~~~python
            def example(long_argument, another_long_argument):
                return long_argument + another_long_argument
            ~~~
            """)
        let root = ChatMarkdown(source: source).environment(\.chatTypesetter, engine)
            .frame(width: 232, height: 480, alignment: .topLeading)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 232, height: 480), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderBack(nil)

        func descendants(_ parent: NSView) -> [NSView] {
            parent.subviews.flatMap { [$0] + descendants($0) }
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        var overflow = [NSScrollView]()
        while clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
            let children = descendants(host)
            XCTAssertFalse(children.contains { $0 is WKWebView })
            overflow = children.compactMap { $0 as? NSScrollView }.filter {
                ($0.documentView?.bounds.width ?? 0) > $0.contentView.bounds.width + 1
            }
            if overflow.count >= 2 { break }
        }
        XCTAssertEqual(host.bounds.width, 232, accuracy: 1)
        XCTAssertGreaterThanOrEqual(overflow.count, 2)
    }
}
