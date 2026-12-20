import SwiftUI

/// Keep following replies as native math changes their height. A manual
/// scroll away from the end takes precedence over incoming tokens.
@MainActor
@Observable
final class AnswerScroll {
    struct Position: Equatable, Sendable {
        let height, viewport, offset: CGFloat
        var gap: CGFloat { height - viewport - offset }
    }

    private(set) var following = true
    @ObservationIgnored private var previous: Position?

    func resume() {
        previous = nil
        following = true
    }

    func track(_ position: Position) -> Bool {
        defer { previous = position }
        if position.gap <= 1 {
            following = true
            return false
        }
        if let old = previous, old.height == position.height, old.viewport == position.viewport {
            if position.offset < old.offset { following = false }
            else if position.gap <= 24 { following = true }
            return false
        }
        return following
    }
}

@MainActor
struct AssistantView: View {
    @Bindable var tab: ReadingTab
    @Bindable var chat: Conversation
    @Environment(\.readerPalette) private var colors
    @FocusState private var composing: Bool
    @State private var jump: Task<Void, Never>?
    @State private var scroll = AnswerScroll()

    private var typography: MessageTypography { MessageTypography(settings: tab.model?.settings ?? [:]) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Menu {
                    Picker("会话", selection: Binding(get: { chat.selected }, set: { chat.switchSession($0, tab: tab) })) {
                        if chat.sessions.isEmpty { Text("对话").tag("") }
                        ForEach(chat.sessions, id: \.self) { session in
                            Text(session.text("title")).tag(session.text("id"))
                        }
                    }.pickerStyle(.inline)
                } label: {
                    let title = chat.sessions.first { $0.text("id") == chat.selected }?.text("title") ?? ""
                    HStack(spacing: 6) {
                        Image(systemName: "text.bubble")
                        Text(title.isEmpty ? "对话" : title).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                    }
                }
                .menuStyle(.borderlessButton).tint(colors.secondary)
                .disabled(chat.busy).help("切换会话")
                Spacer(minLength: 0)
                ToolButton("plus", "新建会话") { chat.create(tab: tab) }.disabled(chat.busy)
                ToolButton("arrow.clockwise", "刷新对话") { chat.reconnect() }.disabled(chat.busy)
            }.padding(.horizontal, 13).padding(.bottom, 7)
            colors.line.frame(height: 0.5)
            history
            if let error = chat.error {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            if chat.incomplete && !chat.busy {
                HStack {
                    Text("上次回答未完成").foregroundStyle(colors.secondary)
                    Spacer()
                    Button(chat.canContinue ? "继续" : "重新生成") { chat.resumeOrRetry() }
                }.font(.caption).padding(10)
            }
            composer
        }
        .task {
            if !chat.loaded || !chat.busy { await chat.load() }
            if chat.skills.isEmpty {
                chat.skills = (try? await chat.api.get("/api/skills", as: [Fields].self)) ?? []
            }
        }
        .onChange(of: tab.quote, initial: true) { _, value in if value != nil { composing = true } }
        .onChange(of: chat.selected) { _, _ in jump?.cancel() }
        .onDisappear { jump?.cancel() }
    }

    private var history: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 17) {
                    ForEach(Array(chat.messages.enumerated()), id: \.offset) { index, message in
                        messageView(message, previous: index > 0 ? chat.messages[index - 1] : nil)
                            .id(message.text("id"))
                    }
                    if !chat.pendingQuestion.isEmpty {
                        ChatMarkdown(source: ChatText(value: chat.pendingQuestion), typography: typography, api: chat.api)
                            .modifier(QuestionStyle())
                    }
                    if chat.busy || !chat.partial.isEmpty {
                        HStack(spacing: 6) {
                            if chat.busy { ProgressView().controlSize(.mini) }
                            Text(chat.busy ? chat.activity : "未完成的片段").font(.callout).foregroundStyle(colors.secondary)
                        }
                        if !chat.partial.isEmpty {
                            let scope = chat.liveCitations
                            let text = ChatText(value: chat.partial, sources: scope?.keys ?? [], streaming: chat.busy)
                            ChatMarkdown(source: text, typography: typography, api: chat.api) { key in
                                if let scope { navigate { try await chat.liveLocation(key, in: scope) } }
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }.foregroundStyle(colors.ink).padding(.horizontal, 15).padding(.top, 15)
                    .onGeometryChange(for: AnswerScroll.Position?.self) { geometry in
                        guard let bounds = geometry.bounds(of: .scrollView(axis: .vertical)) else { return nil }
                        return AnswerScroll.Position(height: geometry.size.height.rounded(),
                                                     viewport: bounds.height.rounded(), offset: bounds.minY.rounded())
                    } action: { position in
                        if let position, scroll.track(position) { proxy.scrollTo("end", anchor: .bottom) }
                    }
            }.overlay {
                if chat.messages.isEmpty && !chat.busy && chat.pendingQuestion.isEmpty && chat.partial.isEmpty && chat.error == nil {
                    if chat.loaded { ReaderEmptyState(title: "询问这份文档", symbol: "text.bubble") }
                    else { ProgressView().controlSize(.small) }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !scroll.following {
                    ToolButton("arrow.down", "回到最新回答") {
                        scroll.resume()
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                    .padding(3).background(colors.raised, in: Circle())
                    .overlay(Circle().strokeBorder(colors.line, lineWidth: 0.6))
                    .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                    .padding(12)
                }
            }
            .onChange(of: chat.selected, initial: true) { _, _ in
                scroll.resume()
                proxy.scrollTo("end", anchor: .bottom)
            }
            .onChange(of: chat.pendingQuestion) { _, prompt in
                if !prompt.isEmpty {
                    scroll.resume()
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder private func messageView(_ message: Fields, previous: Fields?) -> some View {
        let user = message.text("role") == "user"
        let known = ChatCitations.saved(message).keys.sorted()
        VStack(alignment: .leading, spacing: 6) {
            if !user && !message.text("reasoning").isEmpty {
                DisclosureGroup("思考过程") {
                    ChatMarkdown(source: ChatText(value: message.text("reasoning")),
                                 typography: MessageTypography(size: typography.size * 0.92), api: chat.api)
                }
                    .font(.callout).foregroundStyle(colors.secondary)
            }
            ChatMarkdown(source: ChatText(value: message.text("content"), sources: known),
                         typography: typography, api: chat.api) { key in
                navigate { try await chat.savedLocation(key, in: message) }
            }
            ForEach(message.rows("attachments"), id: \.self) { image in
                Button {
                    tab.preview = FigurePreview(id: image.text("id"), source: ["text": .string(image.text("caption"))])
                } label: {
                    Label(image.text("caption").isEmpty ? "查看所附图片" : image.text("caption"), systemImage: "photo").lineLimit(1)
                }.buttonStyle(.link)
            }
            let references = message.rows("references")
            if !references.isEmpty {
                DisclosureGroup(user ? "引用原文" : "来源 · \(references.count)") {
                    ForEach(Array(references.enumerated()), id: \.offset) { index, item in
                        Button {
                            navigate {
                                if user { return item.fields("location") }
                                let key = item.text("sourceId").isEmpty ? item.text("blockId") : item.text("sourceId")
                                return try await chat.savedLocation(key, in: message)
                            }
                        } label: {
                            Text(item.text("sourceId", String(index + 1)) + "  " + item.text("text"))
                                .multilineTextAlignment(.leading).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.link)
                    }
                }.font(.callout)
            }
            if !user {
                HStack(spacing: 2) {
                    ToolButton("doc.on.doc", "复制回答") { tab.copy(message.text("content")) }
                    if let question = previous, question.text("role") == "user",
                       let quote = question.rows("references").first(where: {
                           $0.text("kind") == "selection" && !$0.text("text").isEmpty
                       }) {
                        let saved = tab.hasSavedAnswer(message.text("id"))
                        ToolButton(saved ? "checkmark" : "highlighter", saved ? "已存为批注" : "保存到原文批注") {
                            tab.saveAnswer(message, question: question, reference: quote)
                        }.disabled(saved || tab.writingMark)
                    }
                    ToolButton("note.text.badge.plus", "追加到笔记") {
                        tab.setNote(tab.note + (tab.note.isEmpty ? "" : "\n\n") + message.text("content"))
                        tab.model?.announce("已追加到文档笔记")
                    }.disabled(!tab.noteLoaded)
                }.padding(.leading, -5)
            }
        }
        .modifier(QuestionStyle(active: user))
    }

    private struct QuestionStyle: ViewModifier {
        var active = true
        @Environment(\.readerPalette) private var colors

        func body(content: Content) -> some View {
            content
                .padding(.horizontal, active ? 13 : 0).padding(.vertical, active ? 10 : 0)
                .background(active ? colors.selection : .clear, in: RoundedRectangle(cornerRadius: 12))
                .padding(.leading, active ? 14 : 0)
        }
    }

    private func navigate(_ locate: @escaping @MainActor () async throws -> Fields) {
        jump?.cancel()
        let session = chat.selected
        jump = tab.model?.run {
            let location = try await locate()
            try Task.checkCancellation()
            guard session == chat.selected, tab.model?.current === tab else { return }
            guard location.text("type") == tab.document.type else {
                throw ReaderFailure("该来源缺少可用的原文位置。")
            }
            tab.go(location, focus: true)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let quote = tab.quote {
                HStack(alignment: .top) {
                    Text(quote.text("text")).lineLimit(3).font(.callout).lineSpacing(2)
                        .foregroundStyle(colors.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    ToolButton("xmark", "移除引用") { tab.quote = nil }
                }
                .padding(.leading, 8).overlay(alignment: .leading) { Capsule().fill(colors.accent).frame(width: 2) }
            }
            ForEach(tab.images) { image in
                HStack {
                    Button { tab.preview = image } label: {
                        Label(image.caption, systemImage: "photo").lineLimit(1)
                    }.buttonStyle(.link)
                    Spacer()
                    ToolButton("xmark", "移除插图") { tab.images.removeAll { $0.id == image.id } }
                }
            }
            TextField("", text: $tab.prompt, prompt: Text("向当前文档提问…").foregroundColor(colors.muted), axis: .vertical)
                .focused($composing).textFieldStyle(.plain).lineLimit(2...7)
                .font(.system(size: 13.5)).foregroundStyle(colors.ink).padding(.horizontal, 4)
                .accessibilityLabel("向当前文档提问")
            HStack(spacing: 5) {
                ToolButton("globe", "允许联网搜索", active: chat.webSearch) { chat.webSearch.toggle() }
                if !chat.skills.isEmpty {
                    Menu {
                        Button("不使用技能") { chat.skill = "" }
                        ForEach(chat.skills, id: \.self) { item in
                            Button(item.text("name")) { chat.skill = item.text("name") }
                        }
                    } label: { Image(systemName: "wand.and.stars") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 25)
                        .tint(chat.skill.isEmpty ? colors.secondary : colors.accent)
                        .accessibilityLabel("选择技能").help("选择技能")
                }
                Text(chat.skill.isEmpty ? chat.provider.uppercased() : chat.skill)
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(colors.muted).lineLimit(1)
                Spacer(minLength: 0)
                if chat.busy {
                    Button { chat.stop() } label: {
                        if chat.stopping { ProgressView().controlSize(.small).frame(width: 30, height: 30) }
                        else { sendIcon("stop.fill") }
                    }.buttonStyle(.plain).disabled(chat.stopping)
                        .accessibilityLabel(chat.stopping ? "正在停止" : "停止生成").help("停止生成")
                } else if chat.provider.isEmpty && chat.loaded {
                    Button("设置 AI") { tab.model?.settingsPane = .models }.buttonStyle(ReaderActionStyle())
                } else {
                    Button { chat.submit(tab: tab) } label: { sendIcon("arrow.up") }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.plain).help("发送  ⌘↩").accessibilityLabel("发送")
                        .disabled(!chat.loaded || tab.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(.horizontal, 9).padding(.top, 13).padding(.bottom, 8)
        .background(colors.raised, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(composing ? colors.accent.opacity(0.65) : colors.line))
        .shadow(color: .black.opacity(colors.isDark ? 0.1 : 0.04), radius: 4, y: 2)
        .padding(.horizontal, 11).padding(.bottom, 12).padding(.top, 5)
    }

    private func sendIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: symbol == "arrow.up" ? 15 : 11, weight: .bold))
            .foregroundStyle(colors.onAccent).frame(width: 30, height: 30)
            .background(colors.accent, in: Circle())
    }
}
