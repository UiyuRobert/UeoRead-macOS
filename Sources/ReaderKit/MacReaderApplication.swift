import AppKit
import SwiftUI
import OSLog

@MainActor
public final class MacReaderApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private(set) var window: NSWindow?
    private(set) var model: LibraryModel?
    private let service = ReaderService()
    private let smoke = CommandLine.arguments.contains("--native-smoke")
    private let session = UUID().uuidString.lowercased()
    private let startTime = ProcessInfo.processInfo.systemUptime
    private let log = Logger(subsystem: "org.ueoread.native", category: "native")
    private var isolated: URL?
    private var waiting = [URL]()
    private var closing = false
    private var terminated = false
    private var openTask: Task<Void, Never>?

    public static func run() {
        let app = NSApplication.shared
        let delegate = MacReaderApplication()
        app.setActivationPolicy(delegate.smoke ? .accessory : .regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        setUpMenus()
        let main = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1370, height: 880),
                            styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        main.minSize = NSSize(width: 1000, height: 660)
        main.title = "UeoRead"
        main.titleVisibility = .hidden
        main.titlebarAppearsTransparent = true
        main.titlebarSeparatorStyle = .none
        main.tabbingMode = .disallowed
        main.isReleasedWhenClosed = false
        main.delegate = self
        main.center()
        if !smoke { main.setFrameAutosaveName("UeoReadNativeWorkspace") }
        window = main
        main.contentView = NSHostingView(rootView: LaunchFeedback())
        if smoke {
            main.alphaValue = 0
            main.orderBack(nil)
        } else {
            main.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        service.unexpectedExit = { [weak self] in
            self?.log.error("server.unexpected_exit")
            self?.model?.problem = "本地服务意外退出，请重新启动 UeoRead。"
        }
        Task { await launch() }
    }

    private func launch() async {
        do {
            var paths = try LibraryPaths.installed()
            if smoke {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UeoRead-check-" + UUID().uuidString)
                isolated = directory
                paths = LibraryPaths(profile: directory, resources: paths.resources)
            }
            try FileManager.default.createDirectory(at: paths.profile, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let library = try paths.library()
            let network = (try? paths.read(NetworkPreferences.self, name: "proxy-settings.json")) ?? NetworkPreferences()
            let effective: [String: String]
            var warning = ""
            do { effective = try (smoke ? NetworkPreferences(mode: "direct") : network).environment() }
            catch {
                let valid = ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"]
                effective = ProcessInfo.processInfo.environment.filter { valid.contains($0.key.uppercased()) }
                warning = "未能读取代理规则，已沿用启动环境。"
            }
            let api = try await service.start(paths: paths, library: library, session: session, connector: !smoke, network: effective)
            guard !closing else { return }
            let state = LibraryModel(paths: paths, library: library, api: api)
            try await state.load()
            guard !closing else { state.stop(); return }
            model = state
            let workspace = NSHostingView(rootView: WorkspaceView(model: state))
            // The native window buttons live in the space reserved by the
            // sidebar or tab strip. Avoid a second title-bar inset in split views.
            workspace.safeAreaRegions = []
            window?.contentView = workspace
            window?.contentView?.layoutSubtreeIfNeeded()
            if !warning.isEmpty { state.announce(warning) }
            let ms = Int((ProcessInfo.processInfo.systemUptime - startTime) * 1000)
            log.info("startup.workspace_ready durationMs=\(ms, privacy: .public)")
            Task { await api.record(.workspaceReady, elapsed: ms) }
            if smoke {
                try await verifyNative(state, startup: ms)
                return
            }
            deliverOpenEvents()
            if waiting.isEmpty { await state.checkRelease() }
        } catch {
            log.error("startup.failed")
            if smoke {
                try? await service.stop()
                cleanIsolatedProfile()
                FileHandle.standardError.write(Data(("macOS smoke failed: " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
            guard !closing else { return }
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "无法打开 UeoRead"
            alert.informativeText = error.localizedDescription + "\n请检查书库是否可用，或退出另一个正在使用该书库的 UeoRead。"
            alert.addButton(withTitle: "重试")
            alert.addButton(withTitle: "退出")
            if alert.runModal() == .alertFirstButtonReturn {
                try? await service.stop()
                await launch()
            } else { NSApp.terminate(nil) }
        }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        if smoke { return }
        waiting.append(contentsOf: urls.filter { LibrarySection.books.accepts($0) || ReaderLink($0) != nil })
        show()
        deliverOpenEvents()
    }

    private func deliverOpenEvents() {
        guard let model, !waiting.isEmpty else { return }
        openTask?.cancel()
        openTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard let self, !Task.isCancelled else { return }
            while model.importProgress != nil {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
            }
            let urls = self.waiting
            self.waiting.removeAll()
            let files = urls.filter(\.isFileURL)
            if !files.isEmpty { model.importFiles(files, openFirst: true) }
            for url in urls {
                if let link = ReaderLink(url) { model.follow(link) }
            }
        }
    }

    private func show() {
        guard !smoke, let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if let tab = model?.current, tab.surface == nil { tab.resume() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        if terminated { return true }
        guard let model else { NSApp.terminate(nil); return false }
        guard !closing else { return false }
        Task {
            do {
                try await model.saves.flush()
                sender.orderOut(nil)
                model.current?.suspend()
            } catch { model.problem = "未能保存阅读记录。\(error.localizedDescription)" }
        }
        return false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminated { return .terminateNow }
        if closing { return .terminateLater }
        if let model {
            if model.importProgress != nil || model.tabs.contains(where: { $0.writingMark || $0.exporting }) {
                show()
                model.announce("正在写入文档，请完成后再退出。")
                return .terminateCancel
            }
            if model.tabs.contains(where: { $0.chat.busy }) {
                let alert = NSAlert()
                alert.messageText = "退出会中断正在生成的回答"
                alert.addButton(withTitle: "继续阅读")
                alert.addButton(withTitle: "退出")
                if alert.runModal() != .alertSecondButtonReturn { return .terminateCancel }
            }
        }
        closing = true
        openTask?.cancel()
        Task {
            do {
                try await model?.saves.flush()
                model?.stop()
                try await service.stop()
                terminated = true
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                closing = false
                sender.reply(toApplicationShouldTerminate: false)
                show()
                model?.problem = "未能完成保存，请检查后重试。\(error.localizedDescription)"
            }
        }
        return .terminateLater
    }

    private func cleanIsolatedProfile() {
        if let isolated { try? FileManager.default.removeItem(at: isolated) }
        isolated = nil
    }

    // Functional packaging check. It has no caller-supplied library path,
    // disables connectors, and never visits the personal library.
    private func verifyNative(_ model: LibraryModel, startup: Int) async throws {
        guard isolated != nil, window?.contentView != nil else { throw ReaderFailure("Missing isolated workspace") }
        let path = model.paths.web.appendingPathComponent("samples/the-art-of-reading.epub")
        guard case let .added(book) = try await model.api.importFile(path, section: .books) else {
            throw ReaderFailure("Cannot import sample")
        }
        try await model.refresh()
        model.select(.books)
        model.open(book)
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(20))
        while model.current?.ready != true && clock.now < end {
            if let error = model.current?.failed ?? model.problem { throw ReaderFailure(error) }
            try await Task.sleep(for: .milliseconds(60))
        }
        guard let tab = model.current, tab.ready, tab.position.text("type") == "epub" else {
            throw ReaderFailure("Reader did not become ready")
        }
        let sample = ChatText(value: "### 摘要\n\n\\(s_i\\) 和 $\\mathbb{E}[X]$\n\n$$\\frac{1}{2}$$")
        let formatted = try await ChatTypesetter.shared.typeset(sample)
        guard formatted.blocks.first?.type == .heading, formatted.drawings.count == 3,
              formatted.drawings.values.allSatisfy({ NSImage(data: Data($0.svg.utf8)) != nil }) else {
            throw ReaderFailure("Packaged Markdown and formula rendering failed")
        }
        model.showLibrary()
        try await model.saves.flush()
        model.stop()
        try await service.stop()
        cleanIsolatedProfile()
        print("Native workspace, private library, EPUB, chat typesetting and persistence passed (startup \(startup) ms).")
        exit(0)
    }
}

private struct LaunchFeedback: View {
    var body: some View {
        VStack(spacing: 15) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 67, height: 67)
            Text("UeoRead").font(.system(size: 24, weight: .semibold, design: .rounded))
            ProgressView().controlSize(.small).accessibilityLabel("正在启动 UeoRead")
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
