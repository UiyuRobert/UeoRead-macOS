import Foundation

/// Coalesce pending edits per document, and serialize requests even when
/// the active tab changes. Failed writes remain available for an explicit retry.
@MainActor
final class SaveQueue {
    typealias Write = () async throws -> Void
    private var latest = [String: Write]()
    private var timer: Task<Void, Never>?
    private var writer: Task<Void, Error>?
    var onError: ((String) -> Void)?
    var pending: Bool { !latest.isEmpty || writer != nil }

    func schedule(_ key: String, write: @escaping Write) {
        latest[key] = write
        if timer != nil || writer != nil { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            do { try await self.flush() }
            catch { self.onError?(error.localizedDescription) }
        }
    }

    func flush() async throws {
        timer?.cancel()
        timer = nil
        if let writer { return try await writer.value }
        if latest.isEmpty { return }
        let task = Task<Void, Error> {
            defer { self.writer = nil }
            while !self.latest.isEmpty {
                let batch = self.latest
                self.latest.removeAll(keepingCapacity: true)
                var failure: Error?
                for (key, operation) in batch {
                    do { try await operation() }
                    catch {
                        if self.latest[key] == nil {
                            self.latest[key] = operation
                            failure = error
                        }
                    }
                }
                if let failure { throw failure }
            }
        }
        writer = task
        try await task.value
    }
}
