import SwiftUI

@MainActor
struct AISettings: View {
    let model: LibraryModel
    @Binding var busy: Bool
    @Binding var message: String
    @State private var config = Fields()
    @State private var providers = [Fields]()
    @State private var loaded = false
    @State private var connection = Fields()
    @State private var secret = ""
    @State private var keyID = ""
    @State private var original = Fields()
    @State private var savedConnection = Fields()
    @State private var catalog = [CatalogModel]()
    @State private var catalogOwner: CatalogSource?
    @State private var fetching = false
    @State private var catalogError = ""
    @State private var reloadID = 0
    @State private var resultID = 0
    @State private var handledReload = 0
    @State private var checkUse = ModelUse.chat

    private var source: CatalogSource? {
        guard loaded else { return nil }
        return CatalogSource(provider: provider, profile: connection, saved: savedConnection,
                             hasDraftKey: !secret.isEmpty,
                             installed: providers.contains { $0.text("id") == provider && $0.flag("installed") })
    }
    private var visibleModels: [CatalogModel] {
        guard let source, source == catalogOwner else { return [] }
        return catalog
    }
    private var checkID: String {
        CatalogModel.resolvedID(checkUse, config: config, models: visibleModels)
    }
    private var provider: String { config.text("primary") }
    private var dirty: Bool {
        !secret.isEmpty || config != original || connection != savedConnection || keyID != original.text("activeAPIProfile")
    }

    var body: some View {
        Form {
            if loaded {
                Section("模型服务") {
                    Picker("主服务", selection: text("primary")) {
                        Text("未启用").tag("")
                        ForEach(providers, id: \.self) { row in
                            Text(row.text("id").uppercased() + " · " + row.text("status")).tag(row.text("id"))
                        }
                    }
                }
                if !provider.isEmpty {
                    Section {
                        ForEach(ModelUse.available(for: provider)) { use in
                            ModelChoiceView(use: use, models: visibleModels, isAPI: provider == "api",
                                            selection: choice(use))
                        }
                        TextField("翻译偏好", text: text("translationPrompt"), axis: .vertical).lineLimit(1...5)
                    } header: {
                        HStack {
                            Text("模型使用")
                            Spacer()
                            if fetching { ProgressView().controlSize(.small) }
                            if source != nil {
                                Text("\(visibleModels.count) 个模型").foregroundStyle(.secondary)
                                Button { reloadID += 1 } label: { Image(systemName: "arrow.clockwise") }
                                    .buttonStyle(.borderless).disabled(fetching)
                                    .help("重新获取模型列表").accessibilityLabel("重新获取模型列表")
                            }
                        }
                    } footer: {
                        if source == nil {
                            Text(provider == "api" ? "保存 API 连接后即可获取模型列表。" : "请先连接该服务，再获取模型列表。")
                        } else if !catalogError.isEmpty {
                            Text(catalogError)
                        } else if !fetching && visibleModels.isEmpty {
                            Text("暂无模型。点击模型选择器可手动输入 ID。")
                        }
                    }
                }
                if provider == "api" {
                    Section("API 连接") {
                        let list = config.rows("apiProfiles")
                        Picker("连接模板", selection: Binding(get: { keyID }, set: { select($0) })) {
                            ForEach(list, id: \.self) { Text($0.text("name")).tag($0.text("id")) }
                            Text("新建连接").tag("")
                        }
                        TextField("名称", text: profileField("name"))
                        Picker("协议", selection: profileField("protocol", fallback: "openai")) {
                            Text("Chat Completions").tag("openai")
                            Text("Responses").tag("responses")
                            Text("Anthropic").tag("anthropic")
                        }
                        TextField("服务地址", text: profileField("url"), prompt: Text("https://…/v1"))
                        SecureField(connection.flag("hasKey") ? "密钥已保存，留空保留" : "API Key", text: $secret)
                    }
                }
                if !provider.isEmpty {
                    Section("检测已保存的模型") {
                        if provider == "api" {
                            Picker("检测对象", selection: $checkUse) {
                                ForEach(ModelUse.allCases) { use in
                                    let name = CatalogModel.resolvedID(use, config: config, models: visibleModels)
                                    Text(use.title + " · " + (name.isEmpty ? "未指定" : name)).tag(use)
                                }
                            }
                        }
                        Text(dirty ? "请先保存更改，再检测模型。" : "检测会发送测试请求，可能产生少量用量。图片检测前需先通过文本检测。")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("文本检测") { check("text") }
                            Button("图片检测") { check("vision") }
                            if provider == "api" { Button("工具检测") { check("tools") } }
                        }.disabled(dirty || source == nil || (provider == "api" && checkID.isEmpty))
                    }
                }
                HStack {
                    Spacer()
                    Button("保存模型设置", action: save).buttonStyle(ReaderActionStyle())
                }
            } else {
                Button("读取已保存的连接") { Task { await load() } }
            }
        }.formStyle(.grouped).disabled(busy)
        .task { if !loaded { await load() } }
        .task(id: CatalogRequest(source: source, revision: reloadID, result: resultID)) {
            await readModels()
        }
        .onChange(of: provider) { _, _ in checkUse = .chat }
    }

    private struct CatalogRequest: Equatable {
        let source: CatalogSource?
        let revision: Int
        let result: Int
    }

    private func readModels() async {
        let requested = source
        let sameSource = catalogOwner == requested
        let explicitReload = reloadID != handledReload
        handledReload = reloadID
        if !sameSource { catalog = [] }
        catalogOwner = requested
        catalogError = ""
        fetching = requested != nil
        guard let requested else { return }
        defer { if !Task.isCancelled && source == requested { fetching = false } }
        do {
            let rows = try await model.api.get(requested.path(reload: explicitReload), as: [Fields].self)
            guard !Task.isCancelled, source == requested else { return }
            catalog = CatalogModel.catalog(rows)
        } catch {
            guard !Task.isCancelled, source == requested else { return }
            catalogError = catalog.isEmpty ? "未能读取模型列表，可重试或手动输入模型 ID。" : "刷新失败，仍显示上次的模型列表。"
        }
    }

    private func select(_ id: String) {
        keyID = id
        secret = ""
        connection = config.rows("apiProfiles").first { $0.text("id") == id } ?? [:]
    }

    private func load() async {
        do {
            async let info = model.api.get("/api/ai/config", as: Fields.self)
            async let services = model.api.get("/api/providers", as: [Fields].self)
            (config, providers) = try await (info, services)
            select(config.text("activeAPIProfile"))
            original = config
            savedConnection = connection
            loaded = true
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func check(_ capability: String) {
        guard !busy, !dirty, let source,
              let path = source.probePath(capability: capability, model: checkID) else { return }
        busy = true
        message = "正在检测…"
        Task {
            defer { busy = false }
            do {
                let data = try await model.api.data(path, method: "POST")
                let result = try JSONDecoder().decode(Fields.self, from: data)
                let passed = capability == "tools" ? result.text("tools") == "passed" : result.flag(capability)
                message = passed ? "检测通过。" : result.text(capability == "tools" ? "toolError" : "error", "未通过检测。")
                await load()
                resultID += 1
            } catch { message = error.localizedDescription }
        }
    }

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { config.text(key) }, set: { config[key] = .string($0) })
    }
    private func profileField(_ key: String, fallback: String = "") -> Binding<String> {
        Binding(get: { connection.text(key, fallback) }, set: { connection[key] = .string($0) })
    }
    private func choice(_ use: ModelUse) -> Binding<String> {
        let key = use.field
        let provider = self.provider
        return Binding(get: { config.fields(key).text(provider) }, set: { value in
            var models = config.fields(key)
            models[provider] = .string(value.trimmingCharacters(in: .whitespacesAndNewlines))
            config[key] = .object(models)
            checkUse = use
        })
    }

    private func save() {
        var request = config
        if provider == "api" {
            var profile = connection
            let id = keyID.isEmpty ? UUID().uuidString : keyID
            profile["id"] = .string(id)
            if profile.text("name").isEmpty { profile["name"] = .string("API") }
            if profile["protocol"] == nil { profile["protocol"] = .string("openai") }
            if !secret.isEmpty { profile["key"] = .string(secret) }
            var items = config.rows("apiProfiles")
            if let i = items.firstIndex(where: { $0.text("id") == id }) { items[i] = profile }
            else { items.append(profile) }
            request["apiProfiles"] = .array(items.map(Value.object))
            request["activeAPIProfile"] = .string(id)
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                let saved = try await model.api.send("/api/ai/config", request, method: "PUT")
                config = try JSONDecoder().decode(Fields.self, from: saved)
                select(config.text("activeAPIProfile"))
                original = config
                savedConnection = connection
                if let index = providers.firstIndex(where: { $0.text("id") == "api" }), !connection.text("url").isEmpty {
                    providers[index]["status"] = .string("已配置")
                }
                for tab in model.tabs where !tab.chat.busy { tab.chat.provider = provider }
                message = "模型设置已保存。"
            } catch { message = error.localizedDescription }
        }
    }
}

@MainActor
struct SyncSettings: View {
    let model: LibraryModel
    @Binding var busy: Bool
    @Binding var message: String
    @State private var server = Fields()
    @State private var url = ""
    @State private var user = ""
    @State private var password = ""
    @State private var ocr = Fields()
    @State private var token = ""
    @State private var loaded = false
    @State private var confirmation = ""
    private var canSync: Bool {
        !url.isEmpty && url == server.text("url") && user == server.text("username") && password.isEmpty
    }

    var body: some View {
        Form {
            Section("论文库 WebDAV 同步") {
                TextField("文件夹地址", text: $url)
                TextField("用户名", text: $user)
                SecureField(server.flag("hasPassword") ? "密码已保存，同一地址和账号留空保留" : "密码", text: $password)
                HStack {
                    Button("保存连接") { run("save") }
                    Button("测试连接") { run("test") }.disabled(!canSync)
                    Spacer()
                    Menu("同步论文") {
                        Button("双向同步") { confirmation = "sync" }
                        Button("上传到服务器") { confirmation = "push" }
                        Button("从服务器下载") { confirmation = "pull" }
                    }.disabled(!canSync).frame(maxWidth: 125)
                }
            }
            Section("MinerU 解析") {
                SecureField(ocr.flag("mineruConfigured") ? "令牌已保存" : "API Token", text: $token)
                HStack {
                    Button("保存令牌") { run("mineru") }.disabled(token.isEmpty)
                    if ocr.flag("mineruConfigured") { Button("清除令牌…") { confirmation = "clear-mineru" } }
                }
                Text("只有手动选择 MinerU 重新解析时，才会把原文件交给该服务。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).disabled(busy || !loaded)
        .task {
            do {
                async let dav = model.api.get("/api/webdav/settings", as: Fields.self)
                async let config = model.api.get("/api/ocr", as: Fields.self)
                (server, ocr) = try await (dav, config)
                restore()
                loaded = true
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
        .confirmationDialog(
            ["sync": "双向同步本地和 WebDAV 论文库？", "push": "将本地论文更改上传到 WebDAV？",
             "pull": "下载 WebDAV 中的论文更改？", "clear-mineru": "清除已保存的 MinerU 令牌？"][confirmation] ?? "",
            isPresented: Binding(get: { !confirmation.isEmpty }, set: { if !$0 { confirmation = "" } })
        ) {
            Button("继续") { run(confirmation) }
            Button("取消", role: .cancel) {}
        }
    }

    private func restore() {
        url = server.text("url")
        user = server.text("username")
        password = ""
    }

    private func run(_ action: String) {
        guard !busy else { return }
        busy = true
        message = "正在处理…"
        Task {
            defer { busy = false }
            do {
                switch action {
                case "save":
                    var input = ["url": url, "username": user]
                    if !password.isEmpty { input["password"] = password }
                    let saved = try await model.api.send("/api/webdav/settings", input, method: "PUT")
                    server = try JSONDecoder().decode(Fields.self, from: saved)
                    restore()
                    message = "WebDAV 设置已保存。"
                case "test":
                    _ = try await model.api.data("/api/webdav/test", method: "POST")
                    message = "WebDAV 连接成功。"
                case "mineru", "clear-mineru":
                    let body = action == "mineru" ? ["action": "save-mineru", "token": token] : ["action": action]
                    let saved = try await model.api.send("/api/ocr", body)
                    ocr = try JSONDecoder().decode(Fields.self, from: saved)
                    token = ""
                    message = "MinerU 设置已更新。"
                case "push", "pull", "sync":
                    try await model.saves.flush()
                    let data = try await model.api.send("/api/webdav/sync", ["direction": action])
                    let result = try JSONDecoder().decode(Fields.self, from: data)
                    let ids = Set(result.strings("downloadedIds"))
                    try await model.refresh()
                    for tab in model.tabs where ids.contains(tab.id) {
                        try await tab.reloadImportedContent()
                    }
                    let issues = result.rows("issues")
                    message = "已上传 \(result.int("uploaded")) 篇，下载 \(ids.count) 篇，\(issues.count) 项需要处理。" +
                        result.text("error", issues.first?.text("reason") ?? "")
                default: break
                }
            } catch { message = error.localizedDescription }
        }
    }
}
