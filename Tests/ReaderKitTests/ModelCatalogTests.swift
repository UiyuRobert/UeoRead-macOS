import XCTest
@testable import ReaderKit

final class ModelCatalogTests: XCTestCase {
    func testNamesAliasesRecommendationsAndUnlistedSelection() throws {
        let item: Fields = ["id": .string("vendor/one"), "name": .string("Reader Pro"),
                            "aliases": .strings(["LongContext"]), "recommendedFor": .strings(["translation"]),
                            "capability": .object(["text": .bool(true), "pendingVision": .bool(true)])]
        let models = CatalogModel.catalog([[:], item, item, ["id": .string("Other")]])
        XCTAssertEqual(models.map(\.id), ["vendor/one", "Other"])
        XCTAssertEqual(models[1].name, "Other")
        for query in ["reader", " Vendor/ ", "longcontext"] { XCTAssertTrue(models[0].matches(query)) }
        XCTAssertFalse(models[0].matches("unrelated"))
        XCTAssertEqual(models[0].status(for: .chat), "文本可用")
        XCTAssertEqual(models[0].status(for: .vision), "待检测图片")
        XCTAssertEqual(models[1].status(for: .translation), "未检测")
        let config: Fields = ["primary": .string("api"), "models": .object(["api": .string("manual")]),
                              "visionModels": .object(["api": .string("vision")])]
        XCTAssertEqual(CatalogModel.resolvedID(.chat, config: config, models: models), "manual")
        XCTAssertEqual(CatalogModel.resolvedID(.translation, config: config, models: models), "vendor/one")
        XCTAssertEqual(CatalogModel.resolvedID(.vision, config: config, models: models), "vision")
        XCTAssertEqual(ModelUse.available(for: "claude"), [.chat, .translation])
    }

    func testCatalogIsScopedToSavedConnection() throws {
        let saved: Fields = ["id": .string("a"), "url": .string("https://example.test/v1"), "protocol": .string("responses")]
        func source(_ draft: Fields, editing: Bool = false) -> CatalogSource? {
            CatalogSource(provider: "api", profile: draft, saved: saved, hasDraftKey: editing, installed: true)
        }
        XCTAssertNil(source([:]))
        XCTAssertNil(source(saved, editing: true))
        for field in ["id", "url", "protocol"] {
            var other = saved
            other[field] = .string("changed")
            XCTAssertNil(source(other))
        }
        let valid = try XCTUnwrap(source(saved))
        XCTAssertEqual(valid.path(reload: true), "/api/ai/models?provider=api&reload=true")
        XCTAssertEqual(valid.path(reload: false), "/api/ai/models?provider=api&refresh=true")
        XCTAssertEqual(valid.probePath(capability: "vision", model: "vendor/x&y"),
                       "/api/ai/test/api?capability=vision&model=vendor%2Fx%26y")
        XCTAssertNil(valid.probePath(capability: "text", model: ""))
        XCTAssertNil(CatalogSource(provider: "kimi", profile: [:], saved: [:], hasDraftKey: false, installed: false))
    }
}
