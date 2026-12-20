import SwiftUI

// This entry point works without the separate document and model services.
public struct ModelPreview: View {
    private static let sample = CatalogModel.catalog([
        ["id": .string("example/atlas"), "name": .string("Atlas"),
         "aliases": .strings(["reasoning"]), "contextWindow": .number(128000),
         "recommendedFor": .strings(["chat"]), "capability": .object(["text": .bool(true), "pendingVision": .bool(true)])],
        ["id": .string("example/swift"), "name": .string("Swift Mini"),
         "contextWindow": .number(64000), "recommendedFor": .strings(["translation"]),
         "capability": .object(["text": .bool(true), "pendingVision": .bool(true)])],
        ["id": .string("example/prism"), "name": .string("Prism Vision"),
         "recommendedFor": .strings(["vision"]), "contextWindow": .number(96000),
         "capability": .object(["text": .bool(true), "vision": .bool(true)])],
        ["id": .string("example/cedar"), "name": .string("Cedar")]
    ])
    @State private var values = [ModelUse: String]()

    public init() {}

    public var body: some View {
        Form {
            Section {
                ForEach(ModelUse.allCases) { task in
                    ModelChoiceView(use: task, models: Self.sample, isAPI: true,
                                    selection: Binding(get: { values[task] ?? "" }, set: { values[task] = $0 }))
                }
            } header: {
                HStack {
                    Text("模型使用")
                    Spacer()
                    Text("4 个示例模型").foregroundStyle(.secondary)
                }
            } footer: {
                Text("离线预览。点击模型名称可搜索、切换或输入自定义 ID。选择只保留到关闭窗口。")
            }
            HStack {
                Spacer()
                Button("恢复自动选择") { values.removeAll() }
                    .disabled(!values.values.contains(where: { !$0.isEmpty }))
            }
        }
        .formStyle(.grouped)
        .frame(width: 550, height: 315)
    }
}
