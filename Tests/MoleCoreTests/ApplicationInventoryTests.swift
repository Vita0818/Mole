import XCTest
@testable import MoleCore

final class ApplicationInventoryTests: XCTestCase {
    private let fm = FileManager.default
    private var project: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var engine: URL { project.appendingPathComponent(".build/Engine") }
    private var runner: ProcessRunner { ProcessRunner(launcher: engine.appendingPathComponent("process-group")) }

    private func fixture() throws -> URL {
        let folder = fm.temporaryDirectory.appendingPathComponent("mole-inventory-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return folder
    }

    @discardableResult private func app(_ name: String, in folder: URL, id: String? = "org.fixture.reader", extra: [String: Any] = [:]) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try fm.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleName": url.deletingPathExtension().lastPathComponent, "CFBundlePackageType": "APPL"]
        if let id { info["CFBundleIdentifier"] = id }
        info.merge(extra) { _, new in new }
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        return url
    }

    private func metadata(_ apps: [URL]) async throws -> [[String]] {
        let result = try await runner.run(executable: engine.appendingPathComponent("bin/apps-native"), arguments: ["--metadata"],
            input: Data((apps.map(\.path).joined(separator: "\0") + "\0").utf8))
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        return try WireRecords.decode(result.output, width: 4)
    }

    func testQuickInventoryShowsUsableNamesWithoutWaitingForSizeAndBrew() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let reader = try app("Reader.app", in: folder, extra: ["CFBundleDisplayName": "阅读器"])
        try app("Reader Pro.app", in: folder) // Same bundle id, different basename.
        try app("Reader.app/Contents/Helper.app", in: folder)
        try app(".updating/Previous.app", in: folder)
        try app("Vendor/Background.app", in: folder, extra: ["LSBackgroundOnly": true])
        try app("Direct Background.app", in: folder, extra: ["LSBackgroundOnly": true])
        try app("One/Two/Three/Too Deep.app", in: folder)
        let result = try await MoleEngine(root: engine).quickInstalledApps(roots: [folder])
        XCTAssertEqual(Set(result.map(\.path)), Set([reader.path, folder.appendingPathComponent("Reader Pro.app").path, folder.appendingPathComponent("Direct Background.app").path]))
        XCTAssertEqual(result.first { $0.path == reader.path }?.name, "阅读器")
        XCTAssertTrue(result.allSatisfy { $0.size == "—" && $0.sizeKb == nil && $0.lastUsedEpoch == nil && $0.source.isEmpty })
    }

    func testQuickInventoryUsesExportedProtectionPolicyIncludingAppleExceptions() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        try app("Finder.app", in: folder, id: "com.apple.finder")
        let xcode = try app("Xcode.app", in: folder, id: "com.apple.dt.Xcode")
        let ordinary = try app("Reader.app", in: folder)
        try fm.createSymbolicLink(atPath: folder.appendingPathComponent("Alias.app").path, withDestinationPath: ordinary.path)
        let result = try await MoleEngine(root: engine).quickInstalledApps(roots: [folder])
        XCTAssertEqual(Set(result.map(\.path)), Set([xcode.path, ordinary.path]))
        let policy = try JSONSerialization.jsonObject(with: Data(contentsOf: engine.appendingPathComponent("app-list-policy.json"))) as? [String: String]
        let expected = try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", "source \"$1\"; _ensure_uninstall_regex; printf '%s\\0%s\\0' \"$APPLE_UNINSTALLABLE_REGEX\" \"$SYSTEM_CRITICAL_REGEX\"", "policy", engine.appendingPathComponent("lib/core/app_protection.sh").path], environment: ["MOLE_TEST_NO_AUTH": "1"])
        XCTAssertEqual(expected.exitCode, 0, expected.combinedText)
        let fields = try WireRecords.decode(expected.output, width: 2)
        XCTAssertEqual(policy?["allowed"], fields.first?[0])
        XCTAssertEqual(policy?["protected"], fields.first?[1])
    }

    func testBulkMetadataKeepsUnknownFilesOnOriginalFallbackAndSupportsWrappedApps() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let valid = try app("Valid.app", in: folder)
        let noID = try app("No ID.app", in: folder, id: nil)
        let broken = try app("Broken.app", in: folder)
        try Data("not a plist".utf8).write(to: broken.appendingPathComponent("Contents/Info.plist"))
        let linked = try app("Linked.app", in: folder)
        try fm.removeItem(at: linked.appendingPathComponent("Contents/Info.plist"))
        try fm.createSymbolicLink(atPath: linked.appendingPathComponent("Contents/Info.plist").path,
                                  withDestinationPath: valid.appendingPathComponent("Contents/Info.plist").path)
        let wrapped = folder.appendingPathComponent("Wrapped.app/Wrapper/iOS.app")
        try fm.createDirectory(at: wrapped, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.fixture.ios"], format: .xml, options: 0)
            .write(to: wrapped.appendingPathComponent("Info.plist"))
        let rows = try await metadata([valid, noID, broken, linked, folder.appendingPathComponent("Wrapped.app")])
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first { $0[0].hasPrefix(valid.path + "/") }?[2...3], ["0", "org.fixture.reader"])
        XCTAssertEqual(rows.first { $0[0].hasPrefix(noID.path + "/") }?[2...3], ["1", ""])
        XCTAssertEqual(rows.first { $0[0].hasPrefix(wrapped.path + "/") }?[2...3], ["0", "org.fixture.ios"])
    }

    func testLiveMetadataRejectsChangedPlistsAndRefreshesBetweenScans() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        let target = try app("Reader.app", in: folder)
        let paths = folder.appendingPathComponent("paths")
        try Data((target.path + "\0").utf8).write(to: paths)
        let script = """
        set -euo pipefail
        source "$ORIGINAL_ENGINE/bin/uninstall.sh"
        source "$GUI_APPS_ADAPTER"
        trap cleanup_temp_files EXIT
        gui_prepare_live_metadata "$FIXTURE_ROOT/paths" "$((SECONDS+10))"
        [[ "$(gui_live_bundle_id "$FIXTURE_ROOT/Reader.app/Contents/Info.plist")" == org.fixture.reader ]] || exit 70
        plutil -replace CFBundleIdentifier -string org.fixture.changed "$FIXTURE_ROOT/Reader.app/Contents/Info.plist"
        status=0
        value=$(gui_live_bundle_id "$FIXTURE_ROOT/Reader.app/Contents/Info.plist") || status=$?
        [[ "$status" == 125 && -z "$value" ]] || exit 71
        gui_prepare_live_metadata "$FIXTURE_ROOT/paths" "$((SECONDS+10))"
        [[ "$(gui_live_bundle_id "$FIXTURE_ROOT/Reader.app/Contents/Info.plist")" == org.fixture.changed ]] || exit 72
        printf refreshed
        """
        let result = try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", script],
            environment: ["MOLE_TEST_NO_AUTH": "1", "MO_NO_OPLOG": "1", "MOLE_GUI_FAST_TIMEOUT": "1",
                          "ORIGINAL_ENGINE": engine.path, "GUI_ENGINE_ROOT": engine.path,
                          "GUI_APPS_ADAPTER": project.appendingPathComponent("Engine/gui-apps.sh").path, "FIXTURE_ROOT": folder.path])
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "refreshed")
    }

    func testOriginalSiblingGuardKeepsItsResultWithNativeReadsAndFallback() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        try app("Selected.app", in: folder)
        try app("Sibling.app", in: folder)
        try app("Other.app", in: folder, id: "org.fixture.other")
        let script = """
        set -euo pipefail
        source "$ORIGINAL_ENGINE/bin/uninstall.sh"
        source "$GUI_APPS_ADAPTER"
        trap cleanup_temp_files EXIT
        _MOLE_UNINSTALL_LIVE_APP_ROOTS=("$FIXTURE_ROOT")
        _MOLE_UNINSTALL_LIVE_VOLUMES_ROOT="$FIXTURE_ROOT/no-volumes"
        _uninstall_materialize_complete_pkg_apps() { : > "$1"; }
        uninstall_live_bundle_has_other_install org.fixture.reader "$FIXTURE_ROOT/Selected.app"
        [[ ${#_MOLE_UNINSTALL_LIVE_SIBLING_PATHS[@]} == 1 && "${_MOLE_UNINSTALL_LIVE_SIBLING_PATHS[0]}" == "$FIXTURE_ROOT/Sibling.app" ]] || exit 73
        native_fingerprint="$_MOLE_UNINSTALL_LIVE_SIBLING_FINGERPRINT"
        GUI_ENGINE_ROOT="$FIXTURE_ROOT" # No native helper: use the original reader.
        uninstall_live_bundle_has_other_install org.fixture.reader "$FIXTURE_ROOT/Selected.app"
        [[ "$native_fingerprint" == "$_MOLE_UNINSTALL_LIVE_SIBLING_FINGERPRINT" ]] || exit 74
        GUI_ENGINE_ROOT="$ORIGINAL_ENGINE"
        plutil -replace CFBundleIdentifier -string org.fixture.changed "$FIXTURE_ROOT/Sibling.app/Contents/Info.plist"
        status=0
        uninstall_live_bundle_has_other_install org.fixture.reader "$FIXTURE_ROOT/Selected.app" || status=$?
        [[ "$status" == 1 && -z "$_MOLE_UNINSTALL_LIVE_SIBLING_FINGERPRINT" ]] || exit 75
        printf '<plist><dict>' > "$FIXTURE_ROOT/Other.app/Contents/Info.plist"
        status=0
        uninstall_live_bundle_has_other_install org.fixture.reader "$FIXTURE_ROOT/Selected.app" || status=$?
        [[ "$status" != 0 && "$status" != 1 ]] || exit 76
        printf guarded
        """
        let result = try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", script],
            environment: ["MOLE_TEST_NO_AUTH": "1", "MO_NO_OPLOG": "1", "MOLE_GUI_FAST_TIMEOUT": "1",
                          "ORIGINAL_ENGINE": engine.path, "GUI_ENGINE_ROOT": engine.path,
                          "GUI_APPS_ADAPTER": project.appendingPathComponent("Engine/gui-apps.sh").path, "FIXTURE_ROOT": folder.path])
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "guarded")
    }

    func testReadOnlyPreviewAvoidsDuplicateGuardButExecutionAndCLIKeepIt() async throws {
        let folder = try fixture()
        defer { try? fm.removeItem(at: folder) }
        try app("Selected.app", in: folder)
        let script = """
        set -euo pipefail
        source "$ORIGINAL_ENGINE/bin/uninstall.sh"
        trap cleanup_temp_files EXIT
        selected_apps=(fixture)
        uninstall_live_bundle_has_other_install() {
            printf 'check\\n' >> "$FIXTURE_ROOT/checks"
            _MOLE_UNINSTALL_LIVE_SIBLING_FINGERPRINT=""
            [[ "$(wc -l < "$FIXTURE_ROOT/checks" | tr -d ' ')" == 1 ]] && return 1
            return 130
        }
        # Exercise the production batch executor while isolating discovery.
        _batch_scan_app_details() {
            local status=0
            uninstall_live_bundle_has_other_install org.fixture.reader "$FIXTURE_ROOT/Selected.app" || status=$?
            [[ "$status" == 1 ]] || return "$status"
            local fields=(Fixture "$FIXTURE_ROOT/Selected.app" org.fixture.reader 0 '' '' false false false '' '' '' '' none app org.fixture.reader '' info)
            local IFS='|'
            app_details=("${fields[*]}")
        }
        _batch_preview_and_confirm() { return 0; }
        _batch_selected_app_plan_matches() { return 0; }
        # The first possible teardown is a hard test stop. No removal, process
        # termination, login item or system operation can be reached.
        stop_launch_services() { return 130; }
        for specification in '1 1 1' '0 1 2' '1 0 2'; do
            read -r MOLE_GUI_READONLY_PREVIEW MOLE_DRY_RUN expected <<< "$specification"
            : > "$FIXTURE_ROOT/checks"
            status=0
            batch_uninstall_applications < /dev/null > "$FIXTURE_ROOT/output" || status=$?
            [[ "$status" == 130 ]] || exit 77
            [[ "$(wc -l < "$FIXTURE_ROOT/checks" | tr -d ' ')" == "$expected" ]] || exit 78
        done
        printf checked
        """
        let result = try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", script],
            environment: ["MOLE_TEST_NO_AUTH": "1", "MO_NO_OPLOG": "1", "MOLE_GUI_FAST_TIMEOUT": "1",
                          "ORIGINAL_ENGINE": engine.path, "FIXTURE_ROOT": folder.path])
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "checked")
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("Selected.app").path))
    }
}
