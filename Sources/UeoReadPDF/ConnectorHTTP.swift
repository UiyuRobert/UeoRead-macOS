import Foundation
import Network
import Security
import Darwin

struct ConnectorRequest {
    static let origin = "chrome-extension://acakmaiiopmmdbmoojnipcpnapdfkiii"
    static let maxHeader = 32768
    enum Action { case preflight, status, session, labels, upload }
    let action: Action
    let length: Int
    let type: String
    let expectContinue: Bool

    init(head: Data, port: UInt16, secret: String) throws {
        guard head.count <= Self.maxHeader, let value = String(data: head, encoding: .utf8) else {
            throw ImportFailure.malformed
        }
        let lines = value.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count == 3, parts[2] == "HTTP/1.1" else { throw ImportFailure.malformed }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw ImportFailure.malformed }
            let key = line[..<colon].lowercased()
            guard key.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  fields[key] == nil else { throw ImportFailure.malformed }
            fields[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let method = parts[0], path = parts[1]
        let origin = fields["origin"]
        // Extension GET requests may omit Origin. They must still carry the current bearer.
        guard fields["host"] == "127.0.0.1:\(port)",
              origin == Self.origin || (origin == nil && method == "GET" && path == "/v1/labels")
        else { throw ImportFailure(403, "请使用 UeoRead Connector 商店版。") }
        guard fields["transfer-encoding"] == nil, fields["content-encoding"] == nil,
              let n = Int(fields["content-length"] ?? "0"), n >= 0 else { throw ImportFailure.malformed }
        guard n <= ConnectorForm.maxBody else { throw ImportFailure.tooLarge }
        length = n
        type = fields["content-type"] ?? ""
        expectContinue = fields["expect"]?.lowercased() == "100-continue"
        if method == "OPTIONS" {
            guard ["/v1/session", "/v1/status", "/v1/labels", "/v1/import"].contains(path) else { throw ImportFailure.malformed }
            action = .preflight
        } else if method == "POST" && path == "/v1/session" {
            action = .session
        } else if method == "GET" && path == "/v1/status" {
            action = .status
        } else {
            guard !secret.isEmpty, fields["authorization"] == "Bearer " + secret else {
                throw ImportFailure(401, "请重新打开扩展以连接阅读器。")
            }
            if method == "GET" && path == "/v1/labels" { action = .labels }
            else if method == "POST" && path == "/v1/import" {
                guard n > 0, type.lowercased().hasPrefix("multipart/form-data;") else { throw ImportFailure.malformed }
                action = .upload
            } else { throw ImportFailure(404, "未知的收录操作。") }
        }
        if action != .upload && length != 0 { throw ImportFailure.malformed }
    }
}

struct ConnectorReply {
    let status: Int
    let json: [String: Any]

    init(_ status: Int, _ json: [String: Any]) {
        self.status = status
        self.json = json
    }

    init(error: Error) {
        let failure = error as? ImportFailure ?? ImportFailure(500, "收录失败，请检查存储空间和文件权限。")
        status = failure.status
        var body: [String: Any] = ["error": failure.message]
        if let count = failure.pages { body["code"] = "large-paper"; body["pages"] = count }
        json = body
    }

    var data: Data {
        let body = status == 204 ? Data() : (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        let headers = [
            "HTTP/1.1 \(status) \(status < 400 ? "OK" : "Error")",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(body.count)",
            "Connection: close",
            "Cache-Control: no-store",
            "X-Content-Type-Options: nosniff",
            "Access-Control-Allow-Origin: \(ConnectorRequest.origin)",
            "Access-Control-Allow-Methods: GET, POST, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type, Authorization",
            "Access-Control-Allow-Private-Network: true",
            "Vary: Origin", "", ""
        ]
        return Data(headers.joined(separator: "\r\n").utf8) + body
    }
}

// Every state mutation, including imports, runs on one private serial queue.
final class ConnectorServer {
    enum State: Equatable {
        case starting, listening(UInt16), occupied, failed, disabled
    }
    private let queue = DispatchQueue(label: "org.ueoread.pdf.connector", qos: .userInitiated)
    private let storage: ConnectorStore
    private let port: UInt16
    private let status: (State) -> Void
    private let change: ([SavedPaper]) -> Void
    private var listener: NWListener?
    private var peers = [UUID: ConnectorPeer]()

    init(root: URL, port: UInt16 = 17841, status: @escaping (State) -> Void, change: @escaping ([SavedPaper]) -> Void) {
        storage = ConnectorStore(root: root)
        self.port = port
        self.status = status
        self.change = change
    }

    func start(enabled: Bool = true) {
        queue.async { [self] in
            shutDown()
            do {
                try storage.load()
                change(storage.papers)
                guard enabled else { status(.disabled); return }
                status(.starting)
                var random = [UInt8](repeating: 0, count: 32)
                guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
                    status(.failed)
                    return
                }
                let secret = Data(random).base64EncodedString()
                let parameters = NWParameters.tcp
                parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
                let service = try NWListener(using: parameters)
                listener = service
                service.stateUpdateHandler = { [weak self, weak service] state in
                    guard let self, let service, self.listener === service else { return }
                    switch state {
                    case .ready:
                        if let bound = service.port { self.status(.listening(bound.rawValue)) }
                    case .failed(let error), .waiting(let error):
                        self.shutDown()
                        self.status(error == .posix(.EADDRINUSE) ? .occupied : .failed)
                    default: break
                    }
                }
                service.newConnectionHandler = { [weak self, weak service] socket in
                    guard let self, let service, self.listener === service, let bound = service.port,
                          case .hostPort(.ipv4(let ip), _) = socket.endpoint, ip.rawValue == IPv4Address.loopback.rawValue,
                          self.peers.count < 12 else { socket.cancel(); return }
                    let peer = ConnectorPeer(socket: socket, port: bound.rawValue, secret: secret)
                    let id = UUID()
                    self.peers[id] = peer
                    peer.begin(queue: self.queue, handle: { [weak self] request, data in
                        guard let self else { throw ImportFailure.malformed }
                        switch request.action {
                        case .preflight: return ConnectorReply(204, [:])
                        case .status: return ConnectorReply(200, ["running": true])
                        case .session: return ConnectorReply(200, ["secret": secret])
                        case .labels: return ConnectorReply(200, self.storage.labels())
                        case .upload:
                            let form = try ConnectorForm(type: request.type, body: data)
                            let result = try self.storage.save(form)
                            self.change(self.storage.papers)
                            let warnings = result.duplicate ? ["相同 PDF 已收录，已合并分类和标签。"] : []
                            return ConnectorReply(result.duplicate ? 200 : 201,
                                ["document": ["id": result.paper.id, "title": result.paper.title], "warnings": warnings])
                        }
                    }, done: { [weak self] in self?.peers[id] = nil })
                }
                service.start(queue: queue)
            } catch { status(.failed) }
        }
    }

    func remove(_ record: SavedPaper, finished: @escaping (Bool) -> Void) {
        queue.async { [self] in
            do {
                try storage.trash(record)
                change(storage.papers)
                finished(true)
            } catch { finished(false) }
        }
    }

    func stop() { queue.async { [self] in shutDown(); status(.disabled) } }

    private func shutDown() {
        listener?.cancel()
        listener = nil
        let existing = Array(peers.values)
        peers.removeAll()
        for peer in existing { peer.cancel() }
    }
}

// One bounded request per connection. Authenticate before allocating an upload file.
private final class ConnectorPeer {
    private let socket: NWConnection
    private let port: UInt16
    private let secret: String
    private var buffer = Data()
    private var head: ConnectorRequest?
    private var file: FileHandle?
    private var received = 0
    private var timer: DispatchSourceTimer?
    private var respond: ((ConnectorRequest, Data) throws -> ConnectorReply)?
    private var finish: (() -> Void)?
    private var closed = false
    private var replying = false

    init(socket: NWConnection, port: UInt16, secret: String) {
        self.socket = socket
        self.port = port
        self.secret = secret
    }

    func begin(queue: DispatchQueue, handle: @escaping (ConnectorRequest, Data) throws -> ConnectorReply, done: @escaping () -> Void) {
        respond = handle
        finish = done
        let deadline = DispatchSource.makeTimerSource(queue: queue)
        deadline.schedule(deadline: .now() + 10)
        deadline.setEventHandler { [weak self] in self?.cancel() }
        deadline.resume()
        timer = deadline
        socket.start(queue: queue)
        read()
    }

    func cancel() {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        socket.cancel()
        try? file?.close()
        finish?()
    }

    private func read() {
        socket.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            do {
                if let data { try self.accept(data) }
                if self.replying { return }
                if complete || error != nil { self.cancel() }
                else { self.read() }
            } catch { self.send(ConnectorReply(error: error)) }
        }
    }

    private func accept(_ chunk: Data) throws {
        var data = chunk
        if head == nil {
            buffer.append(chunk)
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > ConnectorRequest.maxHeader { throw ImportFailure.malformed }
                return
            }
            let request = try ConnectorRequest(head: buffer[..<end.lowerBound], port: port, secret: secret)
            head = request
            data = buffer[end.upperBound...]
            buffer = Data()
            if request.length > 0 {
                // Unlink immediately: even a crash cannot leave a named upload with the
                // user's full page capture, signed source URL or unvalidated PDF on disk.
                var template = FileManager.default.temporaryDirectory.appendingPathComponent("UeoRead-XXXXXX").path.utf8CString
                let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
                guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
                file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                guard template.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) == 0 else {
                    throw CocoaError(.fileWriteUnknown)
                }
                timer?.schedule(deadline: .now() + 120)
                if request.expectContinue {
                    socket.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                }
            }
        }
        guard let head, let respond, data.count <= head.length - received else { throw ImportFailure.malformed }
        if !data.isEmpty { try file?.write(contentsOf: data) }
        received += data.count
        if received == head.length {
            var body = Data()
            if let file {
                guard let pointer = mmap(nil, received, PROT_READ, MAP_PRIVATE, file.fileDescriptor, 0),
                      pointer != MAP_FAILED else { throw CocoaError(.fileReadUnknown) }
                body = Data(bytesNoCopy: pointer, count: received, deallocator: .unmap)
                try file.close()
                self.file = nil
            }
            send(try respond(head, body))
        }
    }

    private func send(_ response: ConnectorReply) {
        guard !replying else { return }
        replying = true
        socket.send(content: response.data, completion: .contentProcessed { [weak self] _ in self?.cancel() })
    }
}
