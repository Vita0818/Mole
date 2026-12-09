import Foundation
import MolePrivilege
import Darwin
import os

private let logger = Logger(subsystem: PrivilegeIdentity.service, category: "maintenance")
private let capabilities = MaintenanceCapabilities()

private final class MaintenanceControl: NSObject, MaintenanceControlProtocol {
    private let uid: UInt32
    private let lock = NSLock()
    private var token: String?
    private var invalidated = false
    init(uid: UInt32) { self.uid = uid }
    func openSession(withReply reply: @escaping (String) -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !invalidated else { reply(""); return }
        if let token { reply(token); return }
        let issued = capabilities.issue(uid: uid)
        token = issued; reply(issued)
    }
    func invalidate() {
        lock.lock(); invalidated = true; let old = token; token = nil; lock.unlock()
        if let old { capabilities.revoke(old) }
    }
}

private final class MaintenanceConnection: NSObject, MaintenanceServiceProtocol, @unchecked Sendable {
    private let uid: UInt32
    private let lock = NSLock()
    private var job: Process?
    private var invalidated = false
    init(uid: UInt32) { self.uid = uid }
    func ping(withReply reply: @escaping (String) -> Void) { reply("Mole maintenance helper 1") }
    func invalidate() {
        lock.lock(); invalidated = true; let current = job; lock.unlock()
        if let current, current.isRunning {
            let pid = current.processIdentifier
            if getpgid(pid) == pid { kill(-pid, SIGTERM) }
            current.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if getpgid(pid) == pid { kill(-pid, SIGKILL) }
                if current.isRunning { kill(pid, SIGKILL) }
            }
        }
    }
    func execute(_ request: Data, withReply reply: @escaping (Data?, String?) -> Void) {
        guard request.count <= 8192, let input = try? JSONDecoder().decode(MaintenanceRequest.self, from: request),
              capabilities.accepts(input.token, uid: uid),
              let command = try? MaintenancePrivilegePolicy.command(input.arguments, uid: uid) else {
            reply(nil, PrivilegeFailure.rejected.localizedDescription); return
        }
        DispatchQueue.global(qos: .utility).async {
            do {
                guard capabilities.accepts(input.token, uid: self.uid) else { throw PrivilegeFailure.unavailable }
                reply(try JSONEncoder().encode(self.run(command)), nil)
            }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    private func run(_ command: MaintenancePrivilegePolicy.Command) throws -> PrivilegeResponse {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("mole-helper-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let stdout = folder.appendingPathComponent("stdout"), stderr = folder.appendingPathComponent("stderr")
        fm.createFile(atPath: stdout.path, contents: nil, attributes: [.posixPermissions: 0o600])
        fm.createFile(atPath: stderr.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let output = try FileHandle(forWritingTo: stdout), diagnostics = try FileHandle(forWritingTo: stderr)
        defer { try? output.close(); try? diagnostics.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/var/root", "LANG": "en_US.UTF-8"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output; process.standardError = diagnostics
        lock.lock()
        guard !invalidated, job == nil else { lock.unlock(); throw PrivilegeFailure.unavailable }
        job = process
        do { try process.run() } catch { job = nil; lock.unlock(); throw error }
        lock.unlock()
        defer { lock.lock(); job = nil; lock.unlock() }
        let deadline = DispatchWorkItem { [weak self] in self?.invalidate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + command.timeout, execute: deadline)
        process.waitUntilExit()
        deadline.cancel()
        return PrivilegeResponse(output: try boundedRead(stdout), diagnostics: try boundedRead(stderr), status: process.terminationStatus)
    }
    private func boundedRead(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit: UInt64 = 128 * 1024
        let size = try file.seekToEnd()
        try file.seek(toOffset: size > limit ? size - limit : 0)
        return (size > limit ? Data("[仅保留最后 128 KB 输出]\n".utf8) : Data()) + (try file.read(upToCount: Int(limit)) ?? Data())
    }
}

private final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    let requirement: String
    let control: Bool
    init(requirement: String, control: Bool) { self.requirement = requirement; self.control = control }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier >= 501 else { return false }
        connection.setCodeSigningRequirement(requirement)
        if control {
            let exported = MaintenanceControl(uid: connection.effectiveUserIdentifier)
            connection.exportedInterface = NSXPCInterface(with: MaintenanceControlProtocol.self)
            connection.exportedObject = exported
            connection.invalidationHandler = { exported.invalidate() }
            connection.interruptionHandler = { exported.invalidate() }
        } else {
            let exported = MaintenanceConnection(uid: connection.effectiveUserIdentifier)
            connection.exportedInterface = NSXPCInterface(with: MaintenanceServiceProtocol.self)
            connection.exportedObject = exported
            connection.invalidationHandler = { exported.invalidate() }
            connection.interruptionHandler = { exported.invalidate() }
        }
        connection.resume()
        return true
    }
}

guard geteuid() == 0, let team = PrivilegeIdentity.teamIdentifier(),
      let requirement = PrivilegeIdentity.requirement(team: team, identifiers: [PrivilegeIdentity.app]),
      let clientRequirement = PrivilegeIdentity.requirement(team: team, identifiers: [PrivilegeIdentity.client]) else {
    logger.error("Persistent helper requires root and an Apple-issued signing identity.")
    exit(77)
}
private let delegate = ListenerDelegate(requirement: requirement, control: true)
let listener = NSXPCListener(machServiceName: PrivilegeIdentity.service)
listener.delegate = delegate
listener.resume()
private let commandDelegate = ListenerDelegate(requirement: clientRequirement, control: false)
let commandListener = NSXPCListener(machServiceName: PrivilegeIdentity.commandService)
commandListener.delegate = commandDelegate
commandListener.resume()
logger.info("Mole maintenance helper ready.")
dispatchMain()
