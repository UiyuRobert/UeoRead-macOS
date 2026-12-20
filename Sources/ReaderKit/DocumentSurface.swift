import AppKit
import WebKit

/// One authenticated document, never an application window or settings page.
/// This type is created on demand and released when the document leaves view.
@MainActor
final class DocumentSurface: NSObject, WKNavigationDelegate {
    private final class Events: NSObject, WKScriptMessageHandler {
        weak var owner: DocumentSurface?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            owner?.receive(message)
        }
    }

    let webView: WKWebView
    let documentID: String
    private let endpoint: LocalEndpoint
    private let events = Events()
    private var initial: Fields
    private var booted = false
    private var closed = false
    private(set) var ready = false
    private var timeout: Task<Void, Never>?
    private var commands: [UUID: CheckedContinuation<Value, Error>] = [:]
    var onEvent: ((String, Value) -> Void)?
    var onExternalURL: ((URL) -> Void)?

    init(api: LocalAPI, document: Publication, mode: String, theme: Fields,
         annotations: [Fields], processing: Fields) {
        endpoint = api.endpoint
        documentID = document.id
        initial = [
            "document": .object(document.raw), "mode": .string(mode), "theme": .object(theme),
            "annotations": .array(annotations.map(Value.object)), "processing": .object(processing)
        ]
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.userContentController.add(events, name: "reader")
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 780), configuration: configuration)
        super.init()
        events.owner = self
        webView.underPageBackgroundColor = .textBackgroundColor
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
    }

    func start() {
        guard !closed, !booted, timeout == nil else { return }
        webView.load(URLRequest(url: endpoint.url.appendingPathComponent("content.html")))
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled, !self.ready else { return }
            self.failed("文档加载时间较长，可以重试或用系统应用打开原文件。")
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        timeout?.cancel()
        let waiting = commands.values
        commands.removeAll()
        for command in waiting { command.resume(throwing: CancellationError()) }
        onEvent = nil
        onExternalURL = nil
        events.owner = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    func update(_ fields: Fields) {
        guard !closed else { return }
        initial.merge(fields) { _, next in next }
        if booted { perform("update", ["input": .object(fields)]) }
    }

    func perform(_ action: String, _ payload: Fields = [:]) {
        Task { [weak self] in
            guard let self, !self.closed else { return }
            do { _ = try await self.call(action, payload) }
            catch { if !self.closed { self.onEvent?("warning", .string("文档操作未完成，请重试。")) } }
        }
    }

    func call(_ action: String, _ payload: Fields = [:]) async throws -> Value {
        guard !closed, let url = webView.url, endpoint.owns(url), url.path == "/content.html" else {
            throw ReaderFailure("文档尚未就绪。")
        }
        var command = payload
        command["action"] = .string(action)
        let argument = try JSONSerialization.jsonObject(with: JSONEncoder().encode(command))
        let id = UUID()
        let deadline = Task { [weak self] in
            let limit = action == "exportPDF" ? 180 : (action == "open" || action == "search" ? 30 : 10)
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled else { return }
            self?.commands.removeValue(forKey: id)?.resume(throwing: ReaderFailure("文档操作超时。"))
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                commands[id] = continuation
                webView.callAsyncJavaScript(
                    "return JSON.stringify((await window.ueoContent(command)) ?? null)",
                    arguments: ["command": argument], in: nil, in: .page
                ) { [weak self] response in
                    guard let waiting = self?.commands.removeValue(forKey: id) else { return }
                    do {
                        guard let text = try response.get() as? String else { throw ReaderFailure("文档返回值无效。") }
                        waiting.resume(returning: try JSONDecoder().decode(Value.self, from: Data(text.utf8)))
                    } catch { waiting.resume(throwing: error) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.commands.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
    }

    private func receive(_ message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard !closed, message.webView === webView, message.frameInfo.isMainFrame,
              origin.protocol == "http", origin.host == "127.0.0.1", origin.port == endpoint.url.port,
              webView.url?.path == "/content.html",
              let text = message.body as? String, text.utf8.count < 8 * 1024 * 1024,
              let body = try? JSONDecoder().decode(Fields.self, from: Data(text.utf8)) else { return }
        let name = body.text("event"), data = body["data"] ?? .null
        switch name {
        case "boot":
            guard !booted else { return }
            booted = true
            Task { [weak self] in
                guard let self, !self.closed else { return }
                do {
                    _ = try await self.call("open", ["token": .string(self.endpoint.token), "input": .object(self.initial)])
                } catch { self.failed("无法初始化文档渲染。") }
            }
        case "ready":
            ready = true
            timeout?.cancel()
            onEvent?(name, data)
        case "error": failed(data.text ?? "无法加载文档。")
        case "mounted", "warning", "location", "selection", "picked", "markCommand", "annotation", "returnPoint", "zoom", "block", "mode":
            onEvent?(name, data)
        default: break
        }
    }

    private func failed(_ message: String) {
        timeout?.cancel()
        if !closed { onEvent?("error", .string(message)) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if !closed, !booted, navigationAction.targetFrame?.isMainFrame == true,
           endpoint.owns(url), url.path == "/content.html", url.query == nil, url.fragment == nil {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        if !closed, ["http", "https"].contains(url.scheme), !endpoint.owns(url),
           navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
            onExternalURL?(url)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed("文档渲染中断，请重试。") }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed("无法载入本地文档页面。") }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failed("文档渲染进程已经退出，请重新加载。")
    }
}
