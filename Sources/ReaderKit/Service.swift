import Foundation

@MainActor
final class ReaderService {
    private var child: Process?
    private var input: Pipe?
    private var output: Pipe?
    private var handshake = Data()
    private var waiter: CheckedContinuation<LocalAPI, Error>?
    private var deadline: Task<Void, Never>?
    private var stopping = false
    private(set) var didStart = false
    var unexpectedExit: (() -> Void)?

    static func environment(paths: LibraryPaths) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        let keys = ["HOME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "USER", "LOGNAME", "PATH", "TZ"]
        var env = inherited.filter { keys.contains($0.key) }
        env["NEOREAD_NODE"] = paths.node.path
        env["NEOREAD_AGENT"] = paths.resources.appendingPathComponent("agent/dist/main.mjs").path
        env["NEOREAD_PROCESSOR"] = paths.resources.appendingPathComponent("processor/main.mjs").path
        env["ORT_DISABLE_TELEMETRY"] = "1"
        return env
    }

    func start(paths: LibraryPaths, library: URL, session: String, connector: Bool,
               network: [String: String]) async throws -> LocalAPI {
        guard child == nil else { throw ReaderFailure("本地服务已经启动。") }
        let task = Process()
        task.executableURL = paths.server
        task.arguments = [
            "--port", "0", "--data", library.path, "--web", paths.web.path,
            "--logs", paths.logs.path, "--session", session,
            "--desktop-runtime", "--shutdown-on-stdin",
            "--cite-plugins", paths.resources.appendingPathComponent("cite-plugins").path,
            "--cite-credential", paths.profile.appendingPathComponent("cite-credential").path,
        ] + (connector ? [] : ["--connector=false"])
        task.environment = Self.environment(paths: paths)
        let stdin = Pipe(), stdout = Pipe()
        task.standardInput = stdin
        task.standardOutput = stdout
        // The Go process writes structured, redacted diagnostics itself.
        task.standardError = FileHandle.nullDevice
        input = stdin
        output = stdout
        child = task
        stopping = false
        handshake.removeAll()
        task.terminationHandler = { [weak self] process in
            Task { @MainActor in self?.finished(process) }
        }
        stdout.fileHandleForReading.readabilityHandler = { [weak self] stream in
            let bytes = stream.availableData
            if bytes.isEmpty { stream.readabilityHandler = nil }
            Task { @MainActor in self?.received(bytes, from: task) }
        }
        let api: LocalAPI = try await withCheckedThrowingContinuation { continuation in
            waiter = continuation
            do {
                try task.run()
                deadline = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(20))
                    guard !Task.isCancelled, let self, self.child === task, self.waiter != nil else { return }
                    self.reject("本地服务启动超时。")
                }
            } catch {
                child = nil
                reject("无法运行本地服务，请检查应用安装。")
            }
        }
        do {
            try await api.send("/api/desktop-runtime/network", network)
            guard child === task, task.isRunning, !stopping else { throw CancellationError() }
            didStart = true
            return api
        } catch {
            try? await stop()
            throw error
        }
    }

    private func received(_ bytes: Data, from task: Process) {
        guard task === child, let waiter else { return }
        guard !bytes.isEmpty, handshake.count + bytes.count <= 4096 else {
            reject("本地服务未能启动，请确认书库没有被其他程序占用。")
            return
        }
        handshake.append(bytes)
        guard let end = handshake.firstIndex(of: 10) else { return }
        do {
            let endpoint = try LocalEndpoint.parse(handshake.prefix(upTo: end))
            handshake.removeAll()
            self.waiter = nil
            deadline?.cancel()
            waiter.resume(returning: LocalAPI(endpoint: endpoint))
        } catch {
            reject("本地服务握手失败。")
        }
    }

    private func reject(_ message: String) {
        deadline?.cancel()
        handshake.removeAll()
        waiter?.resume(throwing: ReaderFailure(message))
        waiter = nil
        try? input?.fileHandleForWriting.close()
        output?.fileHandleForReading.readabilityHandler = nil
    }

    private func finished(_ task: Process) {
        guard child === task else { return }
        let report = didStart && !stopping
        didStart = false
        child = nil
        reject("本地服务已退出，请检查书库位置和访问权限。")
        output = nil
        input = nil
        if report { unexpectedExit?() }
    }

    func stop() async throws {
        guard let task = child else { return }
        stopping = true
        // Closing the pipe also handles a crashed or force-quit parent.
        try? input?.fileHandleForWriting.close()
        let clock = ContinuousClock()
        let until = clock.now.advanced(by: .seconds(30))
        while task.isRunning && clock.now < until {
            try await Task.sleep(for: .milliseconds(40))
        }
        guard !task.isRunning else { throw ReaderFailure("本地服务仍在保存数据，请稍后再试。") }
        finished(task)
        if task.terminationStatus != 0 { throw ReaderFailure("本地服务未正常停止。") }
    }
}
