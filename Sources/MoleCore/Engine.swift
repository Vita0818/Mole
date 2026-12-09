import Foundation

public struct MoleEngine: Sendable {
    public let root: URL
    public let administratorSession: AdministratorSession?
    public let processes: ProcessScope
    public init(root: URL, administratorSession: AdministratorSession? = nil) {
        self.root = root; self.administratorSession = administratorSession; self.processes = ProcessScope()
    }
    public var isAvailable: Bool {
        ["process-group", "bin/status-go", "bin/analyze-go", "bridge.sh", "lib/core/common.sh"].allSatisfy {
            FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
        }
    }
    private var runner: ProcessRunner { ProcessRunner(launcher: root.appendingPathComponent("process-group"), scope: processes) }

    public func command(_ action: String, arguments: [String] = [], timeout: TimeInterval = 600,
                        environment: [String: String] = [:], password: Data? = nil, administrator: Bool? = nil, persistentAdministrator: Bool = false, maintenanceToken: String? = nil) async throws -> CommandResult {
        let known = ["clean-preview", "clean-run", "apps", "uninstall-preview", "uninstall-run", "uninstall-batch-preview", "uninstall-batch-run", "maintenance-preview", "maintenance-run", "maintenance-list", "purge-scan", "purge-run", "installer-scan", "installer-run", "config-read", "config-write", "history", "selection-identities", "touchid-status", "touchid-preview", "touchid-run", "cli-help", "cli-version"]
        guard known.contains(action) || ["maintenance-diagnostics", "maintenance-detach"].contains(action) else { throw EngineError.failed("不支持的操作。") }
        guard isAvailable else { throw EngineError.missingResource("Engine") }
        let useSession = administrator ?? (password == nil && !persistentAdministrator && AdministratorSession.supports(action) && administratorSession?.isActive == true)
        if useSession {
            guard let administratorSession else { throw EngineError.failed("请先在权限设置中启用管理员会话。") }
            return try await administratorSession.run(action, arguments: arguments, environment: environment, timeout: timeout)
        }
        var env = environment
        env["LIUBAI_ADMIN"] = password == nil ? "0" : "1"
        if persistentAdministrator {
            guard ["maintenance-preview", "maintenance-run"].contains(action), !useSession, password == nil, let maintenanceToken, maintenanceToken.count == 72 else {
                throw EngineError.failed("后台维护助手不支持此操作。")
            }
            env["LIUBAI_PERSISTENT_ADMIN"] = "1"
            env["LIUBAI_ADMIN"] = "1"
            env["MOLE_MAINTENANCE_TOKEN"] = maintenanceToken
        }
        return try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"),
                                    arguments: [root.appendingPathComponent("bridge.sh").path, action] + arguments,
                                    environment: env, timeout: timeout, input: password,
                                    terminalInput: action.hasPrefix("purge-"))
    }

    public func snapshot() async throws -> SystemSnapshot {
        let result = try await helper("status", arguments: ["--json"], timeout: 45)
        return try decode(SystemSnapshot.self, from: result)
    }

    public func rawSnapshot() async throws -> Data { try requireSuccess(await helper("status", arguments: ["--json"], timeout: 45)).output }

    public func watchStatus(threshold: Double, window: Int, alerts: Bool, interval: Double = 2, onDiagnostic: @escaping @Sendable (String) -> Void = { _ in }) -> AsyncThrowingStream<Data, Error> {
        runner.lines(executable: root.appendingPathComponent("bin/status-go"), arguments: ["--watch", "--interval", "\(interval)s", "--proc-cpu-threshold", String(threshold), "--proc-cpu-window", "\(window)m", "--proc-cpu-alerts=\(alerts)"], onDiagnostic: onDiagnostic)
    }

    public func watchAnalysis(_ url: URL?, fresh: Bool = false) -> AsyncThrowingStream<Data, Error> {
        if let administratorSession, administratorSession.isActive { return administratorSession.analysisLines(url, fresh: fresh) }
        return runner.lines(executable: root.appendingPathComponent("bin/analyze-go"), arguments: ["--gui-analyze", fresh ? "fresh" : "cached"] + (url.map { [$0.path] } ?? []))
    }

    public func openPaths(_ paths: [String], reveal: Bool) async throws -> CommandResult {
        guard !paths.isEmpty, paths.count <= 20 else { throw EngineError.failed("每次请选择 1–20 个项目。") }
        return try await helper("analyze", arguments: [reveal ? "--gui-reveal" : "--gui-open"] + paths, timeout: 180)
    }

    public func rawAnalysis(_ url: URL?) async throws -> Data {
        try requireSuccess(await helper("analyze", arguments: ["--json"] + (url.map { [$0.path] } ?? []), timeout: 300)).output
    }

    public func trashPreview(_ paths: [String]) async throws -> TrashPlan {
        try decode(TrashPlan.self, from: await helper("analyze", arguments: ["--gui-trash-preview"] + paths, timeout: 30))
    }

    public func trashRun(_ selection: URL) async throws -> CommandResult {
        try await helper("analyze", arguments: ["--gui-trash-run", selection.path, "--confirmed"], timeout: 180)
    }

    public func maintenanceCatalog() async throws -> [MaintenanceAction] {
        try MaintenanceAction.decode(requireSuccess(await command("maintenance-list")).output)
    }

    public static func parse<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }

    public func requireSuccess(_ result: CommandResult) throws -> CommandResult {
        guard result.exitCode == 0 else { throw EngineError.failed(result.combinedText) }
        return result
    }

    public func analyze(_ url: URL) async throws -> DiskAnalysis {
        let result = try await helper("analyze", arguments: ["--json", url.path], timeout: 300)
        return try decode(DiskAnalysis.self, from: result)
    }

    /// A read-only native inventory for first paint. It never authorizes a
    /// removal; preview and execution still use the original current checks.
    public func quickInstalledApps(roots: [URL] = []) async throws -> [InstalledApp] {
        let result = try await runner.run(executable: root.appendingPathComponent("bin/apps-native"),
            arguments: ["--list", root.appendingPathComponent("app-list-policy.json").path] + roots.map(\.path), timeout: 15)
        return try decode([InstalledApp].self, from: result)
    }

    public func installedApps(debug: Bool = false, administrator: Bool? = nil) async throws -> [InstalledApp] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("liubai-apps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let apps = try decode([InstalledApp].self, from: await command("apps", arguments: [folder.path], timeout: 300, environment: ["LIUBAI_DEBUG": debug ? "1" : "0"], administrator: administrator))
        return try ApplicationMetadata.attach(Data(contentsOf: folder.appendingPathComponent("app-metadata.bin")), to: apps)
    }

    private func helper(_ name: String, arguments: [String], timeout: TimeInterval) async throws -> CommandResult {
        guard isAvailable else { throw EngineError.missingResource(name) }
        return try await runner.run(executable: root.appendingPathComponent("bin/\(name)-go"), arguments: arguments, timeout: timeout)
    }

    private func decode<T: Decodable>(_ type: T.Type, from result: CommandResult) throws -> T {
        guard result.exitCode == 0 else { throw EngineError.failed(result.combinedText) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(type, from: result.output) }
        catch { throw EngineError.failed("无法读取引擎返回的数据：\(error.localizedDescription)\n\(result.diagnostics)") }
    }
}

public final class HistoryStore {
    public let fileURL: URL
    public init(directory: URL) { fileURL = directory.appendingPathComponent("history.json") }
    public func load() -> [OperationRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([OperationRecord].self, from: data)) ?? []
    }
    public func save(_ records: [OperationRecord]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(Array(records.prefix(100))).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
