import Foundation
import Security

public enum PrivilegeIdentity {
    public static let app = "app.liubai.desktop"
    public static let service = "app.liubai.desktop.maintenance"
    public static let commandService = service + ".command"
    public static let client = "app.liubai.desktop.privilege-client"
    public static let plist = service + ".plist"

    public static func teamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let values = information as? [String: Any],
              let team = values[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        return team
    }

    public static func requirement(team: String, identifiers: [String]) -> String? {
        guard team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil,
              !identifiers.isEmpty,
              identifiers.allSatisfy({ $0.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil }) else { return nil }
        let ids = identifiers.map { "identifier \"\($0)\"" }.joined(separator: " or ")
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and (\(ids)) and !entitlement[\"com.apple.security.get-task-allow\"] exists"
    }
}

@objc public protocol MaintenanceServiceProtocol {
    func ping(withReply reply: @escaping (String) -> Void)
    func execute(_ request: Data, withReply reply: @escaping (Data?, String?) -> Void)
}

@objc public protocol MaintenanceControlProtocol {
    func openSession(withReply reply: @escaping (String) -> Void)
}

public struct MaintenanceRequest: Codable, Sendable {
    public let token: String
    public let arguments: [String]
    public init(token: String, arguments: [String]) { self.token = token; self.arguments = arguments }
}

/// A signed command-line client alone grants no authority. A live connection
/// from the signed GUI must first issue an opaque capability for that user.
public final class MaintenanceCapabilities: @unchecked Sendable {
    private let lock = NSLock()
    private var users: [String: UInt32] = [:]
    public init() {}
    public func issue(uid: UInt32) -> String {
        let token = UUID().uuidString + UUID().uuidString
        lock.withLock { users[token] = uid }
        return token
    }
    public func accepts(_ token: String, uid: UInt32) -> Bool { lock.withLock { users[token] == uid } }
    public func revoke(_ token: String) { _ = lock.withLock { users.removeValue(forKey: token) } }
}

public final class MaintenanceAuthorization: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var token: String?
    public init() {}
    deinit { stop() }
    public func stop() {
        let current: NSXPCConnection? = lock.withLock {
            let old = connection; connection = nil; token = nil; return old
        }
        current?.invalidate()
    }
    public func authorize() async throws -> String {
        try Task.checkCancellation()
        if let cached = lock.withLock({ token }) { return cached }
        guard let team = PrivilegeIdentity.teamIdentifier(),
              let requirement = PrivilegeIdentity.requirement(team: team, identifiers: [PrivilegeIdentity.service]) else { throw PrivilegeFailure.unavailable }
        let call = ControlReply()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let remote = NSXPCConnection(machServiceName: PrivilegeIdentity.service, options: .privileged)
                guard call.begin(continuation, connection: remote) else { return }
                remote.remoteObjectInterface = NSXPCInterface(with: MaintenanceControlProtocol.self)
                remote.setCodeSigningRequirement(requirement)
                lock.withLock { connection = remote }
                remote.invalidationHandler = { [weak self, weak remote] in
                    if let remote { self?.clear(remote) }
                    call.finish(.failure(PrivilegeFailure.unavailable))
                }
                remote.interruptionHandler = { [weak self, weak remote] in
                    if let remote { self?.clear(remote); remote.invalidate() }
                    call.finish(.failure(PrivilegeFailure.unavailable))
                }
                remote.resume()
                guard let proxy = remote.remoteObjectProxyWithErrorHandler({ error in remote.invalidate(); call.finish(.failure(error)) }) as? MaintenanceControlProtocol else {
                    remote.invalidate(); call.finish(.failure(PrivilegeFailure.unavailable)); return
                }
                proxy.openSession { [weak self] token in
                    guard token.count == 72 else { remote.invalidate(); call.finish(.failure(PrivilegeFailure.unavailable)); return }
                    self?.lock.withLock { if self?.connection === remote { self?.token = token } }
                    call.finish(.success(token))
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                    call.finish(.failure(PrivilegeFailure.unavailable))
                }
            }
        } onCancel: { self.stop(); call.finish(.failure(CancellationError())) }
    }
    private func clear(_ remote: NSXPCConnection) { lock.withLock { if connection === remote { connection = nil; token = nil } } }
}

private final class ControlReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var connection: NSXPCConnection?
    private var completed = false
    func begin(_ continuation: CheckedContinuation<String, Error>, connection: NSXPCConnection) -> Bool {
        lock.lock()
        if completed { lock.unlock(); continuation.resume(throwing: CancellationError()); connection.invalidate(); return false }
        self.continuation = continuation; self.connection = connection; lock.unlock(); return true
    }
    @discardableResult func finish(_ result: Result<String, Error>) -> Bool {
        lock.lock()
        guard !completed else { lock.unlock(); return false }
        completed = true
        let pending = continuation, current = connection; continuation = nil; connection = nil; lock.unlock()
        if case .failure = result { current?.invalidate() }
        pending?.resume(with: result)
        return true
    }
}

public struct PrivilegeResponse: Codable, Sendable {
    public let output: Data
    public let diagnostics: Data
    public let status: Int32
    public init(output: Data, diagnostics: Data, status: Int32) {
        self.output = output; self.diagnostics = diagnostics; self.status = status
    }
}

public enum PrivilegeFailure: LocalizedError {
    case unavailable
    case rejected
    case failed(String)
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "后台维护助手尚未就绪，请在权限设置中检查授权。"
        case .rejected: return "后台助手拒绝了不支持的操作，请使用本次运行的管理员会话。"
        case .failed(let message): return message
        }
    }
}

/// The persistent helper never accepts a shell, a script, an environment, or a
/// deletion path. User-level engine code continues to own all file operations.
public struct MaintenancePrivilegePolicy {
    public struct Command: Equatable, Sendable {
        public let executable: String
        public let arguments: [String]
        public let timeout: TimeInterval
    }

    public static func command(_ arguments: [String], uid: UInt32) throws -> Command {
        guard uid >= 501, uid < UInt32.max, !arguments.isEmpty, arguments.count <= 8,
              arguments.allSatisfy({ $0.utf8.count < 1024 && !$0.contains("\0") }) else { throw PrivilegeFailure.rejected }
        let accepted: [(String, [String], TimeInterval)] = [
            ("/usr/bin/dscacheutil", ["-flushcache"], 30),
            ("/usr/bin/killall", ["-HUP", "mDNSResponder"], 15),
            ("/sbin/route", ["-n", "flush"], 30),
            ("/usr/sbin/arp", ["-a", "-d"], 30),
            ("/usr/sbin/diskutil", ["resetUserPermissions", "/", String(uid)], 180),
            ("/usr/bin/mdutil", ["-E", "/"], 180),
            ("/usr/sbin/periodic", ["daily", "weekly", "monthly"], 180),
            ("/usr/bin/sfltool", ["dumpbtm"], 30),
            ("/usr/sbin/lsof", ["-F", "pu", "-p", "1"], 15)
        ]
        for (path, args, timeout) in accepted where arguments == [URL(fileURLWithPath: path).lastPathComponent] + args || arguments == [path] + args {
            return Command(executable: path, arguments: args, timeout: timeout)
        }
        throw PrivilegeFailure.rejected
    }

    public static func supportsTask(_ id: String) -> Bool {
        // This task may unload arbitrary launchd jobs. Keep that existing
        // capability behind the explicit per-run sudo session instead.
        Set(["system_maintenance", "cache_refresh", "saved_state_cleanup", "fix_broken_configs", "network_optimization",
             "sqlite_vacuum", "launch_services_rebuild", "prevent_network_dsstore", "legacy_overrides_audit",
             "network_stack_optimize", "disk_permissions_repair", "spotlight_index_optimize", "spotlight_orphan_rules_cleanup",
             "periodic_maintenance", "shared_file_list_repair", "disk_verify", "login_items_audit", "quarantine_cleanup",
             "notification_cleanup", "coreduet_cleanup"]).contains(id)
    }
}

public final class MaintenanceHelperClient: @unchecked Sendable {
    public init() {}
    public func execute(_ arguments: [String], token: String = "") async throws -> PrivilegeResponse {
        guard let team = PrivilegeIdentity.teamIdentifier(),
              let requirement = PrivilegeIdentity.requirement(team: team, identifiers: [PrivilegeIdentity.service]) else { throw PrivilegeFailure.unavailable }
        let ticket = HelperCall()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let connection = NSXPCConnection(machServiceName: PrivilegeIdentity.commandService, options: .privileged)
                connection.remoteObjectInterface = NSXPCInterface(with: MaintenanceServiceProtocol.self)
                connection.setCodeSigningRequirement(requirement)
                guard ticket.begin(connection, continuation) else { return }
                connection.interruptionHandler = { ticket.finish(.failure(PrivilegeFailure.unavailable)) }
                connection.invalidationHandler = { ticket.finish(.failure(PrivilegeFailure.unavailable)) }
                connection.resume()
                let proxy = connection.remoteObjectProxyWithErrorHandler { error in ticket.finish(.failure(error)) } as? MaintenanceServiceProtocol
                guard let proxy, token.count == 72, let request = try? JSONEncoder().encode(MaintenanceRequest(token: token, arguments: arguments)) else { ticket.finish(.failure(PrivilegeFailure.unavailable)); return }
                proxy.execute(request) { data, error in
                    if let data, let response = try? JSONDecoder().decode(PrivilegeResponse.self, from: data) { ticket.finish(.success(response)) }
                    else { ticket.finish(.failure(PrivilegeFailure.failed(error ?? "后台维护助手返回了无效结果。"))) }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 195) { ticket.finish(.failure(PrivilegeFailure.failed("后台维护助手操作超时。"))) }
            }
        } onCancel: { ticket.finish(.failure(CancellationError())) }
    }
}

private final class HelperCall: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var continuation: CheckedContinuation<PrivilegeResponse, Error>?
    private var completed = false
    func begin(_ connection: NSXPCConnection, _ continuation: CheckedContinuation<PrivilegeResponse, Error>) -> Bool {
        lock.lock()
        if completed { lock.unlock(); continuation.resume(throwing: CancellationError()); connection.invalidate(); return false }
        self.connection = connection; self.continuation = continuation
        lock.unlock()
        return true
    }
    func finish(_ result: Result<PrivilegeResponse, Error>) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        let pending = continuation, current = connection
        continuation = nil; connection = nil
        lock.unlock()
        current?.invalidate()
        pending?.resume(with: result)
    }
}
