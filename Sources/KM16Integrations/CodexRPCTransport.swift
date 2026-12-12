import Foundation
import Darwin

@MainActor
public protocol DeckTransport: AnyObject {
    var onMessage: ((JSONValue) -> Void)? { get set }
    var onClose: ((String) -> Void)? { get set }
    func start(executable: String, directory: String) throws
    func request(_ method: String, params: JSONValue) async throws -> JSONValue
    func notify(_ method: String, params: JSONValue) throws
    func respond(id: JSONValue, result: JSONValue) throws
    func reject(id: JSONValue, message: String) throws
    func stop()
}

/// Bytes read from Codex's stdout that the main-actor reader has not decoded yet.
private final class UnreadByteCount: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = 0
    func add(_ count: Int) -> Int { lock.lock(); defer { lock.unlock() }; bytes += count; return bytes }
    func remove(_ count: Int) { lock.lock(); bytes -= count; lock.unlock() }
}

@MainActor
public final class CodexRPCTransport: DeckTransport {
    /// Unread output allowed to queue while the main actor is busy: eight maximum-size frames.
    /// Limiting chunks instead of bytes dropped the connection during bursts of small deltas.
    static let maximumUnreadBytes = 16 * 1_024 * 1_024
    static let maximumUnreadChunks = 65_536
    public var onMessage: ((JSONValue) -> Void)?
    public var onClose: ((String) -> Void)?
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var errorOutput: FileHandle?
    private var decoder = JSONLineDecoder()
    private var nextID = 0
    private var generation = UUID()
    private struct PendingRequest {
        let continuation: CheckedContinuation<JSONValue, Error>
        let timeout: Task<Void, Never>
    }
    private var pending: [String: PendingRequest] = [:]
    private let arguments: [String]
    private let requestTimeout: Duration
    private let writer = DispatchQueue(label: "km16.codex.writer")
    private var readerTask: Task<Void, Never>?
    public init(arguments: [String] = ["app-server", "--listen", "stdio://"], requestTimeout: Duration = .seconds(30)) {
        self.arguments = arguments; self.requestTimeout = requestTimeout
    }

    public func start(executable: String, directory: String) throws {
        stop()
        guard executable.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: executable) else { throw IntegrationError.message("Codex executable must be an installed absolute path.") }
        let task = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        // A write to an exited Codex must fail with EPIPE, not end the whole app with SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.currentDirectoryURL = URL(fileURLWithPath: directory)
        task.standardInput = stdin; task.standardOutput = stdout; task.standardError = stderr
        let token = UUID(); generation = token; decoder = JSONLineDecoder()
        input = stdin.fileHandleForWriting; output = stdout.fileHandleForReading; errorOutput = stderr.fileHandleForReading
        // The chunk cap only bounds per-chunk overhead; the byte cap is the limit that matters.
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(Self.maximumUnreadChunks))
        let unread = UnreadByteCount(), unreadLimit = Self.maximumUnreadBytes
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            // At EOF the handle stays readable and would call this in a loop.
            if data.isEmpty { handle.readabilityHandler = nil; continuation.finish(); return }
            guard unread.add(data.count) <= unreadLimit else { continuation.finish(); return }
            if case .dropped = continuation.yield(data) { continuation.finish() }
        }
        readerTask = Task { [weak self] in
            for await data in stream {
                unread.remove(data.count)
                guard let self, self.generation == token else { return }
                do { for message in try self.decoder.append(data) { self.receive(message) } }
                catch { self.fail(error.localizedDescription); return }
            }
            guard let self, self.generation == token else { return }
            // End of output usually means Codex is exiting: wait briefly so the reason names its status.
            for _ in 0..<25 where self.generation == token && self.process?.isRunning == true {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard self.generation == token else { return }
            if let process = self.process, !process.isRunning { self.fail("Codex exited (\(process.terminationStatus)).") }
            else { self.fail("Codex stream closed or exceeded the pending-input limit.") }
        }
        // Drain stderr without collecting potentially sensitive account/configuration diagnostics.
        stderr.fileHandleForReading.readabilityHandler = { handle in if handle.availableData.isEmpty { handle.readabilityHandler = nil } }
        task.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { @MainActor [weak self] in
                // Replies Codex wrote before exiting may still be queued: the reader decodes them and
                // reports the exit at end of output. Report it here only if output stays open (a child holds it).
                for _ in 0..<50 {
                    try? await Task.sleep(for: .milliseconds(20))
                    guard self?.generation == token else { return }
                }
                guard let self, self.generation == token else { return }
                self.fail("Codex exited (\(status)).")
            }
        }
        process = task
        do { try task.run() } catch { stop(); throw error }
    }
    public func request(_ method: String, params: JSONValue) async throws -> JSONValue {
        try Task.checkCancellation()
        guard pending.count < 64 else { throw IntegrationError.message("Too many pending Codex requests.") }
        nextID += 1
        let id = JSONValue.number(Double(nextID)), key = id.idKey!
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self, requestTimeout] in
                    do { try await Task.sleep(for: requestTimeout) } catch { return }
                    self?.complete(key, with: .failure(IntegrationError.message("Codex request timed out: \(method).")))
                }
                pending[key] = PendingRequest(continuation: continuation, timeout: timeout)
                do { try send(.object(["id": id, "method": .string(method), "params": params])) }
                catch { complete(key, with: .failure(error)) }
            }
        } onCancel: { Task { @MainActor [weak self] in self?.complete(key, with: .failure(CancellationError())) } }
    }
    public func notify(_ method: String, params: JSONValue) throws { try send(.object(["method": .string(method), "params": params])) }
    public func respond(id: JSONValue, result: JSONValue) throws { try send(.object(["id": id, "result": result])) }
    public func reject(id: JSONValue, message: String) throws { try send(.object(["id": id, "error": .object(["code": .number(-32601), "message": .string(message)])])) }
    private func send(_ message: JSONValue) throws {
        guard let input, process?.isRunning == true else { throw IntegrationError.message("Connect to Codex first.") }
        var data = try JSONEncoder().encode(message); data.append(10)
        guard data.count <= 2_000_000 else { throw IntegrationError.message("Outgoing Codex request is too large.") }
        let bytes = data, token = generation
        writer.async { [weak self] in
            do { try input.write(contentsOf: bytes) }
            catch {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token else { return }
                    self.fail("Codex write failed: \(message)")
                }
            }
        }
    }
    private func receive(_ message: JSONValue) {
        if message["method"].string != nil { onMessage?(message); return }
        guard let key = message["id"].idKey else { return }
        if message["error"] != .null { complete(key, with: .failure(IntegrationError.message(message["error"]["message"].string ?? "Codex request failed."))) }
        else { complete(key, with: .success(message["result"])) }
    }
    private func complete(_ key: String, with result: Result<JSONValue, Error>) {
        guard let request = pending.removeValue(forKey: key) else { return }
        request.timeout.cancel()
        request.continuation.resume(with: result)
    }
    private func fail(_ reason: String) { stop(); onClose?(reason) }
    public func stop() {
        generation = UUID()
        readerTask?.cancel(); readerTask = nil
        output?.readabilityHandler = nil; errorOutput?.readabilityHandler = nil
        try? input?.close(); try? output?.close(); try? errorOutput?.close()
        input = nil; output = nil; errorOutput = nil
        if let task = process, task.isRunning {
            task.terminate()
            Task { try? await Task.sleep(for: .seconds(1)); if task.isRunning { kill(task.processIdentifier, SIGKILL) } }
        }
        process = nil
        let requests = pending; pending.removeAll()
        for request in requests.values {
            request.timeout.cancel()
            request.continuation.resume(throwing: IntegrationError.message("Codex connection closed."))
        }
    }
}
