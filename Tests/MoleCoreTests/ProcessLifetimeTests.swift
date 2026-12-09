import XCTest
import Darwin
@testable import MoleCore

final class ProcessLifetimeTests: XCTestCase {
    private let fm = FileManager.default
    private var project: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    private var launcher: URL { project.appendingPathComponent(".build/Engine/process-group") }
    private func folder() throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent("mole-lifetime-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return root
    }
    private func waitFor(_ file: URL) async throws {
        for _ in 0..<150 {
            if fm.fileExists(atPath: file.path) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Fixture did not start: \(file.lastPathComponent)")
    }
    private func assertGone(_ file: URL, file source: StaticString = #filePath, line: UInt = #line) throws {
        let pid = try XCTUnwrap(Int32(String(contentsOf: file).trimmingCharacters(in: .whitespacesAndNewlines)), file: source, line: line)
        XCTAssertEqual(kill(pid, 0), -1, "Owned PID \(pid) must be gone before completion", file: source, line: line)
    }
    private func detachedPayload(in root: URL) throws -> URL {
        let script = root.appendingPathComponent("payload.py")
        try """
        import os, pathlib, subprocess, sys, time
        root = pathlib.Path(sys.argv[1])
        child = subprocess.Popen(['/bin/sh', '-c', 'trap "" TERM; sleep 30'], start_new_session=True)
        (root/'leaf.pid').write_text(str(child.pid))
        (root/'worker.pid').write_text(str(os.getpid()))
        time.sleep(30)
        (root/'late-work').touch()
        """.write(to: script, atomically: true, encoding: .utf8)
        return script
    }

    func testNormalCompletionStopsDisownedChildrenBeforeReturning() async throws {
        let root = try folder(); defer { try? fm.removeItem(at: root) }
        let result = try await ProcessRunner(launcher: launcher).run(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c",
            "/bin/sh -c 'trap \"\" TERM; sleep 30' & printf '%s' \"$!\" > \"$1\"; disown; printf complete; exit 7", "fixture", root.appendingPathComponent("leaf.pid").path])
        XCTAssertEqual(result.exitCode, 7, result.combinedText)
        XCTAssertEqual(result.text, "complete")
        try assertGone(root.appendingPathComponent("leaf.pid"))
    }

    func testCancellationStopsChildrenInAnotherSessionBeforeReturning() async throws {
        let root = try folder(); defer { try? fm.removeItem(at: root) }
        let script = try detachedPayload(in: root)
        let task = Task { try await ProcessRunner(launcher: launcher).run(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: [script.path, root.path]) }
        try await waitFor(root.appendingPathComponent("worker.pid"))
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled task completed") } catch { }
        try assertGone(root.appendingPathComponent("leaf.pid"))
        try assertGone(root.appendingPathComponent("worker.pid"))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("late-work").path))
    }

    func testOwnerDeathStopsItsSupervisorAndDetachedTree() async throws {
        let root = try folder(); defer { try? fm.removeItem(at: root) }
        let script = try detachedPayload(in: root)
        let owner = Process(); owner.executableURL = URL(fileURLWithPath: "/bin/bash")
        owner.arguments = ["-c", "\"$1\" /usr/bin/python3 \"$2\" \"$3\" & printf '%s' \"$!\" > \"$3/supervisor.pid\"; wait", "owner", launcher.path, script.path, root.path]
        owner.standardInput = FileHandle.nullDevice; owner.standardOutput = FileHandle.nullDevice; owner.standardError = FileHandle.nullDevice
        try owner.run()
        defer { if owner.isRunning { owner.terminate() } }
        try await waitFor(root.appendingPathComponent("worker.pid"))
        kill(owner.processIdentifier, SIGKILL); owner.waitUntilExit()
        let supervisor = try XCTUnwrap(Int32(String(contentsOf: root.appendingPathComponent("supervisor.pid"))))
        for _ in 0..<200 {
            if kill(supervisor, 0) != 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try assertGone(root.appendingPathComponent("supervisor.pid"))
        try assertGone(root.appendingPathComponent("leaf.pid"))
        try assertGone(root.appendingPathComponent("worker.pid"))
    }

    func testScopeShutdownWaitsForEveryJobAndRejectsNewJobs() async throws {
        let root = try folder(); defer { try? fm.removeItem(at: root) }
        let scope = ProcessScope()
        let scoped = ProcessRunner(launcher: launcher, scope: scope)
        let jobs = (0..<3).map { index in
            Task { try await scoped.run(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", "printf '%s' \"$$\" > \"$1\"; sleep 30", "fixture", root.appendingPathComponent("\(index).pid").path]) }
        }
        for index in 0..<3 { try await waitFor(root.appendingPathComponent("\(index).pid")) }
        scope.cancelAll(); await scope.waitUntilIdle()
        XCTAssertEqual(scope.activeCount, 0)
        for index in 0..<3 { try assertGone(root.appendingPathComponent("\(index).pid")) }
        for job in jobs { do { _ = try await job.value; XCTFail("Scope cancellation ignored") } catch { } }
        do { _ = try await scoped.run(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: []); XCTFail("Closed scope launched a new job") } catch is CancellationError { }
    }

    func testOwnedTimeoutKeepsOutputAndReapsItsDescendants() async throws {
        let root = try folder(); defer { try? fm.removeItem(at: root) }
        let result = try await ProcessRunner(launcher: launcher).run(executable: launcher, arguments: ["--timeout", "0.15", "/bin/bash", "-c",
            "printf before; /bin/sh -c 'trap \"\" TERM; sleep 30' & printf '%s' \"$!\" > \"$1\"; wait", "fixture", root.appendingPathComponent("leaf.pid").path])
        XCTAssertEqual(result.exitCode, 124, result.combinedText)
        XCTAssertEqual(result.text, "before")
        try assertGone(root.appendingPathComponent("leaf.pid"))
    }

    func testMetadataRefreshIsSkippedOutsideTheFeatureAndJoinedInsideIt() async throws {
        let root = try folder(); defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("Fixture.app"), withIntermediateDirectories: false)
        let engine = project.appendingPathComponent(".build/Engine")
        let script = """
        set -euo pipefail
        source "$ENGINE/bin/uninstall.sh"
        trap cleanup_temp_files EXIT
        get_path_size_kb() { printf started > "$HOME/started"; sleep 0.15; printf done > "$HOME/done"; printf 1; }
        printf '%s|0|org.fixture.reader|Fixture|en\\n' "$HOME/Fixture.app" > "$HOME/refresh"
        MOLE_GUI_APP_METADATA_REFRESH=0
        start_uninstall_metadata_refresh "$HOME/refresh"
        [[ ! -e "$HOME/started" ]] || exit 71
        printf '%s|0|org.fixture.reader|Fixture|en\\n' "$HOME/Fixture.app" > "$HOME/refresh"
        MOLE_GUI_APP_METADATA_REFRESH=1
        start_uninstall_metadata_refresh "$HOME/refresh"
        [[ -f "$HOME/done" ]] || exit 72
        printf joined
        """
        let result = try await ProcessRunner(launcher: launcher).run(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", script],
            environment: ["HOME": root.path, "ENGINE": engine.path, "MOLE_TEST_NO_AUTH": "1", "MO_NO_OPLOG": "1",
                          "MOLE_GUI_OWNED_JOBS": "1", "MOLE_GUI_TIMEOUT_LAUNCHER": launcher.path])
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "joined")
    }
}
