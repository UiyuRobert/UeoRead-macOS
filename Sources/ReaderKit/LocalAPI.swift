import Foundation

/// The service sends this one-time handshake on its private stdout pipe.
/// No credentials appear in arguments, diagnostics or persistent preferences.
struct LocalEndpoint: Decodable {
    let url: URL
    let token: String

    static func parse(_ data: Data) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard let port = value.url.port, (1...65535).contains(port),
              value.url.absoluteString == "http://127.0.0.1:\(port)",
              value.token.utf8.count == 64,
              value.token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw ReaderFailure("本地服务返回了无效的地址或会话。")
        }
        return value
    }

    func owns(_ target: URL) -> Bool {
        target.scheme == "http" && target.host == "127.0.0.1" && target.port == url.port &&
            target.user == nil && target.password == nil
    }

    func request(_ target: String, method: String = "GET") throws -> URLRequest {
        guard target.hasPrefix("/api/"), let address = URL(string: target, relativeTo: url)?.absoluteURL,
              owns(address), address.path.hasPrefix("/api/") else {
            throw ReaderFailure("本地请求路径无效。")
        }
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ServiceError: LocalizedError {
    let code: String
    let pages: Int?
    let errorDescription: String?
}

struct LocalAPI {
    let endpoint: LocalEndpoint
    private let undoID = UUID().uuidString
    init(endpoint: LocalEndpoint) { self.endpoint = endpoint }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func check(_ result: (Data, URLResponse)) throws -> Data {
        guard let response = result.1 as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
            let body = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any]
            throw ServiceError(code: body?["code"] as? String ?? "", pages: body?["pages"] as? Int,
                               errorDescription: body?["error"] as? String ?? "本地服务请求失败。")
        }
        return result.0
    }

    func data(_ path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        var request = try endpoint.request(path, method: method)
        if path == "/api/webdav/sync" || path.hasPrefix("/api/ai/test/") || path == "/api/translate-selection"
            || path.hasPrefix("/api/import/") || path == "/api/documents/resolve" {
            request.timeoutInterval = 600
        }
        if method != "GET", path.contains("/annotations") {
            request.setValue(undoID, forHTTPHeaderField: "X-NeoRead-Undo-Session")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try Self.check(await Self.session.data(for: request))
    }

    func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        try JSONDecoder().decode(type, from: await data(path))
    }

    @discardableResult
    func send<T: Encodable>(_ path: String, _ body: T, method: String = "POST") async throws -> Data {
        try await data(path, method: method, body: JSONEncoder().encode(body))
    }

    func upload(path: String, file: URL, contentType: String) async throws -> (Data, HTTPURLResponse) {
        var request = try endpoint.request(path, method: "POST")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 600
        let (data, response) = try await Self.session.upload(for: request, fromFile: file)
        guard let http = response as? HTTPURLResponse else { throw ReaderFailure("文件导入失败。") }
        return (data, http)
    }

    func cover(for id: String) async throws -> Data {
        guard ReaderLink.validID(id) else { throw ReaderFailure("无效的文档编号。") }
        let address = endpoint.url.appendingPathComponent("pub/\(endpoint.token)/\(id)/neoread-cover")
        return try Self.check(await Self.session.data(from: address))
    }

    func download(_ path: String, to destination: URL) async throws {
        let request = try endpoint.request(path)
        let (temporary, reply) = try await Self.session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw ReaderFailure("下载文件失败。") }
        try Task.checkCancellation()
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".ueoread-" + UUID().uuidString)
        try fm.copyItem(at: temporary, to: staging)
        defer { try? fm.removeItem(at: staging) }
        if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: staging) }
        else { try fm.moveItem(at: staging, to: destination) }
    }

    enum Diagnostic: String {
        case workspaceReady = "mac.workspace_ready"
        case documentFailed = "mac.document_failed"
        case typesettingFailed = "mac.typesetting_failed"
        case streamInterrupted = "mac.stream_interrupted"
        case saveFailed = "mac.save_failed"
    }

    /// The sidecar correlates each event with its own session ID and expires
    /// logs using the same policy as the rest of the reader.
    func record(_ event: Diagnostic, elapsed: Int? = nil) async {
        var value: Fields = ["level": .string(event == .workspaceReady ? "info" : "warn"),
                             "event": .string(event.rawValue)]
        if let elapsed { value["durationMs"] = .number(Double(max(0, elapsed))) }
        _ = try? await send("/api/diagnostics/events", value)
    }

    func figure(documentID: String, block: String) async throws -> Data {
        guard ReaderLink.validID(documentID),
              block.range(of: #"^(?:e-[0-9a-f]{32}|p[1-9][0-9]*-b[1-9][0-9]*)$"#, options: .regularExpression) != nil else {
            throw ReaderFailure("图片编号无效。")
        }
        let url = endpoint.url.appendingPathComponent("pub/\(endpoint.token)/\(documentID)/assets/\(block).png")
        return try Self.check(await Self.session.data(from: url))
    }

    /// Each server event is emitted as a name and a single JSON data line.
    /// A disconnected stream never implies that a model response completed.
    func events(_ path: String, receive: @MainActor (String, Data) throws -> Bool) async throws {
        var request = try endpoint.request(path)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 90
        let (bytes, response) = try await Self.session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType == "text/event-stream" else {
            throw ReaderFailure("无法订阅本地服务的更新。")
        }
        var name = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line.hasPrefix("event:") {
                name = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                let data = Data(line.dropFirst(5).utf8)
                guard data.count <= 64 * 1024 * 1024 else { throw ReaderFailure("本地更新过大。") }
                if try await !receive(name, data) { return }
                name = ""
            }
        }
        throw ReaderFailure("本地连接已中断。")
    }
}
