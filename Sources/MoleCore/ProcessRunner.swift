import Foundation
import Darwin

public struct CommandResult: Sendable {
    public let output: Data
    public let diagnostics: String
    public let exitCode: Int32
    public init(output: Data, diagnostics: String, exitCode: Int32) { self.output = output; self.diagnostics = diagnostics; self.exitCode = exitCode }
    public var text: String { DisplayFormat.stripTerminalCodes(String(decoding: output, as: UTF8.self)) }
    public var combinedText: String { text + (diagnostics.isEmpty ? "" : "\n" + diagnostics) }
}

public struct EngineInterruption: LocalizedError, Sendable {
    public let wasCancelled: Bool
    public let result: CommandResult
    public var errorDescription: String? {
        wasCancelled ? "操作已取消。" : "操作超时，已停止。"
    }
}

public enum EngineError: LocalizedError {
    case missingResource(String)
    case failed(String)
    case timedOut
    case outputTooLarge
    case invalidPreview
    public var errorDescription: String? {
        switch self {
        case .missingResource(let name): return "应用缺少内置组件 \(name)，请重新构建或安装完整应用。"
        case .failed(let text): return text.isEmpty ? "操作未能完成，请查看操作记录。" : text
        case .timedOut: return "这次操作耗时过长，已停止。可以选择更小的文件夹后重试。"
        case .outputTooLarge: return "扫描结果过大，请选择更小的文件夹。"
        case .invalidPreview: return "预览已失效，请重新扫描后再执行。"
        }
    }
}

public final class ProcessScope: @unchecked Sendable {
    private let lock = NSLock()
    private let group = DispatchGroup()
    private var tickets = [ObjectIdentifier: ProcessTicket]()
    private var closed = false
    public init() {}
    fileprivate func register(_ ticket: ProcessTicket) throws {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { throw CancellationError() }
        tickets[ObjectIdentifier(ticket)] = ticket; group.enter()
    }
    fileprivate func finished(_ ticket: ProcessTicket) {
        lock.lock(); let removed = tickets.removeValue(forKey: ObjectIdentifier(ticket)); lock.unlock()
        if removed != nil { group.leave() }
    }
    public func cancelAll() {
        lock.lock(); closed = true; let current = Array(tickets.values); lock.unlock()
        for ticket in current { ticket.stop() }
    }
    public func waitUntilIdle() async {
        await withCheckedContinuation { continuation in
            group.notify(queue: .global(qos: .userInitiated)) { continuation.resume() }
        }
    }
    public var activeCount: Int { lock.lock(); defer { lock.unlock() }; return tickets.count }
}

fileprivate final class ProcessTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var expired = false

    func launch(_ process: Process) throws {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { throw CancellationError() }
        self.process = process
        try process.run()
    }

    func stop(timeout: Bool = false) {
        lock.lock()
        guard let process, process.isRunning else {
            if !timeout { cancelled = true }
            lock.unlock(); return
        }
        cancelled = true
        expired = timeout
        let pid = process.processIdentifier
        lock.unlock()
        // Let the native supervisor stop/reap its tree before it exits.
        // Killing the whole group first would orphan separate child groups.
        kill(pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            // The Process still reserves this PID while it is running.
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if expired { throw EngineError.timedOut }
        if cancelled { throw CancellationError() }
    }
}

public struct ProcessRunner: Sendable {
    public let launcher: URL
    public let scope: ProcessScope?
    public init(launcher: URL, scope: ProcessScope? = nil) { self.launcher = launcher; self.scope = scope }

    public func run(executable: URL, arguments: [String], environment: [String: String] = [:],
                    timeout: TimeInterval = 180, input: Data? = nil, terminalInput: Bool = false) async throws -> CommandResult {
        guard (input?.count ?? 0) <= 4096, !(input != nil && terminalInput) else { throw EngineError.failed("无效的输入通道。") }
        let ticket = ProcessTicket()
        try scope?.register(ticket)
        defer { scope?.finished(ticket) }
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                let folder = fm.temporaryDirectory.appendingPathComponent("liubai-process-\(UUID().uuidString)")
                try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? fm.removeItem(at: folder) }
                let outURL = folder.appendingPathComponent("stdout")
                let errURL = folder.appendingPathComponent("stderr")
                fm.createFile(atPath: outURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
                fm.createFile(atPath: errURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
                let out = try FileHandle(forWritingTo: outURL)
                let err = try FileHandle(forWritingTo: errURL)
                defer { try? out.close(); try? err.close() }
                let process = Process()
                process.executableURL = launcher
                let transport = terminalInput ? ["--tty-input"] : (input == nil ? [] : ["--session-tty"])
                process.arguments = transport + [executable.path] + arguments
                var env = ProcessInfo.processInfo.environment
                for key in ["BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS"] { env.removeValue(forKey: key) }
                // Finder has a minimal PATH; the engine itself is always addressed
                // inside the app. Optional third-party tools can still be discovered.
                env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
                env["TERM"] = "dumb"
                env["NO_COLOR"] = "1"
                for (key, value) in environment { env[key] = value }
                if input != nil {
                    // A credential consumer must not inherit startup scripts or
                    // tracing that could copy stdin/expanded variables to logs.
                    for key in ["BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS"] { env.removeValue(forKey: key) }
                }
                process.environment = env
                let inputPipe = input == nil ? nil : Pipe()
                process.standardInput = inputPipe ?? FileHandle.nullDevice as Any
                process.standardOutput = out
                process.standardError = err
                try ticket.launch(process)
                let deadline = DispatchWorkItem { ticket.stop(timeout: true) }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
                if let input, let inputPipe {
                    try? inputPipe.fileHandleForWriting.write(contentsOf: input)
                    try? inputPipe.fileHandleForWriting.close()
                }
                process.waitUntilExit()
                deadline.cancel()
                do { try ticket.check() }
                catch {
                    // Keep bounded evidence before deleting the private work
                    // directory. An interrupted mutation may already have
                    // changed files; a generic cancellation label loses that.
                    let partial = CommandResult(output: Self.outputTail(outURL),
                        diagnostics: DisplayFormat.stripTerminalCodes(String(decoding: Self.outputTail(errURL), as: UTF8.self)),
                        exitCode: process.terminationStatus)
                    if !partial.combinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw EngineInterruption(wasCancelled: error is CancellationError, result: partial)
                    }
                    throw error
                }
                let outputSize = (try fm.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                let errorSize = (try fm.attributesOfItem(atPath: errURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                guard outputSize + errorSize <= 32 * 1024 * 1024 else { throw EngineError.outputTooLarge }
                return CommandResult(output: try Data(contentsOf: outURL),
                                     diagnostics: DisplayFormat.stripTerminalCodes(String(decoding: try Data(contentsOf: errURL), as: UTF8.self)),
                                     exitCode: process.terminationStatus)
            }.value
        } onCancel: { ticket.stop() }
    }

    private static func outputTail(_ url: URL) -> Data {
        guard let file = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? file.close() }
        do {
            let size = try file.seekToEnd()
            let limit: UInt64 = 128 * 1024
            try file.seek(toOffset: size > limit ? size - limit : 0)
            let bytes = try file.read(upToCount: Int(limit)) ?? Data()
            return size > limit ? Data("[仅保留最后 128 KB 输出]\n".utf8) + bytes : bytes
        } catch { return Data() }
    }

    /// Consume status/analysis NDJSON without restarting its producer.
    public func lines(executable: URL, arguments: [String], onDiagnostic: @escaping @Sendable (String) -> Void = { _ in }) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let ticket = ProcessTicket()
            do { try scope?.register(ticket) }
            catch { continuation.finish(throwing: error); return }
            continuation.onTermination = { _ in ticket.stop() }
            DispatchQueue.global(qos: .utility).async {
                defer { scope?.finished(ticket) }
                let process = Process()
                defer { if process.isRunning { ticket.stop(); process.waitUntilExit() } }
                let pipe = Pipe()
                let diagnosticPipe = Pipe()
                let diagnosticReader = DispatchGroup()
                process.executableURL = launcher
                process.arguments = [executable.path] + arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = pipe
                process.standardError = diagnosticPipe
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
                process.environment = environment
                do {
                    try ticket.launch(process)
                    try? pipe.fileHandleForWriting.close()
                    try? diagnosticPipe.fileHandleForWriting.close()
                    diagnosticReader.enter()
                    DispatchQueue.global(qos: .utility).async {
                        defer { try? diagnosticPipe.fileHandleForReading.close(); diagnosticReader.leave() }
                        while true {
                            let data = diagnosticPipe.fileHandleForReading.availableData
                            if data.isEmpty { break }
                            onDiagnostic(DisplayFormat.stripTerminalCodes(String(decoding: data.prefix(8192), as: UTF8.self)))
                        }
                    }
                    defer { try? pipe.fileHandleForReading.close() }
                    var buffer = Data()
                    while true {
                        // read(upToCount:) can wait for the requested byte count
                        // on a live pipe. Deliver each available NDJSON chunk now.
                        let part = pipe.fileHandleForReading.availableData
                        if part.isEmpty { break }
                        buffer.append(part)
                        guard buffer.count < 4 * 1024 * 1024 else { ticket.stop(); throw EngineError.outputTooLarge }
                        while let newline = buffer.firstIndex(of: 10) {
                            let frame = Data(buffer[..<newline])
                            buffer.removeSubrange(...newline)
                            if !frame.isEmpty { continuation.yield(frame) }
                        }
                    }
                    process.waitUntilExit()
                    diagnosticReader.wait()
                    try ticket.check()
                    guard process.terminationStatus == 0 else { throw EngineError.failed("引擎数据流已停止（退出码 \(process.terminationStatus)）。") }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
        }
    }
}
