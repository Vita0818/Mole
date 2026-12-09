import XCTest
@testable import MoleCore

final class WiringTests: XCTestCase {
    private var project: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    private var original: URL { project.appendingPathComponent(".build/Engine") }
    private var runner: ProcessRunner { ProcessRunner(launcher: original.appendingPathComponent("process-group")) }
    private var fm: FileManager { .default }

    private func fixture() throws -> URL {
        let url = project.appendingPathComponent(".build/wiring-fixtures/\(UUID().uuidString)")
        try fm.createDirectory(at: url.appendingPathComponent("bin"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for file in ["bridge.sh", "gui-common.sh", "gui-candidates.sh", "gui-settings.sh", "gui-diagnostics.sh", "gui-clean.sh", "gui-apps.sh"] {
            try fm.copyItem(at: project.appendingPathComponent("Engine/\(file)"), to: url.appendingPathComponent(file))
        }
        return url
    }

    private func invoke(_ fixture: URL, _ action: String, _ arguments: [String] = [],
                        env: [String: String] = [:], input: Data? = nil) async throws -> CommandResult {
        var environment = ["MOLE_TEST_NO_AUTH": "1", "MO_NO_OPLOG": "1", "ORIGINAL_ENGINE": original.path, "FIXTURE_ROOT": fixture.path,
                           "XDG_CACHE_HOME": fixture.appendingPathComponent("cache").path, "MOLE_DELETE_LOG": fixture.appendingPathComponent("deletions.log").path]
        environment.merge(env) { _, new in new }
        return try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"),
                                    arguments: [fixture.appendingPathComponent("bridge.sh").path, action] + arguments,
                                    environment: environment, timeout: 90, input: input, terminalInput: action.hasPrefix("purge-"))
    }

    private func selection(_ pairs: [(String, String)], in folder: URL) throws -> URL {
        let file = folder.appendingPathComponent("selection-\(UUID().uuidString)")
        try WireRecords.selection(pairs).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    func testNULTransportPreservesNamesAndRejectsTruncatedRecords() throws {
        let path = "/tmp/a \"quoted\";$(literal)\nname"
        let data = Data((path + "\0" + "2048\0Downloads\0installer\0identity\0false\0true\0").utf8)
        let items = try CleanupCandidate.decode(data)
        XCTAssertEqual(items.first?.path, path)
        XCTAssertTrue(items.first?.selectedByDefault == true)
        XCTAssertThrowsError(try CleanupCandidate.decode(data.dropLast()))
        XCTAssertThrowsError(try CleanupCandidate.decode(Data("/x\0not-a-size\0group\0old\0id\0false\0true\0".utf8)))
        XCTAssertEqual(try WireRecords.decode(Data(), width: 3).count, 0)
    }

    private func cleanFixture() throws -> URL {
        let folder = try fixture()
        try fm.createDirectory(at: folder.appendingPathComponent("files"), withIntermediateDirectories: true)
        try """
        FIXTURE_REQUESTED_OPLOG="${MO_NO_OPLOG:-1}"
        MO_NO_OPLOG=1 source "$ORIGINAL_ENGINE/bin/clean.sh"
        export MO_NO_OPLOG="$FIXTURE_REQUESTED_OPLOG"
        append_log_line() { printf '%s\\n' "$2" >> "$FIXTURE_ROOT/operations.log"; }
        append_log_lines() { shift; printf '%s\\n' "$@" >> "$FIXTURE_ROOT/operations.log"; }
        is_path_whitelisted() { return 1; }
        fixture_clean_guard() {
            printf '%s\\n' "$1" >> "$FIXTURE_ROOT/guard-checked"
            [[ "${FIXTURE_GUARD_BLOCK:-0}" != 1 ]]
        }
        main() {
            export MOLE_CURRENT_COMMAND=clean
            [[ "$MOLE_DRY_RUN" == 1 && "$DRY_RUN" == true ]] || { : > "$FIXTURE_ROOT/owner-command-ran"; return 70; }
            CURRENT_SECTION=Fixture
            safe_clean_guarded fixture_clean_guard "$FIXTURE_ROOT"/files/* "Fixture files" || true
            record_dry_run_cleanup_target "$FIXTURE_ROOT/owner-managed.bin" 1 1 true
        }
        """.write(to: folder.appendingPathComponent("bin/clean.sh"), atomically: true, encoding: .utf8)
        try Data([65]).write(to: folder.appendingPathComponent("owner-managed.bin"))
        return folder
    }

    func testSelectedCleanupKeepsNewUnselectedAndOwnerManagedCandidates() async throws {
        let folder = try cleanFixture()
        defer { try? fm.removeItem(at: folder) }
        let chosen = folder.appendingPathComponent("files/one '; literal.cache")
        let keep = folder.appendingPathComponent("files/keep.cache")
        for file in [chosen, keep] { try Data([65]).write(to: file) }
        let scan = try await invoke(folder, "clean-preview", [folder.path])
        XCTAssertEqual(scan.exitCode, 0, scan.combinedText)
        let rows = try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("clean-identities.bin")), width: 2)
        XCTAssertEqual(Set(rows.map { $0[0] }), Set([chosen.path, keep.path]))
        let row = try XCTUnwrap(rows.first { $0[0] == chosen.path })
        let selected = try selection([(row[0], row[1])], in: folder)
        let added = folder.appendingPathComponent("files/new-after-preview.cache")
        try Data([66]).write(to: added)
        let log = folder.appendingPathComponent("operations.log")
        let run = try await invoke(folder, "clean-run", [folder.path, "--confirmed", selected.path], env: ["MO_NO_OPLOG": "0", "MOLE_OPERATIONS_LOG": log.path])
        XCTAssertEqual(run.exitCode, 0, run.combinedText)
        XCTAssertFalse(fm.fileExists(atPath: chosen.path))
        XCTAssertTrue(fm.fileExists(atPath: keep.path))
        XCTAssertTrue(fm.fileExists(atPath: added.path))
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("owner-managed.bin").path))
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("owner-command-ran").path))
        XCTAssertTrue(run.text.contains("已移除 1 项"), run.combinedText)
        XCTAssertFalse(run.text.contains("no actual cleanup"))
        let history = try String(contentsOf: log)
        XCTAssertTrue(history.contains("1 items"), history)
        XCTAssertEqual(history.components(separatedBy: "session started").count - 1, 1)
        XCTAssertFalse(history.contains("REMOVED " + added.path))
    }

    private func privilegedCleanFixture() throws -> URL {
        let folder = try cleanFixture()
        let source = try String(contentsOf: original.appendingPathComponent("lib/core/file_ops.sh"))
        let start = try XCTUnwrap(source.range(of: "safe_sudo_remove() {"))
        let end = try XCTUnwrap(source.range(of: "\n# ============================================================================", range: start.upperBound..<source.endIndex))
        let function = String(source[start.lowerBound..<end.lowerBound]).replacingOccurrences(of: "safe_sudo_remove() {", with: "fixture_original_safe_sudo_remove() {")
        try function.write(to: folder.appendingPathComponent("original-sudo.sh"), atomically: true, encoding: .utf8)
        let extra = """

        source "$FIXTURE_ROOT/original-sudo.sh"
        # Only this isolated fixture simulates the immutable-parent discovery
        # path. The original removal function still hard-refuses real sudo in
        # MOLE_TEST_NO_AUTH mode.
        gui_configure_auth() { :; }
        _mole_privileged_path_has_mutable_ancestor() { return 1; }
        safe_sudo_remove() {
            if [[ "$MOLE_DRY_RUN" != 1 ]]; then printf '%s\\0' "$@" >> "$FIXTURE_ROOT/privileged-calls"; fi
            fixture_original_safe_sudo_remove "$@"
        }
        safe_sudo_find_delete() { record_dry_run_cleanup_target "$FIXTURE_ROOT/owner-managed.bin" 1 1 true; }
        main() {
            export MOLE_CURRENT_COMMAND=clean
            CURRENT_SECTION=Fixture
            safe_sudo_remove "$FIXTURE_ROOT/files/admin.cache" 1 || true
            safe_sudo_find_delete
        }
        """
        let file = folder.appendingPathComponent("bin/clean.sh")
        try (String(contentsOf: file) + extra).write(to: file, atomically: true, encoding: .utf8)
        try Data([65]).write(to: folder.appendingPathComponent("files/admin.cache"))
        return folder
    }

    func testPrivilegedCleanupNeedsGlobalAuthorizationAndRetainsOriginalGuard() async throws {
        let folder = try privilegedCleanFixture()
        defer { try? fm.removeItem(at: folder) }
        let ordinary = try await invoke(folder, "clean-preview", [folder.path])
        XCTAssertEqual(ordinary.exitCode, 0, ordinary.combinedText)
        XCTAssertTrue(try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("clean-identities.bin")), width: 2).isEmpty)
        let authorized = ["LIUBAI_ADMIN": "1", "LIUBAI_AUTH_SESSION": "1"]
        let scan = try await invoke(folder, "clean-preview", [folder.path], env: authorized)
        XCTAssertEqual(scan.exitCode, 0, scan.combinedText)
        let rows = try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("clean-identities.bin")), width: 2)
        XCTAssertEqual(rows.count, 1)
        let target = folder.appendingPathComponent("files/admin.cache")
        XCTAssertEqual(rows.first?.first, target.path)
        let plan = try selection([(rows[0][0], rows[0][1])], in: folder)
        let result = try await invoke(folder, "clean-run", [folder.path, "--confirmed", plan.path], env: authorized)
        XCTAssertNotEqual(result.exitCode, 0, "Original no-auth guard must prevent a real privileged removal in this fixture")
        XCTAssertTrue(fm.fileExists(atPath: target.path))
        let calls = try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("privileged-calls")), width: 6)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0][0], target.path)
        XCTAssertFalse(calls[0][3].isEmpty)
        XCTAssertFalse(calls[0][4].isEmpty)
        XCTAssertFalse(calls[0][5].isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("owner-managed.bin").path))
    }

    func testChangedPrivilegedCleanupPlanIsRejectedBeforeCallingRemoval() async throws {
        let folder = try privilegedCleanFixture()
        defer { try? fm.removeItem(at: folder) }
        let env = ["LIUBAI_ADMIN": "1", "LIUBAI_AUTH_SESSION": "1"]
        let scan = try await invoke(folder, "clean-preview", [folder.path], env: env)
        XCTAssertEqual(scan.exitCode, 0, scan.combinedText)
        let rows = try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("clean-identities.bin")), width: 2)
        let row = try XCTUnwrap(rows.first)
        let plan = try selection([(row[0], row[1])], in: folder)
        try Data(repeating: 66, count: 32).write(to: folder.appendingPathComponent("files/admin.cache"))
        let result = try await invoke(folder, "clean-run", [folder.path, "--confirmed", plan.path], env: env)
        XCTAssertEqual(result.exitCode, 65, result.combinedText)
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("privileged-calls").path))
    }

    func testPrivilegedAnalyzerEntryOnlyDispatchesReadOnlyArguments() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let bridge = folder.appendingPathComponent("bridge.sh")
        try String(contentsOf: bridge).replacingOccurrences(of: "/usr/bin/sudo", with: "\"$GUI_ENGINE_ROOT/fake-sudo\"")
            .write(to: bridge, atomically: true, encoding: .utf8)
        let fake = folder.appendingPathComponent("fake-sudo")
        try "#!/bin/bash\nprintf '%s\\0' \"$@\" > \"$FIXTURE_ROOT/dispatched\"\n".write(to: fake, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let env = ["LIUBAI_ADMIN": "1", "LIUBAI_AUTH_SESSION": "1", "MOLE_TEST_NO_AUTH": "0"]
        let unauthorized = try await invoke(folder, "analyze-read", ["cached"], env: ["LIUBAI_ADMIN": "1", "MOLE_TEST_NO_AUTH": "0"])
        XCTAssertEqual(unauthorized.exitCode, 77)
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("dispatched").path))
        for args in [["--gui-trash-run"], ["fresh", "relative"], ["fresh", "/tmp", "--confirmed"]] {
            let result = try await invoke(folder, "analyze-read", args, env: env)
            XCTAssertEqual(result.exitCode, 64, result.combinedText)
            XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("dispatched").path))
        }
        let literal = "/tmp/quoted '; $(literal) folder"
        let allowed = try await invoke(folder, "analyze-read", ["fresh", literal], env: env)
        XCTAssertEqual(allowed.exitCode, 0, allowed.combinedText)
        let args = try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("dispatched")), width: 1).map { $0[0] }
        XCTAssertEqual(Array(args.suffix(4)), [folder.appendingPathComponent("bin/analyze-go").path, "--gui-analyze", "fresh", literal])
        XCTAssertFalse(args.contains("--gui-trash-run"))
    }

    func testGUIAnalysisDoesNotCreateOrRewriteUserCaches() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let home = folder.appendingPathComponent("home")
        let target = folder.appendingPathComponent("scan")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try Data([65]).write(to: target.appendingPathComponent("keep.txt"))
        for mode in ["fresh", "cached"] {
            let result = try await runner.run(executable: original.appendingPathComponent("bin/analyze-go"),
                arguments: ["--gui-analyze", mode, target.path],
                environment: ["HOME": home.path, "XDG_CACHE_HOME": home.appendingPathComponent(".cache").path], timeout: 20)
            XCTAssertEqual(result.exitCode, 0, result.combinedText)
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: home.path).isEmpty, "GUI analysis must leave HOME unchanged before it can run with elevated privileges")
            XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("keep.txt")), Data([65]))
        }
    }

    func testSelectedCleanupRejectsChangedPlanBeforeDeletingAnyItem() async throws {
        let folder = try cleanFixture()
        defer { try? fm.removeItem(at: folder) }
        let first = folder.appendingPathComponent("files/a.cache"), changed = folder.appendingPathComponent("files/b.cache")
        for file in [first, changed] { try Data([65]).write(to: file) }
        let scan = try await invoke(folder, "clean-preview", [folder.path])
        XCTAssertEqual(scan.exitCode, 0, scan.combinedText)
        let rows = try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("clean-identities.bin")), width: 2)
        XCTAssertEqual(rows.count, 2)
        let selected = try selection(rows.map { ($0[0], $0[1]) }, in: folder)
        try Data([66, 67]).write(to: changed)
        let run = try await invoke(folder, "clean-run", [folder.path, "--confirmed", selected.path])
        XCTAssertEqual(run.exitCode, 65, run.combinedText)
        XCTAssertTrue(fm.fileExists(atPath: first.path))
        XCTAssertEqual(try Data(contentsOf: changed), Data([66, 67]))
    }

    func testSelectedCleanupRechecksOriginalGuardAndLeavesRefusedFile() async throws {
        let folder = try cleanFixture()
        defer { try? fm.removeItem(at: folder) }
        let chosen = folder.appendingPathComponent("files/guarded.cache")
        try Data([65]).write(to: chosen)
        let scan = try await invoke(folder, "clean-preview", [folder.path])
        XCTAssertEqual(scan.exitCode, 0, scan.combinedText)
        let rows = try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("clean-identities.bin")), width: 2)
        let row = try XCTUnwrap(rows.first)
        let selected = try selection([(row[0], row[1])], in: folder)
        try fm.removeItem(at: folder.appendingPathComponent("guard-checked"))
        let run = try await invoke(folder, "clean-run", [folder.path, "--confirmed", selected.path], env: ["FIXTURE_GUARD_BLOCK": "1"])
        XCTAssertNotEqual(run.exitCode, 0, run.combinedText)
        XCTAssertTrue(fm.fileExists(atPath: chosen.path))
        XCTAssertTrue(run.text.contains("跳过 1 项"), run.combinedText)
        XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent("guard-checked")).contains(chosen.path))
    }

    func testInstallerUsesOriginalScanAndDeletePlanOnIsolatedFiles() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let wrapper = """
        MOLE_TEST_MODE=1 source "$ORIGINAL_ENGINE/bin/installer.sh"
        scan_all_installers() { scan_installers_in_path "$FIXTURE_ROOT/installers"; }
        """
        try wrapper.write(to: folder.appendingPathComponent("bin/installer.sh"), atomically: true, encoding: .utf8)
        let artifacts = folder.appendingPathComponent("installers")
        try fm.createDirectory(at: artifacts, withIntermediateDirectories: false)
        let first = artifacts.appendingPathComponent("one '; literal.dmg")
        let second = artifacts.appendingPathComponent("keep.pkg")
        let ordinary = artifacts.appendingPathComponent("document.txt")
        for file in [first, second, ordinary] { try Data(repeating: 65, count: 2048).write(to: file) }
        let scan = try await invoke(folder, "installer-scan", [folder.path])
        XCTAssertEqual(scan.exitCode, 0, scan.combinedText)
        let items = try CleanupCandidate.decode(Data(contentsOf: folder.appendingPathComponent("candidates.bin")))
        XCTAssertEqual(Set(items.map(\.path)), Set([first.path, second.path]))
        let selected = try XCTUnwrap(items.first { $0.path == first.path })
        let file = try selection([selected.selection], in: folder)
        let denied = try await invoke(folder, "installer-run", [file.path])
        XCTAssertEqual(denied.exitCode, 64)
        XCTAssertTrue(fm.fileExists(atPath: first.path))
        let executed = try await invoke(folder, "installer-run", [file.path, "--confirmed"])
        XCTAssertEqual(executed.exitCode, 0, executed.combinedText)
        XCTAssertFalse(fm.fileExists(atPath: first.path))
        XCTAssertTrue(fm.fileExists(atPath: second.path))
        XCTAssertTrue(fm.fileExists(atPath: ordinary.path))
    }

    func testChangedInstallerIsRejectedBeforeAnyDeletion() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        try "MOLE_TEST_MODE=1 source \"$ORIGINAL_ENGINE/bin/installer.sh\"\nscan_all_installers() { scan_installers_in_path \"$FIXTURE_ROOT\"; }\n"
            .write(to: folder.appendingPathComponent("bin/installer.sh"), atomically: true, encoding: .utf8)
        let path = folder.appendingPathComponent("changed.dmg")
        try Data([1]).write(to: path)
        let scan = try await invoke(folder, "installer-scan", [folder.path])
        XCTAssertEqual(scan.exitCode, 0, scan.combinedText)
        let item = try XCTUnwrap(CleanupCandidate.decode(Data(contentsOf: folder.appendingPathComponent("candidates.bin"))).first)
        let file = try selection([item.selection], in: folder)
        try Data([2, 3, 4]).write(to: path)
        let result = try await invoke(folder, "installer-run", [file.path, "--confirmed"])
        XCTAssertEqual(result.exitCode, 65, result.combinedText)
        XCTAssertEqual(try Data(contentsOf: path), Data([2, 3, 4]))
    }

    func testPurgePreservesOriginalProtectionAndOnlyRemovesSelectedArtifact() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let wrapper = """
        source "$ORIGINAL_ENGINE/lib/core/common.sh"
        source "$ORIGINAL_ENGINE/lib/clean/purge_shared.sh"
        mole_purge_read_paths_config() { printf '%s\\n' "$FIXTURE_ROOT/projects"; }
        MOLE_SKIP_MAIN=1 source "$ORIGINAL_ENGINE/bin/purge.sh"
        """
        try wrapper.write(to: folder.appendingPathComponent("bin/purge.sh"), atomically: true, encoding: .utf8)
        let root = folder.appendingPathComponent("projects")
        for name in ["old-a", "old-b", "recent", "protected"] {
            let projectURL = root.appendingPathComponent(name)
            let target = projectURL.appendingPathComponent("target")
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try "[package]\nname=\"fixture\"\nversion=\"0.1.0\"\n".write(to: projectURL.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
            let file = target.appendingPathComponent(name == "protected" ? "deploy-keypair.json" : "build.bin")
            try Data(repeating: 65, count: 8192).write(to: file)
            if name != "recent" {
                let date = Date(timeIntervalSinceNow: -20 * 86400)
                try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
                try fm.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
            }
        }
        let scan = try await invoke(folder, "purge-scan", [folder.path, "1"])
        XCTAssertEqual(scan.exitCode, 0, scan.combinedText)
        let items = try CleanupCandidate.decode(Data(contentsOf: folder.appendingPathComponent("candidates.bin")))
        XCTAssertFalse(items.contains { $0.path.contains("/protected/") }, scan.combinedText)
        let old = try XCTUnwrap(items.first { $0.path.contains("/old-a/") }, scan.combinedText)
        XCTAssertEqual(old.activity, "old")
        let recent = try XCTUnwrap(items.first { $0.path.contains("/recent/") })
        XCTAssertFalse(recent.selectedByDefault)
        let file = try selection([old.selection], in: folder)
        let denied = try await invoke(folder, "purge-run", [file.path])
        XCTAssertEqual(denied.exitCode, 64)
        let result = try await invoke(folder, "purge-run", [file.path, "--confirmed"])
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("old-b/target/build.bin").path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("protected/target/deploy-keypair.json").path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("recent/target/build.bin").path))
    }

    func testOriginalHistoryJSONReadsExplicitFixtureLogs() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        try fm.copyItem(at: original.appendingPathComponent("bin/history.sh"), to: folder.appendingPathComponent("bin/history.sh"))
        try fm.createSymbolicLink(at: folder.appendingPathComponent("lib"), withDestinationURL: original.appendingPathComponent("lib"))
        let operations = folder.appendingPathComponent("operations.log")
        let deletions = folder.appendingPathComponent("deletions.log")
        try """
        # ========== clean session started at 2026-09-12 10:00:00 ==========
        [2026-09-12 10:00:01] [clean] REMOVED /tmp/fixture (4KB)
        # ========== clean session ended at 2026-09-12 10:00:02, 1 items, 4KB ==========

        """.write(to: operations, atomically: true, encoding: .utf8)
        try "2026-09-12T10:00:02+0000\ttrash\t4\tok\t/tmp/fixture\n".write(to: deletions, atomically: true, encoding: .utf8)
        let result = try await invoke(folder, "history", ["200"], env: ["MOLE_OPERATIONS_LOG": operations.path, "MOLE_DELETE_LOG": deletions.path])
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        let history = try MoleEngine.parse(MoleHistory.self, data: result.output)
        XCTAssertEqual(history.sessions.first?.command, "clean")
        XCTAssertEqual(history.sessions.first?.actions["removed"], 1)
        XCTAssertEqual(history.deletions.first?.path, "/tmp/fixture")
    }

    func testTrashAdapterUsesOriginalPolicyAndRejectsChangedPlan() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("inspect.txt")
        try Data([1]).write(to: file)
        let engine = MoleEngine(root: original)
        let plan = try await engine.trashPreview([file.path])
        XCTAssertEqual(plan.items.first?.path, file.path)
        do { _ = try await engine.trashPreview(["/System"]); XCTFail("System path must be refused by the original analyzer") } catch { }
        let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase
        let selectionURL = folder.appendingPathComponent("trash-plan")
        try encoder.encode(plan).write(to: selectionURL)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: selectionURL.path)
        try Data([2, 3]).write(to: file)
        let result = try await runner.run(executable: original.appendingPathComponent("bin/analyze-go"), arguments: ["--gui-trash-run", selectionURL.path, "--confirmed"], environment: ["MOLE_TEST_NO_AUTH": "1"], timeout: 10)
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertTrue(result.combinedText.contains("changed since preview"), result.combinedText)
        XCTAssertTrue(fm.fileExists(atPath: file.path))
    }

    func testStreamingFramingAndCancellation() async throws {
        var frames = [String]()
        for try await line in runner.lines(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", "printf '{\"a\":'; printf '1}\\n{\"a\":2}\\n'"]) {
            frames.append(String(decoding: line, as: UTF8.self))
        }
        XCTAssertEqual(frames, ["{\"a\":1}", "{\"a\":2}"])
        let task = Task {
            for try await _ in runner.lines(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", "sleep 30"]) { }
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        _ = try? await task.value
        XCTAssertTrue(task.isCancelled)
    }

    func testWatchDeliversFirstFrameWhileProducerIsStillRunning() async throws {
        let received = expectation(description: "first live frame")
        let task = Task {
            for try await _ in runner.lines(executable: URL(fileURLWithPath: "/bin/bash"),
                arguments: ["-c", "printf '{\"live\":true}\\n'; sleep 30"]) {
                received.fulfill()
            }
        }
        await fulfillment(of: [received], timeout: 2)
        task.cancel()
        _ = try? await task.value
    }

    func testWatchAlsoDeliversEngineDiagnostics() async throws {
        let received = expectation(description: "engine diagnostic")
        for try await _ in runner.lines(executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: ["-c", "printf '{\"sample\":1}\\n'; printf 'probe unavailable\\n' >&2"],
            onDiagnostic: { message in
                XCTAssertTrue(message.contains("probe unavailable"))
                received.fulfill()
            }) { }
        await fulfillment(of: [received], timeout: 2)
    }

    func testCredentialPipeAndNoAuthGuard() async throws {
        let result = try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", "IFS= read -r input; [[ $input == 'fixture-secret' && ! -t 0 ]] || exit 2; exec 3< /dev/tty; [[ -t 3 ]] || exit 3; printf accepted"], environment: ["SHELLOPTS": "xtrace"], input: Data("fixture-secret\n".utf8))
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "accepted")
        XCTAssertFalse(result.combinedText.contains("fixture-secret"))
        let denied = try await invoke(original, "maintenance-preview", ["cache_refresh"], env: ["LIUBAI_ADMIN": "1"], input: Data("fixture-secret\n".utf8))
        XCTAssertEqual(denied.exitCode, 77, denied.combinedText)
        XCTAssertFalse(denied.combinedText.contains("fixture-secret"))
    }

    func testConfigurationWriterReceivesLiteralRulesAndRequiresConfirmation() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let manage = folder.appendingPathComponent("lib/manage")
        try fm.createDirectory(at: manage, withIntermediateDirectories: true)
        try """
        cleanup_temp_files() { :; }
        load_whitelist() { CURRENT_WHITELIST_PATTERNS=("~/Library/Caches/keep*"); }
        save_whitelist_patterns() { printf '%s\\0' "$@" > "$FIXTURE_ROOT/saved"; }
        """.write(to: manage.appendingPathComponent("whitelist.sh"), atomically: true, encoding: .utf8)
        let read = try await invoke(folder, "config-read", ["clean"])
        XCTAssertEqual(read.exitCode, 0, read.combinedText)
        XCTAssertTrue(read.text.contains("~/Library/Caches/keep*"))
        let rule = "~/Library/Caches/a;$(touch SHOULD_NOT_EXIST)"
        let refused = try await invoke(folder, "config-write", ["clean", rule])
        XCTAssertEqual(refused.exitCode, 64)
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("saved").path))
        let saved = try await invoke(folder, "config-write", ["clean", "--confirmed", rule])
        XCTAssertEqual(saved.exitCode, 0, saved.combinedText)
        XCTAssertEqual(try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("saved")), width: 1).map { $0[0] }, ["clean", rule])
    }

    func testSnapshotDecodesExistingCLIFieldsWithoutInventingMissingMetrics() throws {
        let json = #"{"host":"fixture","uptime":"1h","hardware":{"model":"Mac","cpu_model":"Apple","total_ram":"24 GB","os_version":"macOS"},"cpu":{"usage":10,"core_count":8,"load1":1.2},"memory":{"used":1024,"total":2048,"used_percent":50,"pressure":"normal","swap_used":12},"disks":[],"health_score":95,"disk_io":{"read_rate":1.2,"write_rate":3.4},"network_history":{"rx_history":[1,2],"tx_history":[0,1]},"zombie_count":0,"process_stale":true,"process_alerts":[{"pid":123,"name":"build","cpu":150,"threshold":100,"window":"5m","triggered_at":"2026-09-12T10:00:00Z","status":"active"}]}"#
        let snapshot = try MoleEngine.parse(SystemSnapshot.self, data: Data(json.utf8))
        XCTAssertEqual(snapshot.diskIo?.writeRate, 3.4)
        XCTAssertEqual(snapshot.processAlerts?.first?.cpu, 150)
        XCTAssertEqual(snapshot.networkHistory?.rxHistory, [1, 2])
        XCTAssertEqual(snapshot.zombieCount, 0)
        XCTAssertNil(snapshot.thermal)
        XCTAssertNil(snapshot.batteries)
    }

    func testOriginalPerformanceDiagnosisRunsInReadOnlyMode() async throws {
        let result = try await invoke(original, "maintenance-diagnostics", [], env: [
            "MOLE_OPTIMIZE_PS_SAMPLE_1": "1 idle 0.0", "MOLE_OPTIMIZE_PS_SAMPLE_2": "1 idle 0.0"
        ])
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertTrue(result.text.contains("PERFORMANCE DIAGNOSIS"))
        XCTAssertFalse(result.combinedText.contains("command not found"))
    }

    func testAnalysisStreamsOriginalModelAndFreshScanBypassesItsCache() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let target = folder.appendingPathComponent("analysis")
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let file = target.appendingPathComponent("a literal '; file.txt")
        try Data(repeating: 65, count: 2048).write(to: file)
        let engine = MoleEngine(root: original)
        var frames = [AnalysisFrame]()
        for try await data in engine.watchAnalysis(target, fresh: true) {
            frames.append(try MoleEngine.parse(AnalysisFrame.self, data: data))
        }
        XCTAssertTrue(frames.contains { $0.scanning }, "Must deliver progress before completion")
        let final = try XCTUnwrap(frames.last)
        XCTAssertFalse(final.scanning)
        XCTAssertNil(final.error)
        XCTAssertEqual(final.analysis.entries?.first?.path, file.path)
        XCTAssertEqual(final.analysis.totalSize, 2048)
        let originalJSON = try await engine.rawAnalysis(target)
        XCTAssertEqual(try MoleEngine.parse(DiskAnalysis.self, data: originalJSON).totalSize, final.analysis.totalSize)
        try Data(repeating: 66, count: 8192).write(to: file)
        var refreshed: AnalysisFrame?
        for try await data in engine.watchAnalysis(target, fresh: true) { refreshed = try MoleEngine.parse(AnalysisFrame.self, data: data) }
        XCTAssertEqual(refreshed?.analysis.totalSize, 8192)
        XCTAssertEqual(refreshed?.scanning, false)
    }

    func testAnalysisMissingPathFailsWithoutACompletedFrame() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        var complete = false
        do {
            for try await data in MoleEngine(root: original).watchAnalysis(folder.appendingPathComponent("missing"), fresh: true) {
                let frame = try MoleEngine.parse(AnalysisFrame.self, data: data)
                if !frame.scanning && frame.error == nil { complete = true }
            }
            XCTFail("Missing scan target should fail")
        } catch { }
        XCTAssertFalse(complete)
    }

    func testAnalysisReportsUnreadableDescendantAndRecoversAfterRefresh() async throws {
        let folder = try fixture()
        let blocked = folder.appendingPathComponent("nested/unreadable")
        try fm.createDirectory(at: blocked, withIntermediateDirectories: true)
        try Data(repeating: 65, count: 1_048_576).write(to: blocked.appendingPathComponent("must-not-appear-empty.bin"))
        try Data(repeating: 66, count: 4096).write(to: folder.appendingPathComponent("visible.bin"))
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path); try? fm.removeItem(at: folder) }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: blocked.path)
        do {
            _ = try fm.contentsOfDirectory(atPath: blocked.path)
            throw XCTSkip("This host can read mode-000 directories; it cannot exercise permission denial.")
        } catch is CocoaError { }
        let engine = MoleEngine(root: original)
        for fresh in [true, false] {
            var final: AnalysisFrame?
            for try await data in engine.watchAnalysis(folder, fresh: fresh) {
                final = try MoleEngine.parse(AnalysisFrame.self, data: data)
            }
            let analysis = try XCTUnwrap(final?.analysis)
            XCTAssertTrue(analysis.hasIncompleteResults, "Permission denial must not be reported as a successful empty scan")
            XCTAssertFalse(analysis.permitsRemoval)
            XCTAssertTrue(analysis.hasReadIssue(at: folder.appendingPathComponent("nested").path))
            XCTAssertTrue(analysis.readIssues?.contains { $0.path == blocked.path && $0.kind == "permission" } == true)
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path)
        var recovered: AnalysisFrame?
        for try await data in engine.watchAnalysis(folder, fresh: true) {
            recovered = try MoleEngine.parse(AnalysisFrame.self, data: data)
        }
        let analysis = try XCTUnwrap(recovered?.analysis)
        XCTAssertFalse(analysis.hasIncompleteResults)
        XCTAssertTrue(analysis.permitsRemoval)
        XCTAssertGreaterThanOrEqual(analysis.entries?.first { $0.name == "nested" }?.size ?? 0, 1_048_576)
    }

    func testFoldedAnalysisReportsPartialDuOutputAsIncomplete() async throws {
        let folder = try fixture()
        let folded = folder.appendingPathComponent("node_modules")
        let blocked = folded.appendingPathComponent("unreadable")
        try fm.createDirectory(at: blocked, withIntermediateDirectories: true)
        try Data(repeating: 65, count: 1_048_576).write(to: blocked.appendingPathComponent("hidden.bin"))
        try Data(repeating: 66, count: 4096).write(to: folded.appendingPathComponent("visible.bin"))
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path); try? fm.removeItem(at: folder) }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: blocked.path)
        do {
            _ = try fm.contentsOfDirectory(atPath: blocked.path)
            throw XCTSkip("This host cannot exercise permission denial.")
        } catch is CocoaError { }
        var final: AnalysisFrame?
        for try await data in MoleEngine(root: original).watchAnalysis(folder, fresh: true) {
            final = try MoleEngine.parse(AnalysisFrame.self, data: data)
        }
        let analysis = try XCTUnwrap(final?.analysis)
        XCTAssertTrue(analysis.hasIncompleteResults)
        XCTAssertTrue(analysis.hasReadIssue(at: folded.path))
        XCTAssertFalse(analysis.permitsRemoval)
        XCTAssertGreaterThan(analysis.entries?.first { $0.name == "node_modules" }?.size ?? 0, 0)
    }

    func testLiveAnalysisRetainsMoreThanThirtyRowsOnColdAndWarmScans() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let target = folder.appendingPathComponent("many")
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        for index in 0..<45 { try Data(repeating: 65, count: index + 1).write(to: target.appendingPathComponent("file-\(index).txt")) }
        for fresh in [true, false] {
            var final: AnalysisFrame?
            for try await data in MoleEngine(root: original).watchAnalysis(target, fresh: fresh) { final = try MoleEngine.parse(AnalysisFrame.self, data: data) }
            XCTAssertEqual(final?.analysis.entries?.count, 45, "A terminal top-30 limit must not truncate the GUI")
            XCTAssertEqual(final?.scanning, false)
        }
    }

    func testApplicationUsageMetadataUsesExactPathsAndUnknownsSortLast() throws {
        let apps = try MoleEngine.parse([InstalledApp].self, data: Data(#"[{"name":"Alpha","bundle_id":"a","source":"App","uninstall_name":"Alpha","path":"/apps/A.app","size":"1KB"},{"name":"Beta","bundle_id":"b","source":"App","uninstall_name":"Beta","path":"/apps/B.app","size":"9KB"},{"name":"Unknown","bundle_id":"u","source":"App","uninstall_name":"Unknown","path":"/apps/U.app","size":"--"}]"#.utf8))
        let data = Data("/apps/A.app\0\(100)\0Yesterday\0\(5)\0/apps/B.app\0\(200)\0Today\0\(2)\0".utf8)
        let result = try ApplicationMetadata.attach(data, to: apps)
        XCTAssertEqual(result[0].sizeBytes, 5120)
        XCTAssertEqual(ApplicationSort.size.sorted(result, ascending: false).first?.name, "Alpha")
        XCTAssertEqual(ApplicationSort.name.sorted(result, ascending: false).first?.name, "Unknown")
        XCTAssertEqual(ApplicationSort.lastUsed.sorted(result, ascending: true).map(\.name), ["Alpha", "Beta", "Unknown"])
        XCTAssertEqual(ApplicationSort.lastUsed.sorted(result, ascending: false).map(\.name), ["Beta", "Alpha", "Unknown"])
        XCTAssertThrowsError(try ApplicationMetadata.attach(data.dropLast(), to: apps))
    }

    func testCandidateInvertAndProjectSkipDoNotAffectOtherProjects() throws {
        let records = ["/a/target", "/a/build", "/b/target"].enumerated().map { index, path in
            path + "\0\(1)\0" + (index < 2 ? "/a" : "/b") + "\0old\0id\0false\0true\0"
        }.joined()
        let items = try CleanupCandidate.decode(Data(records.utf8))
        let selection: Set<String> = ["/a/target", "/b/target"]
        XCTAssertEqual(CandidateSelection.invert(selection, visible: Array(items.prefix(2))), ["/a/build", "/b/target"])
        XCTAssertEqual(CandidateSelection.skipProject("/a", selection: selection, items: items), ["/b/target"])
    }

    func testAnalyzerBatchOpenUsesLiteralArgumentsAndOriginalValidation() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let opener = folder.appendingPathComponent("bin/open")
        try "#!/bin/bash\nprintf '%s\\0' \"$@\" >> \"$FIXTURE_ROOT/opened\"\n".write(to: opener, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: opener.path)
        let paths = [folder.appendingPathComponent("space name.txt").path, folder.appendingPathComponent("quote '; literal.txt").path]
        for path in paths { try Data([1]).write(to: URL(fileURLWithPath: path)) }
        let environment = ["PATH": folder.appendingPathComponent("bin").path + ":/usr/bin:/bin", "FIXTURE_ROOT": folder.path]
        let result = try await runner.run(executable: original.appendingPathComponent("bin/analyze-go"), arguments: ["--gui-reveal"] + paths, environment: environment)
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("opened")), width: 1).map { $0[0] }, ["-R", paths[0], "-R", paths[1]])
        let tooMany = try await runner.run(executable: original.appendingPathComponent("bin/analyze-go"), arguments: ["--gui-open"] + Array(repeating: paths[0], count: 21), environment: environment)
        XCTAssertNotEqual(tooMany.exitCode, 0)
        let invalid = try await runner.run(executable: original.appendingPathComponent("bin/analyze-go"), arguments: ["--gui-open", "relative-file"], environment: environment)
        XCTAssertNotEqual(invalid.exitCode, 0)
        XCTAssertEqual(try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("opened")), width: 1).count, 4)
    }

    func testAppBridgeExposesMetadataWithoutRescanningAndPropagatesDebug() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        try """
        cleanup_temp_files() { :; }
        create_temp_file() { mktemp "$GUI_ENGINE_ROOT/probe.XXXXXX"; }
        uninstall_list_apps() {
            [[ "$MO_DEBUG" == 1 ]] || return 9
            apps_data=("123|/Applications/Fixture.app|Fixture|org.fixture|2KB|Yesterday|2")
            printf '[]'
        }
        """.write(to: folder.appendingPathComponent("bin/uninstall.sh"), atomically: true, encoding: .utf8)
        let result = try await invoke(folder, "apps", [folder.path], env: ["LIUBAI_DEBUG": "1"])
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "[]")
        XCTAssertEqual(try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("app-metadata.bin")), width: 4), [["/Applications/Fixture.app", "123", "Yesterday", "2"]])
    }

    func testMountedImageOfferRevalidatesThenUsesOriginalDetach() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        for subdir in ["core", "optimize", "manage"] {
            try fm.createDirectory(at: folder.appendingPathComponent("lib/\(subdir)"), withIntermediateDirectories: true)
        }
        try "source \"$ORIGINAL_ENGINE/lib/core/common.sh\"\n".write(to: folder.appendingPathComponent("lib/core/common.sh"), atomically: true, encoding: .utf8)
        try "source \"$ORIGINAL_ENGINE/lib/manage/whitelist.sh\"\n".write(to: folder.appendingPathComponent("lib/manage/whitelist.sh"), atomically: true, encoding: .utf8)
        try """
        source "$ORIGINAL_ENGINE/lib/optimize/diagnostics.sh"
        gui_fingerprint() { cat "$FIXTURE_ROOT/identity"; }
        run_with_timeout() {
            if [[ "$3" == info ]]; then cat "$FIXTURE_ROOT/hdi-info"; return; fi
            if [[ "$3" == detach ]]; then
                printf '%s' "$4" >> "$FIXTURE_ROOT/detached"
                [[ "${FIXTURE_DETACH_FAIL:-0}" != 1 ]] || return 1
                : > "$FIXTURE_ROOT/hdi-info"
                return 0
            fi
            return 1
        }
        """.write(to: folder.appendingPathComponent("lib/optimize/diagnostics.sh"), atomically: true, encoding: .utf8)
        let mount = "/Volumes/Liubai fixture"
        let image = folder.appendingPathComponent("image ; literal.dmg").path
        let info = "================================================\nimage-path : \(image)\n/dev/disk99 Apple_HFS \(mount)\n"
        try info.write(to: folder.appendingPathComponent("hdi-info"), atomically: true, encoding: .utf8)
        try "original".write(to: folder.appendingPathComponent("identity"), atomically: true, encoding: .utf8)
        let env = ["MOLE_OPTIMIZE_PS_SAMPLE_1": "50 /usr/libexec/syspolicyd", "MOLE_OPTIMIZE_PS_SAMPLE_2": "50 /usr/libexec/syspolicyd", "MOLE_OPTIMIZE_HDIUTIL_INFO": info]
        let report = try await invoke(folder, "maintenance-diagnostics", [folder.path], env: env)
        XCTAssertEqual(report.exitCode, 0, report.combinedText)
        let images = try MountedImage.decode(Data(contentsOf: folder.appendingPathComponent("mounted-images.bin")))
        XCTAssertEqual(images.count, 1, report.combinedText)
        let selected = try XCTUnwrap(images.first)
        let file = try selection([selected.selection], in: folder)
        let noConfirmation = try await invoke(folder, "maintenance-detach", [file.path])
        XCTAssertEqual(noConfirmation.exitCode, 64)
        try "changed".write(to: folder.appendingPathComponent("identity"), atomically: true, encoding: .utf8)
        let changed = try await invoke(folder, "maintenance-detach", [file.path, "--confirmed"])
        XCTAssertEqual(changed.exitCode, 65, changed.combinedText)
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("detached").path))
        try "original".write(to: folder.appendingPathComponent("identity"), atomically: true, encoding: .utf8)
        let failed = try await invoke(folder, "maintenance-detach", [file.path, "--confirmed"], env: ["FIXTURE_DETACH_FAIL": "1"])
        XCTAssertNotEqual(failed.exitCode, 0, failed.combinedText)
        let success = try await invoke(folder, "maintenance-detach", [file.path, "--confirmed"])
        XCTAssertEqual(success.exitCode, 0, success.combinedText)
        XCTAssertTrue(success.text.contains("Detached"), success.text)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("detached")), mount + mount)
    }
}
