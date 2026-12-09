import Foundation
import Darwin

/// Holds a private sudo terminal, rather than retaining an administrator password.
/// Requests are serial and remain ordinary-user bridge processes. Closing this
/// object closes the terminal and revokes its sudo timestamp.
public final class AdministratorSession: @unchecked Sendable {
    private static let actions: Set<String> = ["clean-preview", "clean-run", "apps", "uninstall-preview", "uninstall-run", "uninstall-batch-preview", "uninstall-batch-run", "maintenance-preview", "maintenance-run", "maintenance-diagnostics", "maintenance-detach", "purge-scan", "purge-run", "installer-scan", "installer-run", "touchid-run", "analyze-read"]
    public static func supports(_ action: String) -> Bool { actions.contains(action) }
    private let root: URL
    private let lock = NSLock()
    private var process: Process?
    private var writer: FileHandle?
    private var reader: FileHandle?
    private var directory: URL?
    private var ready = false
    private var running = false
    private var generation = UUID()
    private let closing = DispatchGroup()
    private let requests = DispatchGroup()

    public init(root: URL) { self.root = root }
    deinit { stop() }

    public var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return ready && process?.isRunning == true
    }

    public func authorize(_ password: Data) async throws {
        guard password.count > 1, password.count <= 4096, password.last == 10,
              !password.dropLast().contains(10), !password.contains(0) else {
            throw EngineError.failed("无效的管理员认证输入。")
        }
        try Task.checkCancellation()
        stop()
        let epoch = UUID()
        lock.withLock { generation = epoch }
        try await withTaskCancellationHandler {
            do { try await Task.detached(priority: .userInitiated) { try self.start(password, epoch: epoch) }.value }
            catch { try Task.checkCancellation(); throw error }
            try Task.checkCancellation()
        } onCancel: { self.stop(ifGeneration: epoch) }
    }

    private func start(_ password: Data, epoch: UUID) throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("mole-admin-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let input = Pipe(), output = Pipe()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let job = Process()
        job.executableURL = root.appendingPathComponent("process-group")
        job.arguments = ["--session-tty", "/bin/bash", root.appendingPathComponent("gui-admin-session.sh").path, root.path, folder.path]
        job.standardInput = input
        job.standardOutput = output
        job.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        for key in ["BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS"] { environment.removeValue(forKey: key) }
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        job.environment = environment
        lock.lock()
        guard generation == epoch else { lock.unlock(); try? fm.removeItem(at: folder); throw CancellationError() }
        process = job; writer = input.fileHandleForWriting; reader = output.fileHandleForReading; directory = folder
        do { try job.run() }
        catch {
            process = nil; writer = nil; reader = nil; directory = nil
            lock.unlock()
            try? fm.removeItem(at: folder)
            throw error
        }
        lock.unlock()
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        let deadline = DispatchWorkItem { [weak self] in self?.stop(ifGeneration: epoch) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: deadline)
        defer { deadline.cancel() }
        do {
            try input.fileHandleForWriting.write(contentsOf: password)
            guard try Self.readLine(output.fileHandleForReading) == "READY" else {
                throw EngineError.failed("管理员认证未通过。请检查密码后重试。")
            }
            lock.lock()
            let current = generation == epoch && job.isRunning
            if current { ready = true }
            lock.unlock()
            guard current else { throw CancellationError() }
        } catch {
            stop(ifGeneration: epoch)
            throw error
        }
    }

    public func run(_ action: String, arguments: [String], environment: [String: String], timeout: TimeInterval) async throws -> CommandResult {
        guard Self.supports(action), action != "analyze-read", arguments.count <= 200 else { throw EngineError.failed("此操作不支持管理员会话。") }
        let ticket = SessionRequestTicket()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try self.perform(action, arguments: arguments, environment: environment, timeout: timeout, ticket: ticket)
            }.value
        } onCancel: { ticket.stop() }
    }

    public func analysisLines(_ url: URL?, fresh: Bool) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(3)) { continuation in
            let ticket = SessionRequestTicket()
            continuation.onTermination = { _ in ticket.stop() }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try self.perform("analyze-read", arguments: [fresh ? "fresh" : "cached"] + (url.map { [$0.path] } ?? []),
                        environment: [:], timeout: 3600, ticket: ticket, onLine: { continuation.yield($0) })
                    guard result.exitCode == 0 else { throw EngineError.failed(result.combinedText) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
        }
    }

    private func perform(_ action: String, arguments: [String], environment: [String: String], timeout: TimeInterval, ticket: SessionRequestTicket, onLine: (@Sendable (Data) -> Void)? = nil) throws -> CommandResult {
        let enqueued = Date()
        lock.lock()
        while running && ready {
            lock.unlock()
            try ticket.check()
            guard Date().timeIntervalSince(enqueued) < timeout else { throw EngineError.timedOut }
            usleep(10000)
            lock.lock()
        }
        guard ready, process?.isRunning == true, !running, let folder = directory, let writer, let reader else {
            lock.unlock()
            throw EngineError.failed("管理员会话已结束，请在权限设置中重新授权。")
        }
        running = true
        requests.enter()
        let epoch = generation
        lock.unlock()
        defer { lock.lock(); if generation == epoch { running = false }; lock.unlock(); requests.leave() }
        try ticket.check()
        let id = UUID().uuidString
        let work = folder.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let stream: SessionLineReader?
        if let onLine {
            stream = try SessionLineReader(url: work.appendingPathComponent("stdout"), onLine: onLine, stop: { ticket.stop() })
        } else { stream = nil }
        defer { try? stream?.finish() }
        let fields = [action, environment["LIUBAI_EXTERNAL"] ?? "", environment["LIUBAI_DEBUG"] ?? "0",
                      environment["LIUBAI_UNINSTALL_MODE"] ?? "trash", String(arguments.count)] + arguments
        guard fields.allSatisfy({ !$0.contains("\0") }) else { throw EngineError.failed("无效的进程参数。") }
        let request = Data((fields.joined(separator: "\0") + "\0").utf8)
        guard request.count <= 1024 * 1024 else { throw EngineError.outputTooLarge }
        let requestURL = work.appendingPathComponent("request")
        try request.write(to: requestURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: requestURL.path)
        let deadline = DispatchWorkItem { ticket.stop(timeout: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + max(0, timeout - Date().timeIntervalSince(enqueued)), execute: deadline)
        defer { deadline.cancel() }
        var completed = false
        do {
            try writer.write(contentsOf: Data((id + "\n").utf8))
            let start = try Self.readLine(reader).split(separator: " ")
            if start.count == 2, start[0] == "EXPIRED", start[1] == id {
                throw EngineError.failed("管理员授权已失效，请重新授权。")
            }
            guard start.count == 3, start[0] == "START", start[1] == id, let pid = Int32(start[2]), pid > 1 else {
                throw EngineError.failed("管理员会话通信中断。")
            }
            ticket.attach(pid)
            let end = try Self.readLine(reader).split(separator: " ")
            guard end.count == 3, end[0] == "END", end[1] == id, let code = Int32(end[2]) else {
                throw EngineError.failed("管理员会话通信中断。")
            }
            completed = true
            ticket.finish()
            try stream?.finish()
            do { try ticket.check() }
            catch {
                let result = CommandResult(output: stream == nil ? Self.readOutput(work.appendingPathComponent("stdout"), tail: true) : Data(),
                    diagnostics: String(decoding: Self.readOutput(work.appendingPathComponent("stderr"), tail: true), as: UTF8.self), exitCode: code)
                throw EngineInterruption(wasCancelled: error is CancellationError, result: result)
            }
            let output = stream == nil ? Self.readOutput(work.appendingPathComponent("stdout")) : Data()
            let diagnostics = Self.readOutput(work.appendingPathComponent("stderr"))
            guard output.count + diagnostics.count <= 32 * 1024 * 1024 else { throw EngineError.outputTooLarge }
            let result = CommandResult(output: output, diagnostics: DisplayFormat.stripTerminalCodes(String(decoding: diagnostics, as: UTF8.self)), exitCode: code)
            if code == 77 { stop(ifGeneration: epoch) }
            return result
        } catch {
            if !completed {
                var interruption: Error?
                do { try ticket.check() } catch { interruption = error }
                ticket.stop(); ticket.finish()
                let partial = CommandResult(output: Self.readOutput(work.appendingPathComponent("stdout"), tail: true),
                    diagnostics: String(decoding: Self.readOutput(work.appendingPathComponent("stderr"), tail: true), as: UTF8.self), exitCode: -1)
                stop(ifGeneration: epoch)
                if let interruption {
                    if !partial.combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw EngineInterruption(wasCancelled: interruption is CancellationError, result: partial)
                    }
                    throw interruption
                }
                if !partial.combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw EngineError.failed(error.localizedDescription + "\n\n" + partial.combinedText)
                }
            }
            throw error
        }
    }

    public func stop() { stop(ifGeneration: nil) }
    public func stopAndWait() async {
        stop()
        await withCheckedContinuation { continuation in
            closing.notify(queue: .global(qos: .userInitiated)) { continuation.resume() }
        }
    }
    private func stop(ifGeneration expected: UUID?) {
        lock.lock()
        if let expected, expected != generation { lock.unlock(); return }
        let old = process, input = writer, output = reader, folder = directory
        let mustWait = old?.isRunning == true
        let needsCleanup = old != nil || folder != nil || output != nil
        if needsCleanup { closing.enter() }
        process = nil; writer = nil; reader = nil; directory = nil; ready = false; running = false; generation = UUID()
        lock.unlock()
        try? input?.close()
        if needsCleanup {
            if let old, mustWait {
                let pid = old.processIdentifier
                kill(pid, SIGTERM)
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                    if old.isRunning { kill(pid, SIGKILL) }
                }
            }
            let closing = closing
            let requests = requests
            DispatchQueue.global(qos: .userInitiated).async {
                defer { closing.leave() }
                old?.waitUntilExit()
                requests.wait()
                try? output?.close()
                if let folder { try? FileManager.default.removeItem(at: folder) }
            }
        } else {
            try? output?.close()
            if let folder { try? FileManager.default.removeItem(at: folder) }
        }
    }

    private static func readLine(_ handle: FileHandle) throws -> String {
        var data = Data()
        while let byte = try handle.read(upToCount: 1), !byte.isEmpty {
            if byte[0] == 10 { return String(decoding: data, as: UTF8.self) }
            data.append(byte)
            guard data.count <= 256 else { break }
        }
        throw EngineError.failed("管理员会话已断开，请重新授权。")
    }

    private static func readOutput(_ url: URL, tail: Bool = false) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        let limit = tail ? 128 * 1024 : 32 * 1024 * 1024 + 1
        if tail, let size = try? handle.seekToEnd() { try? handle.seek(toOffset: size > UInt64(limit) ? size - UInt64(limit) : 0) }
        return (try? handle.read(upToCount: limit)) ?? Data()
    }
}

/// A FIFO gives the analyzer bounded, live output without a root-owned log or
/// accumulating the entire scan on disk. Only complete NDJSON frames are sent.
private final class SessionLineReader: @unchecked Sendable {
    private let lock = NSLock()
    private let group = DispatchGroup()
    private var completed = false
    private var failure: Error?
    private var descriptor: Int32

    init(url: URL, onLine: @escaping @Sendable (Data) -> Void, stop: @escaping @Sendable () -> Void) throws {
        guard mkfifo(url.path, 0o600) == 0 else { throw EngineError.failed("无法建立分析输出通道。") }
        descriptor = open(url.path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw EngineError.failed("无法打开分析输出通道。") }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { self.group.leave() }
            var bytes = [UInt8](repeating: 0, count: 65536)
            var buffer = Data()
            while true {
                let count = bytes.withUnsafeMutableBytes { read(self.descriptor, $0.baseAddress, $0.count) }
                if count > 0 {
                    buffer.append(contentsOf: bytes.prefix(count))
                    if buffer.count >= 4 * 1024 * 1024 {
                        self.lock.withLock { self.failure = EngineError.outputTooLarge }
                        stop(); return
                    }
                    while let newline = buffer.firstIndex(of: 10) {
                        let frame = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                        if !frame.isEmpty { onLine(frame) }
                    }
                } else {
                    if count < 0 && errno != EAGAIN && errno != EINTR {
                        self.lock.withLock { self.failure = EngineError.failed("分析输出通道已中断。") }
                        stop(); return
                    }
                    if self.lock.withLock({ self.completed }) { return }
                    usleep(10000)
                }
            }
        }
    }
    func finish() throws {
        lock.withLock { completed = true }
        group.wait()
        lock.lock()
        let fd = descriptor; descriptor = -1
        let error = failure
        lock.unlock()
        if fd >= 0 { close(fd) }
        if let error { throw error }
    }
}

private final class SessionRequestTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: Int32?
    private var cancelled = false
    private var expired = false
    func attach(_ pid: Int32) {
        lock.lock(); self.pid = pid; let stopNow = cancelled; lock.unlock()
        if stopNow { terminate(pid) }
    }
    func finish() { lock.lock(); pid = nil; lock.unlock() }
    func stop(timeout: Bool = false) {
        lock.lock(); cancelled = true; expired = timeout; let current = pid; lock.unlock()
        if let current { terminate(current) }
    }
    private func terminate(_ pid: Int32) {
        // This PID is the worker supervisor. It owns descendant teardown.
        kill(pid, SIGTERM)
    }
    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if expired { throw EngineError.timedOut }
        if cancelled { throw CancellationError() }
    }
}
