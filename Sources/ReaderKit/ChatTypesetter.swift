import Foundation
import JavaScriptCore

struct ChatText: Equatable, Sendable {
    let value: String
    var sources: [String] = []
    var streaming = false
}

struct ChatCode: Equatable, Sendable {
    let value: String
    let language: String

    struct Span: Decodable, Sendable {
        let start, length: Int
        let day, night: String
    }
}

struct ChatPage: Sendable {
    struct Run: Decodable, Equatable, Sendable {
        let text: String
        let bold, italic, strike, code: Bool?
        let href, source: String?
        let math: MathMode?
    }

    struct Block: Decodable, Equatable, Sendable {
        enum Kind: String, Decodable, Sendable { case paragraph, heading, divider, code, math, table }
        let type: Kind
        let indent: Int
        let quoted: Bool
        let level: Int?
        let marker, value, language: String?
        let runs: [Run]?
        let rows: [[[Run]]]?
        let align: [String?]?
    }

    enum MathMode: String, Decodable, Sendable { case inline, display }

    struct Formula: Hashable, Sendable {
        let tex: String
        let mode: MathMode
        init(_ tex: String, _ mode: MathMode) { self.tex = tex; self.mode = mode }
    }

    struct Drawing: Sendable {
        let svg: String
        let width, height, descent: Double // in ems, independent of font size or appearance
        let display: Bool
    }

    let blocks: [Block]
    let drawings: [Formula: Drawing]
}

/// A serial, off-main-thread parser. Only bundled code is evaluated. Model
/// responses are passed as function arguments, with no DOM, URL or file APIs.
actor ChatTypesetter {
    static let shared = ChatTypesetter(directory: Bundle.main.resourceURL?.appendingPathComponent("markdown"))
    private let directory: URL?
    private var markdown: JSValue?
    private var math: JSValue?
    private var highlighter: JSValue?
    private var reportedFailure = false

    func reportFailureOnce(to api: LocalAPI) async {
        guard !reportedFailure else { return }
        reportedFailure = true
        await api.record(.typesettingFailed)
    }
    private final class CachedDrawing {
        let value: ChatPage.Drawing
        init(_ value: ChatPage.Drawing) { self.value = value }
    }
    private let cache = NSCache<NSString, CachedDrawing>()

    init(directory: URL?) {
        self.directory = directory
        cache.countLimit = 192
        cache.totalCostLimit = 6 * 1024 * 1024
    }

    func releaseResources() {
        cache.removeAllObjects()
        markdown = nil
        math = nil
        highlighter = nil
    }

    private func load(_ name: String, module: String, function: String) throws -> JSValue {
        guard let directory, let context = JSContext() else { throw Failure.resource }
        let file = directory.appendingPathComponent(name + ".js")
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { throw Failure.resource }
        if module == "ReaderMath" {
            let glyphs = directory.appendingPathComponent("glyphs")
            let read: @convention(block) (String) -> String? = { group in
                guard group.range(of: #"^[a-zA-Z0-9-]{1,40}$"#, options: .regularExpression) != nil else { return nil }
                let url = glyphs.appendingPathComponent(group + ".deflate")
                guard let data = try? NSData(contentsOf: url, options: .mappedIfSafe),
                      let decoded = try? data.decompressed(using: .zlib) else { return nil }
                return String(data: decoded as Data, encoding: .utf8)
            }
            context.setObject(read, forKeyedSubscript: "readerGlyphs" as NSString)
        }
        context.evaluateScript(source)
        guard context.exception == nil, let namespace = context.objectForKeyedSubscript(module),
              let callable = namespace.objectForKeyedSubscript(function), callable.isObject else { throw Failure.script }
        return callable
    }

    enum Failure: Error { case resource, script, parse }

    func highlight(_ code: ChatCode) throws -> [ChatCode.Span] {
        try Task.checkCancellation()
        guard !code.language.isEmpty, code.value.utf16.count <= 24_000 else { return [] }
        if highlighter == nil { highlighter = try load("native-code", module: "ReaderCode", function: "highlight") }
        guard let highlighter else { throw Failure.script }
        defer { highlighter.context.exception = nil }
        guard let result = highlighter.call(withArguments: [code.value, code.language]), result.isString,
              let data = result.toString()?.data(using: .utf8),
              let spans = try? JSONDecoder().decode([ChatCode.Span].self, from: data) else { throw Failure.parse }
        return spans
    }

    func typeset(_ source: ChatText) throws -> ChatPage {
        try Task.checkCancellation()
        return try autoreleasepool {
            if markdown == nil {
                markdown = try load("native-markdown", module: "ReaderMarkdown", function: "encode")
            }
            guard let markdown else { throw Failure.script }
            defer { markdown.context.exception = nil }
            let args: [Any] = [source.value, source.sources, source.streaming]
            guard let value = markdown.call(withArguments: args), value.isString,
                  let data = value.toString()?.data(using: .utf8),
                  let blocks = try? JSONDecoder().decode([ChatPage.Block].self, from: data) else { throw Failure.parse }
            var drawings: [ChatPage.Formula: ChatPage.Drawing] = [:]
            func add(_ tex: String, _ mode: ChatPage.MathMode) throws {
                try Task.checkCancellation()
                let key = ChatPage.Formula(tex, mode)
                guard drawings[key] == nil else { return }
                drawings[key] = try draw(key)
            }
            func process(_ runs: [ChatPage.Run]) throws {
                for run in runs {
                    if let mode = run.math { try add(run.text, mode) }
                }
            }
            for block in blocks {
                if block.type == .math, let tex = block.value { try add(tex, .display) }
                if let runs = block.runs { try process(runs) }
                if let rows = block.rows { for row in rows { for cell in row { try process(cell) } } }
            }
            return ChatPage(blocks: blocks, drawings: drawings)
        }
    }

    private func draw(_ formula: ChatPage.Formula) throws -> ChatPage.Drawing? {
        let key = (formula.mode.rawValue + ":" + formula.tex) as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        if math == nil { math = try load("native-math", module: "ReaderMath", function: "formula") }
        guard let math else { throw Failure.script }
        defer { math.context.exception = nil }
        let args: [Any] = [formula.tex, formula.mode == .display]
        guard let value = math.call(withArguments: args), value.isObject,
              let svg = value.objectForKeyedSubscript("svg")?.toString(), svg.hasPrefix("<svg "),
              let width = value.objectForKeyedSubscript("width")?.toDouble(), width > 0, width < 513,
              let height = value.objectForKeyedSubscript("height")?.toDouble(), height > 0, height < 129,
              let descent = value.objectForKeyedSubscript("descent")?.toDouble(), descent.isFinite else { return nil }
        let picture = ChatPage.Drawing(svg: svg, width: width, height: height, descent: descent,
                                       display: value.objectForKeyedSubscript("display")?.toBool() == true)
        cache.setObject(CachedDrawing(picture), forKey: key, cost: svg.utf8.count + key.length * 2)
        return picture
    }
}
