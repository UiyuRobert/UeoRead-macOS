import XCTest
@testable import ReaderKit

/// An isolated local provider exercises the real Pi worker and the Swift
/// stream reader. No installed credentials or external endpoints are used.
final class ConversationIntegrationTests: XCTestCase {
    @MainActor
    func testLocalProviderQuoteAndAnswerNote() async throws {
        guard let resources = ProcessInfo.processInfo.environment["UEOREAD_TEST_RESOURCES"] else {
            throw XCTSkip("Packaged Pi and Node required.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = LibraryPaths(profile: root, resources: URL(fileURLWithPath: resources))
        let provider = Process(), endpoint = Pipe()
        provider.executableURL = paths.node
        provider.environment = ["PATH": "/usr/bin:/bin"]
        provider.standardOutput = endpoint
        provider.arguments = ["-e", #"""
        const http = require("node:http")
        const server = http.createServer(async (req, res) => {
          if (req.method === "GET") {
            res.writeHead(200, {"Content-Type": "application/json"})
            res.end(JSON.stringify({data:[{id:"test-model",context_window:8192}]}))
            return
          }
          let input = ""
          for await(const bytes of req) input += bytes
          const example = "### Local verified answer.\n\n**Signal** \\(s_i\\)\n\\[\n\\Delta_i = \\frac{x_i}{2}\n\\]"
          const response = input.includes("NEOREAD_OK") ? "NEOREAD_OK" :
            input.includes("example excerpt") ? example : "Missing reference."
          res.writeHead(200, {"Content-Type":"text/event-stream"})
          for(const text of response.match(/[\s\S]{1,5}/g)) {
            const data = {model:"test-model",choices:[{index:0,delta:{role:"assistant",content:text},finish_reason:null}]}
            res.write("data: "+JSON.stringify(data)+"\n\n")
          }
          res.end('data: {"model":"test-model","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n')
        })
        server.listen(0,"127.0.0.1",()=>console.log(server.address().port))
        setTimeout(()=>process.exit(2),45000).unref()
        """#]
        try provider.run()
        defer { if provider.isRunning { provider.terminate() }; try? FileManager.default.removeItem(at: root) }
        let portData = await Task.detached { endpoint.fileHandleForReading.availableData }.value
        let port = try XCTUnwrap(Int(String(decoding: portData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        let service = ReaderService()
        let api = try await service.start(paths: paths, library: paths.library(), session: UUID().uuidString,
                                          connector: false, network: NetworkPreferences(mode: "direct").environment())
        do {
            let file = paths.web.appendingPathComponent("samples/reading-notes.pdf")
            guard case let .added(pdf) = try await api.importFile(file, section: .books) else {
                throw ReaderFailure("Missing sample PDF")
            }
            var config = try await api.get("/api/ai/config", as: Fields.self)
            config["primary"] = .string("api")
            config["models"] = .object(["api": .string("test-model")])
            config["apiModels"] = .strings([])
            config["activeAPIProfile"] = .string("native-test")
            config["apiProfiles"] = .array([.object([
                "id": .string("native-test"), "name": .string("Offline"),
                "url": .string("http://127.0.0.1:\(port)/v1"), "protocol": .string("openai"),
                "key": .string("local-test-key")
            ])])
            let publicResult = try await api.send("/api/ai/config", config, method: "PUT")
            XCTAssertFalse(String(decoding: publicResult, as: UTF8.self).contains("local-test-key"))
            let saved = try JSONDecoder().decode(Fields.self, from: publicResult)
            let profile = try XCTUnwrap(saved.rows("apiProfiles").first)
            let source = try XCTUnwrap(CatalogSource(provider: "api", profile: profile, saved: profile,
                                                     hasDraftKey: false, installed: true))
            let initial = try await api.get(source.path(reload: true), as: [Fields].self)
            let listed = CatalogModel.catalog(initial)
            XCTAssertEqual(listed.map(\.id), ["test-model"])
            XCTAssertEqual(listed.first?.status(for: .chat), "未检测")
            let status = try await api.data("/api/ai/test/api?capability=text&model=test-model&timeoutSeconds=10", method: "POST")
            let capability = try JSONDecoder().decode(Fields.self, from: status)
            XCTAssertTrue(capability.flag("text"), capability.text("error"))
            let checked = try await api.get(source.path(reload: false), as: [Fields].self)
            XCTAssertEqual(CatalogModel.catalog(checked).first?.status(for: .chat), "文本可用")
            let model = LibraryModel(paths: paths, library: try paths.library(), api: api)
            let tab = ReadingTab(pdf, model: model)
            let chat = tab.chat
            await chat.load()
            XCTAssertTrue(chat.loaded)
            XCTAssertEqual(chat.provider, "api")
            let location: Fields = ["type": .string("pdf"), "page": .number(1),
                                    "rects": .array([.object(["x": .number(0.1), "y": .number(0.5),
                                                             "width": .number(0.5), "height": .number(0.04)])])]
            tab.quote = ["text": .string("example excerpt"), "location": .object(location)]
            tab.prompt = "Explain the selection"
            chat.submit(tab: tab)
            let clock = ContinuousClock()
            let until = clock.now.advanced(by: .seconds(20))
            while chat.busy && clock.now < until { try await Task.sleep(for: .milliseconds(60)) }
            XCTAssertFalse(chat.busy)
            XCTAssertNil(chat.error)
            XCTAssertEqual(chat.messages.count, 2)
            let answer = try XCTUnwrap(chat.messages.last)
            let original = "### Local verified answer.\n\n**Signal** \\(s_i\\)\n\\[\n\\Delta_i = \\frac{x_i}{2}\n\\]"
            XCTAssertEqual(answer.text("content"), original)
            let renderer = try ChatTypesetterTests.engine()
            let page = try await renderer.typeset(ChatText(value: answer.text("content")))
            XCTAssertEqual(page.blocks.map(\.type), [.heading, .paragraph, .math])
            XCTAssertEqual(page.drawings.count, 2)
            await chat.load()
            XCTAssertEqual(chat.messages.last?.text("content"), original)
            let question = try XCTUnwrap(chat.messages.first)
            let quote = try XCTUnwrap(question.rows("references").first)
            tab.saveAnswer(answer, question: question, reference: quote)
            while tab.writingMark && clock.now < until { try await Task.sleep(for: .milliseconds(40)) }
            XCTAssertTrue(tab.hasSavedAnswer(answer.text("id")))
            XCTAssertTrue(tab.annotations.contains { $0.text("note").contains(original) })
            try await service.stop()
        } catch {
            try? await service.stop()
            throw error
        }
    }
}
