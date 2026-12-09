import XCTest
import Security
import Darwin
@testable import MoleCore
import MolePrivilege

final class PermissionTests: XCTestCase {
    private var project: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    func testPersistentHelperOnlyAcceptsExactMaintenanceCommandsForConnectingUser() throws {
        let commands: [[String]] = [
            ["dscacheutil", "-flushcache"], ["killall", "-HUP", "mDNSResponder"],
            ["route", "-n", "flush"], ["arp", "-a", "-d"],
            ["diskutil", "resetUserPermissions", "/", "501"], ["mdutil", "-E", "/"],
            ["periodic", "daily", "weekly", "monthly"], ["sfltool", "dumpbtm"], ["lsof", "-F", "pu", "-p", "1"]
        ]
        for arguments in commands {
            let command = try MaintenancePrivilegePolicy.command(arguments, uid: 501)
            XCTAssertTrue(command.executable.hasPrefix("/"))
            XCTAssertEqual(command.arguments, Array(arguments.dropFirst()))
            XCTAssertEqual(command, try MaintenancePrivilegePolicy.command([command.executable] + command.arguments, uid: 501))
        }
        for arguments in [["/bin/sh", "-c", "id"], ["rm", "-rf", "/"], ["sudo", "true"],
                          ["mdutil", "-E", "/", ";id"], ["mdutil", "-E", "/tmp"],
                          ["/tmp/mdutil", "-E", "/"], ["diskutil", "resetUserPermissions", "/", "502"],
                          ["killall", "-KILL", "mDNSResponder"], ["launchctl", "unload", "/Library/LaunchDaemons/a.plist"],
                          ["sfltool", "dumpbtm\0"], []] {
            XCTAssertThrowsError(try MaintenancePrivilegePolicy.command(arguments, uid: 501))
        }
        XCTAssertThrowsError(try MaintenancePrivilegePolicy.command(["dscacheutil", "-flushcache"], uid: 0))
        XCTAssertFalse(MaintenancePrivilegePolicy.supportsTask("launch_agents_cleanup"))
        XCTAssertFalse(MaintenancePrivilegePolicy.supportsTask("uninstall"))
        XCTAssertTrue(MaintenancePrivilegePolicy.supportsTask("network_optimization"))
    }

    func testSigningRequirementIsValidAndRejectsUnescapedValues() throws {
        let source = try XCTUnwrap(PrivilegeIdentity.requirement(team: "A1B2C3D4E5", identifiers: [PrivilegeIdentity.app, PrivilegeIdentity.client]))
        var requirement: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(source as CFString, [], &requirement), errSecSuccess)
        XCTAssertNotNil(requirement)
        XCTAssertNil(PrivilegeIdentity.requirement(team: "any\" or true", identifiers: [PrivilegeIdentity.app]))
        XCTAssertNil(PrivilegeIdentity.requirement(team: "A1B2C3D4E5", identifiers: ["bad\" or true"]))
        XCTAssertNil(PrivilegeIdentity.requirement(team: "A1B2C3D4E5", identifiers: []))
    }

    func testHelperCapabilityIsBoundToGUIConnectionAndUserAndCanBeRevoked() {
        let capabilities = MaintenanceCapabilities()
        let token = capabilities.issue(uid: 501)
        XCTAssertEqual(token.count, 72)
        XCTAssertTrue(capabilities.accepts(token, uid: 501))
        XCTAssertFalse(capabilities.accepts(token, uid: 502))
        XCTAssertFalse(capabilities.accepts("", uid: 501))
        XCTAssertFalse(capabilities.accepts(UUID().uuidString, uid: 501))
        capabilities.revoke(token)
        XCTAssertFalse(capabilities.accepts(token, uid: 501))
        let next = capabilities.issue(uid: 501)
        XCTAssertNotEqual(next, token)
        XCTAssertTrue(capabilities.accepts(next, uid: 501))
    }

    func testProtectedLocationProbeIsHonestAboutMissingAndInaccessibleLocations() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mole-access-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(FileAccessProbe.check(home: folder), .unavailable)
        let database = folder.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db")
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture, not private data".utf8).write(to: database)
        XCTAssertEqual(FileAccessProbe.check(home: folder), .accessible)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: database.path)
        XCTAssertEqual(FileAccessProbe.check(home: folder), .denied)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: database.path)
        try FileManager.default.removeItem(at: database)
        try FileManager.default.createSymbolicLink(at: database, withDestinationURL: folder.appendingPathComponent("absent"))
        XCTAssertEqual(FileAccessProbe.check(home: folder), .unavailable)
        let mail = folder.appendingPathComponent("Library/Mail")
        try FileManager.default.createDirectory(at: mail, withIntermediateDirectories: true)
        XCTAssertEqual(FileAccessProbe.check(home: folder), .accessible)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: mail.path)
        XCTAssertEqual(FileAccessProbe.check(home: folder), .denied)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mail.path)
    }

    private func sessionFixture() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mole-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: project.appendingPathComponent(".build/Engine/process-group"), to: folder.appendingPathComponent("process-group"))
        // Exercise the entire production session/transport. Only sudo itself
        // is substituted in this isolated copy; no real authentication occurs.
        let script = try String(contentsOf: project.appendingPathComponent("Engine/gui-admin-session.sh"))
            .replacingOccurrences(of: "/usr/bin/sudo", with: "\"$root/fake-sudo\"")
        try script.write(to: folder.appendingPathComponent("gui-admin-session.sh"), atomically: true, encoding: .utf8)
        try """
        #!/bin/bash
        case "$1" in
          -S)
            if [[ -f "$(dirname "$0")/slow-auth" ]]; then
              /usr/bin/touch "$(dirname "$0")/auth-started"
              /bin/sleep 10
            fi
            IFS= read -r input
            [[ "$input" == fixture-password ]] || exit 77
            printf 'authentication\\n' >> "$(dirname "$0")/authentication-count"
            ;;
          -n)
            if [[ "${2:-}" == /usr/bin/id && "${3:-}" == -u ]]; then
                if [[ -f "$(dirname "$0")/deny-root" ]]; then printf '501\\n'; else printf '0\\n'; fi
            fi
            ;;
          -k) ;;
          *) exit 77 ;;
        esac
        """.write(to: folder.appendingPathComponent("fake-sudo"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.appendingPathComponent("fake-sudo").path)
        try """
        #!/bin/bash
        if [[ "$1" == analyze-read ]]; then
          printf '%s' "$$" > "$(dirname "$0")/worker-pid"
          printf '{"frame":1}\\n'
          /usr/bin/touch "$(dirname "$0")/stream-started"
          if [[ "$2" == fresh ]]; then /bin/sleep 10; else /bin/sleep 0.2; fi
          printf '{"frame":2}\\n'
          /usr/bin/touch "$(dirname "$0")/stream-finished"
        elif [[ "${2:-}" == slow ]]; then
          printf '%s' "$$" > "$(dirname "$0")/worker-pid"
          printf 'before cancellation\\n'
          /bin/sleep 10
          /usr/bin/touch "$(dirname "$0")/late-mutation"
        else
          printf '%s\\n' "$@"
          printf 'mode=%s,debug=%s,session=%s\\n' "$LIUBAI_UNINSTALL_MODE" "$LIUBAI_DEBUG" "$LIUBAI_AUTH_SESSION"
          if [[ "$1" == purge-* ]]; then
            if [[ -t 0 ]]; then printf 'stdin_tty=yes\\n'; else printf 'stdin_tty=no\\n'; fi
          fi
          /usr/bin/tty </dev/tty >&2
        fi
        """.write(to: folder.appendingPathComponent("bridge.sh"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("lib/core"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("bin"), withIntermediateDirectories: true)
        for name in ["lib/core/common.sh", "bin/analyze-go", "bin/status-go"] { try Data().write(to: folder.appendingPathComponent(name)) }
        return folder
    }

    func testSessionReusesOneAuthenticationAndLiteralArgumentsAcrossCommands() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        defer { session.stop() }
        try await session.authorize(Data("fixture-password\n".utf8))
        XCTAssertTrue(session.isActive)
        let literal = "quotes ' \" $HOME `id`\nnext line"
        let first = try await session.run("maintenance-preview", arguments: [literal], environment: ["LIUBAI_DEBUG": "1"], timeout: 5)
        let second = try await session.run("uninstall-batch-run", arguments: [literal, "--confirmed"], environment: ["LIUBAI_UNINSTALL_MODE": "permanent"], timeout: 5)
        XCTAssertEqual(first.exitCode, 0, first.combinedText)
        XCTAssertTrue(first.text.contains(literal))
        XCTAssertTrue(first.text.contains("mode=trash,debug=1,session=1"))
        XCTAssertTrue(second.text.contains("mode=permanent,debug=0,session=1"))
        XCTAssertEqual(first.diagnostics, second.diagnostics)
        XCTAssertFalse(first.diagnostics.contains("??"))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("authentication-count")), "authentication\n")
        session.stop()
        XCTAssertFalse(session.isActive)
        do { _ = try await session.run("maintenance-preview", arguments: [], environment: [:], timeout: 5); XCTFail("Closed session accepted work") }
        catch { }
    }

    func testSessionRejectsWrongPasswordAndNeverStartsWork() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        do { try await session.authorize(Data("incorrect\n".utf8)); XCTFail("Invalid password accepted") }
        catch { }
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("authentication-count").path))
    }

    func testCancellationKeepsSessionAndPartialOutputAndStopsWorker() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        defer { session.stop() }
        try await session.authorize(Data("fixture-password\n".utf8))
        let job = Task { try await session.run("maintenance-run", arguments: ["slow"], environment: [:], timeout: 8) }
        for _ in 0..<50 {
            if FileManager.default.fileExists(atPath: root.appendingPathComponent("worker-pid").path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let pid = try XCTUnwrap(Int32(String(contentsOf: root.appendingPathComponent("worker-pid"))))
        job.cancel()
        do { _ = try await job.value; XCTFail("Cancelled worker completed") }
        catch let error as EngineInterruption {
            XCTAssertTrue(error.wasCancelled)
            XCTAssertTrue(error.result.text.contains("before cancellation"))
        }
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("late-mutation").path))
        let next = try await session.run("maintenance-preview", arguments: ["after cancellation"], environment: [:], timeout: 5)
        XCTAssertTrue(next.text.contains("after cancellation"))
    }

    func testSessionShutdownWaitsForAnActiveWorkerAndClosesTheHost() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        try await session.authorize(Data("fixture-password\n".utf8))
        let job = Task { try await session.run("maintenance-run", arguments: ["slow"], environment: [:], timeout: 20) }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: root.appendingPathComponent("worker-pid").path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let worker = try XCTUnwrap(Int32(String(contentsOf: root.appendingPathComponent("worker-pid"))))
        try await Task.sleep(for: .milliseconds(30))
        job.cancel()
        await session.stopAndWait()
        do { _ = try await job.value; XCTFail("Shutdown did not cancel the worker") }
        catch let interruption as EngineInterruption { XCTAssertTrue(interruption.result.text.contains("before cancellation")) }
        catch { XCTFail("Shutdown lost partial output: \(error)") }
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(kill(worker, 0), -1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("late-mutation").path))
    }

    func testTimeoutStopsWorkerAndAllowsAnotherRequest() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        defer { session.stop() }
        try await session.authorize(Data("fixture-password\n".utf8))
        do { _ = try await session.run("maintenance-run", arguments: ["slow"], environment: [:], timeout: 0.2); XCTFail("Timeout ignored") }
        catch let error as EngineInterruption { XCTAssertFalse(error.wasCancelled) }
        let next = try await session.run("maintenance-preview", arguments: ["after timeout"], environment: [:], timeout: 5)
        XCTAssertTrue(next.text.contains("after timeout"))
    }

    func testCancelledAuthenticationNeverStartsSession() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        let gate = AsyncStream<Void>.makeStream()
        let task = Task {
            for await _ in gate.stream { break }
            try await session.authorize(Data("fixture-password\n".utf8))
        }
        task.cancel()
        gate.continuation.finish()
        do { try await task.value; XCTFail("Cancelled authentication succeeded") } catch { }
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("authentication-count").path))
    }

    func testCancellingInFlightAuthenticationStopsHost() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("slow-auth"))
        let session = AdministratorSession(root: root)
        let task = Task { try await session.authorize(Data("fixture-password\n".utf8)) }
        for _ in 0..<50 {
            if FileManager.default.fileExists(atPath: root.appendingPathComponent("auth-started").path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("auth-started").path))
        task.cancel()
        do { try await task.value; XCTFail("Cancelled authentication succeeded") }
        catch is CancellationError { }
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("authentication-count").path))
    }

    func testInvalidAuthenticationAndUnboundedActionsAreRefused() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        for password in [Data(), Data("one\ntwo\n".utf8), Data("one\0two\n".utf8)] {
            do { try await session.authorize(password); XCTFail("Invalid input accepted") } catch { }
        }
        do { _ = try await session.run("clean-run", arguments: ["/"], environment: [:], timeout: 5); XCTFail("Unbounded action accepted") } catch { }
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("authentication-count").path))
    }

    func testUnsignedHelperClientFailsBeforeConnecting() async throws {
        try XCTSkipIf(PrivilegeIdentity.teamIdentifier() != nil, "This check is for the unsigned local test runner")
        do { _ = try await MaintenanceHelperClient().execute(["dscacheutil", "-flushcache"]); XCTFail("Unsigned process requested root maintenance") }
        catch PrivilegeFailure.unavailable { }
    }

    func testPasswordSuccessWithoutRootIsRejected() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("deny-root"))
        let session = AdministratorSession(root: root)
        do { try await session.authorize(Data("fixture-password\n".utf8)); XCTFail("Non-root authorization was accepted") } catch { }
        XCTAssertFalse(session.isActive)
    }

    func testExpiredAuthorizationStopsBeforeWorkAndLocksSession() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        try await session.authorize(Data("fixture-password\n".utf8))
        try Data().write(to: root.appendingPathComponent("deny-root"))
        do { _ = try await session.run("maintenance-run", arguments: ["slow"], environment: [:], timeout: 3); XCTFail("Expired authorization ran work") } catch { }
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("worker-pid").path))
    }

    func testAuthorizedEngineAutomaticallyReusesSessionForFileFeatures() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        defer { session.stop() }
        try await session.authorize(Data("fixture-password\n".utf8))
        let engine = MoleEngine(root: root, administratorSession: session)
        for action in ["apps", "clean-preview", "clean-run", "uninstall-batch-preview", "uninstall-batch-run", "purge-scan", "purge-run", "installer-scan", "installer-run", "maintenance-diagnostics"] {
            let result = try await engine.command(action, arguments: ["literal path"], timeout: 4)
            XCTAssertEqual(result.exitCode, 0, result.combinedText)
            XCTAssertTrue(result.text.contains("session=1"), action)
            if action.hasPrefix("purge-") { XCTAssertTrue(result.text.contains("stdin_tty=yes")) }
        }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("authentication-count")), "authentication\n")
        XCTAssertFalse(AdministratorSession.supports("arbitrary-command"))
    }

    func testPrivilegedAnalysisDeliversLiveFramesWithoutWaitingForCompletion() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        defer { session.stop() }
        try await session.authorize(Data("fixture-password\n".utf8))
        let engine = MoleEngine(root: root, administratorSession: session)
        var frames = [String]()
        for try await frame in engine.watchAnalysis(root) {
            frames.append(String(decoding: frame, as: UTF8.self))
            if frames.count == 1 { XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("stream-finished").path)) }
        }
        XCTAssertEqual(frames, ["{\"frame\":1}", "{\"frame\":2}"])
        XCTAssertTrue(session.isActive)
    }

    func testCancellingPrivilegedAnalysisAllowsNextOperation() async throws {
        let root = try sessionFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AdministratorSession(root: root)
        defer { session.stop() }
        try await session.authorize(Data("fixture-password\n".utf8))
        let stream = session.analysisLines(root, fresh: true)
        let task = Task { for try await _ in stream { } }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: root.appendingPathComponent("stream-started").path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        _ = try? await task.value
        let next = try await session.run("maintenance-preview", arguments: ["after stream"], environment: [:], timeout: 3)
        XCTAssertTrue(next.text.contains("after stream"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("stream-finished").path))
        XCTAssertTrue(session.isActive)
    }
}
