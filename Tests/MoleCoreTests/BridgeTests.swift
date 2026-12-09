import XCTest
@testable import MoleCore

/// Execute the production adapter against isolated, non-destructive engine fixtures.
/// No test invokes cleanup, uninstall or maintenance against the real machine.
final class BridgeTests: XCTestCase {
    private var project: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var launcher: URL { project.appendingPathComponent(".build/Engine/process-group") }
    private func fixture(_ script: String, filename: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("liubai-adapter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: project.appendingPathComponent("Engine/bridge.sh"), to: folder.appendingPathComponent("bridge.sh"))
        for name in ["gui-common.sh", "gui-candidates.sh", "gui-settings.sh", "gui-clean.sh", "gui-apps.sh"] {
            try FileManager.default.copyItem(at: project.appendingPathComponent("Engine/\(name)"), to: folder.appendingPathComponent(name))
        }
        let logging = "\nlog_operation_session_start() { :; }\nlog_operation_session_end() { :; }\nlog_operation() { :; }\n"
        let temporaryFiles = "\ncreate_temp_file() { mktemp \"$GUI_ENGINE_ROOT/probe.XXXXXX\"; }\ncleanup_temp_files() { :; }\n"
        try (script + logging + temporaryFiles).write(to: folder.appendingPathComponent("bin/\(filename).sh"), atomically: true, encoding: .utf8)
        if filename == "optimize" {
            for dir in ["lib/core", "lib/optimize", "lib/manage"] {
                try FileManager.default.createDirectory(at: folder.appendingPathComponent(dir), withIntermediateDirectories: true)
            }
            for file in ["lib/core/common.sh", "lib/optimize/diagnostics.sh", "lib/optimize/maintenance.sh"] {
                try ("cleanup_temp_files() { :; }\nstop_sudo_session() { :; }\n" + logging).write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
            }
            try FileManager.default.copyItem(at: project.appendingPathComponent("upstream/Mole/lib/optimize/catalog.sh"), to: folder.appendingPathComponent("lib/optimize/catalog.sh"))
            try "load_whitelist() { :; }\n".write(to: folder.appendingPathComponent("lib/manage/whitelist.sh"), atomically: true, encoding: .utf8)
            try script.write(to: folder.appendingPathComponent("lib/optimize/tasks.sh"), atomically: true, encoding: .utf8)
        }
        return folder
    }
    private func invoke(_ folder: URL, _ arguments: [String]) async throws -> CommandResult {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: launcher.path))
        return try await ProcessRunner(launcher: launcher).run(executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [folder.appendingPathComponent("bridge.sh").path] + arguments,
            environment: ["MOLE_TEST_NO_AUTH": "1", "MO_NO_OPLOG": "1"], timeout: 10)
    }

    func testCleanPreviewStaysReadOnlyAndLegacyUnboundedRunIsRejected() async throws {
        let folder = try fixture("""
        main() {
            printf 'dry=%s\\n' "$MOLE_DRY_RUN"
            if [[ "$MOLE_DRY_RUN" == 1 ]]; then
                printf '=== Example ===\\n/tmp/fixture  # 4KB\\n' > "$CLEAN_PREVIEW_FINAL_FILE"
            fi
        }
        """, filename: "clean")
        defer { try? FileManager.default.removeItem(at: folder) }
        let preview = try await invoke(folder, ["clean-preview", folder.path])
        XCTAssertEqual(preview.exitCode, 0, preview.combinedText)
        XCTAssertEqual(preview.text, "dry=1\n")
        XCTAssertEqual(CleanupPreview(text: try String(contentsOf: folder.appendingPathComponent("clean-preview.txt"))).items.count, 1)
        let rejected = try await invoke(folder, ["clean-run", folder.path])
        XCTAssertEqual(rejected.exitCode, 64)
        let confirmed = try await invoke(folder, ["clean-run", folder.path, "--confirmed"])
        XCTAssertEqual(confirmed.exitCode, 64)
        XCTAssertFalse(confirmed.text.contains("dry=0"))
    }

    func testUninstallSelectsOnlyTheExactPathAndKeepsSiblingInventory() async throws {
        let folder = try fixture("""
        scan_applications() { printf '%s' "$GUI_ENGINE_ROOT/inventory"; }
        load_applications() {
            apps_data=(
                "0|$GUI_ENGINE_ROOT/Reader.app|Reader|com.fixture.reader|4KB|never|App"
                "1|$GUI_ENGINE_ROOT/Reader Pro.app|Reader Pro|com.fixture.reader|4KB|never|App"
            )
        }
        batch_uninstall_applications() {
            printf 'count=%s,inventory=%s,dry=%s,mode=%s\\n' "${#selected_apps[@]}" "${#apps_data[@]}" "$MOLE_DRY_RUN" "$MOLE_DELETE_MODE"
            printf '%s\\n' "${selected_apps[@]}"
        }
        stop_sudo_session() { :; }
        cleanup() { exit "${1:-0}"; }
        """, filename: "uninstall")
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Reader.app", "Reader Pro.app"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        let target = folder.appendingPathComponent("Reader.app").path
        let preview = try await invoke(folder, ["uninstall-preview", target])
        XCTAssertEqual(preview.exitCode, 0, preview.combinedText)
        XCTAssertTrue(preview.text.contains("count=1,inventory=2,dry=1,mode=trash"))
        XCTAssertFalse(preview.text.contains("Reader Pro.app"))
        let refused = try await invoke(folder, ["uninstall-run", target])
        XCTAssertEqual(refused.exitCode, 64)
        let confirmed = try await invoke(folder, ["uninstall-run", target, "--confirmed"])
        XCTAssertEqual(confirmed.exitCode, 0, confirmed.combinedText)
        XCTAssertTrue(confirmed.text.contains("count=1,inventory=2,dry=0,mode=trash"))
        let link = folder.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target)
        let symlink = try await invoke(folder, ["uninstall-preview", link.path])
        XCTAssertEqual(symlink.exitCode, 64)
    }

    func testMaintenanceDispatchIsAllowlistedAndPreviewable() async throws {
        let folder = try fixture("""
        MOLE_OPTIMIZE_RESULT_OUTCOMES=(applied)
        MOLE_OPTIMIZE_RESULT_ACTIONS=()
        MOLE_OPTIMIZE_OUTCOME_APPLIED=applied
        optimize_failed_actions() { :; }
        optimize_outcome_count() { printf 1; }
        execute_optimization() { MOLE_OPTIMIZE_RESULT_ACTIONS+=("$1"); printf 'task=%s,dry=%s,admin=%s' "$1" "$MOLE_DRY_RUN" "$MOLE_OPTIMIZE_SUDO_AVAILABLE"; }
        optimize_outcomes_succeeded() { return 0; }
        """, filename: "optimize")
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try await invoke(folder, ["maintenance-preview", "cache_refresh"])
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "task=cache_refresh,dry=1,admin=false\nOutcome: cache_refresh — applied\n")
        let unknown = try await invoke(folder, ["maintenance-run", "not_a_mole_task", "--confirmed"])
        XCTAssertEqual(unknown.exitCode, 64)
    }

    func testBatchUninstallKeepsFullInventoryAndRespectsPermanentMode() async throws {
        let folder = try fixture("""
        scan_applications() { printf '%s' "$GUI_ENGINE_ROOT/inventory"; }
        load_applications() {
            apps_data=(
                "0|$GUI_ENGINE_ROOT/One.app|One|com.fixture.shared|4KB|never|App"
                "1|$GUI_ENGINE_ROOT/Two.app|Two|com.fixture.two|4KB|never|App"
                "2|$GUI_ENGINE_ROOT/Keep.app|Keep|com.fixture.shared|4KB|never|App"
            )
        }
        batch_uninstall_applications() {
            printf 'selected=%s,inventory=%s,dry=%s,mode=%s\\n' "${#selected_apps[@]}" "${#apps_data[@]}" "$MOLE_DRY_RUN" "$MOLE_DELETE_MODE"
            printf '%s\\n' "${selected_apps[@]}"
        }
        stop_sudo_session() { :; }
        cleanup() { exit "${1:-0}"; }
        """, filename: "uninstall")
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["One.app", "Two.app", "Keep.app"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name + "/Contents"), withIntermediateDirectories: true)
            try Data([1]).write(to: folder.appendingPathComponent(name + "/Contents/Info.plist"))
        }
        let paths = ["One.app", "Two.app"].map { folder.appendingPathComponent($0).path }
        let identities = try await invoke(folder, ["selection-identities"] + paths)
        XCTAssertEqual(identities.exitCode, 0)
        let selection = folder.appendingPathComponent("selected")
        try identities.output.write(to: selection)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: selection.path)
        let preview = try await invoke(folder, ["uninstall-batch-preview", selection.path])
        XCTAssertEqual(preview.exitCode, 0, preview.combinedText)
        XCTAssertTrue(preview.text.contains("selected=2,inventory=3,dry=1,mode=trash"))
        XCTAssertFalse(preview.text.contains("Keep.app"))
        let result = try await ProcessRunner(launcher: launcher).run(executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [folder.appendingPathComponent("bridge.sh").path, "uninstall-batch-run", selection.path, "--confirmed"],
            environment: ["MOLE_TEST_NO_AUTH": "1", "MO_NO_OPLOG": "1", "LIUBAI_UNINSTALL_MODE": "permanent"])
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertTrue(result.text.contains("selected=2,inventory=3,dry=0,mode=permanent"))
        try Data([2, 3]).write(to: folder.appendingPathComponent("One.app/Contents/Info.plist"))
        let changed = try await invoke(folder, ["uninstall-batch-run", selection.path, "--confirmed"])
        XCTAssertEqual(changed.exitCode, 65, changed.combinedText)
    }
}
