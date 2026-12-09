import XCTest
@testable import MoleCore

final class UninstallPerformanceTests: XCTestCase {
    private var project: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var engine: URL { project.appendingPathComponent(".build/Engine") }

    private func invoke(_ script: String, files: [String: String] = [:]) async throws -> CommandResult {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("mole-probe-test-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        for (name, contents) in files {
            try contents.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try XCTSkipUnless(fm.isExecutableFile(atPath: engine.appendingPathComponent("process-group").path))
        return try await ProcessRunner(launcher: engine.appendingPathComponent("process-group")).run(
            executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", "set -euo pipefail\n" + script],
            environment: ["ORIGINAL_ENGINE": engine.path, "GUI_APPS_ADAPTER": project.appendingPathComponent("Engine/gui-apps.sh").path,
                          "FIXTURE_ROOT": folder.path, "MOLE_TEST_NO_AUTH": "1", "MO_NO_OPLOG": "1", "MOLE_GUI_FAST_TIMEOUT": "1"], timeout: 20)
    }

    func testFastTimeoutDoesNotAddAPollingIntervalToEverySuccessfulProbe() async throws {
        let started = Date()
        let result = try await invoke("""
        source "$ORIGINAL_ENGINE/lib/core/timeout.sh"
        MO_TIMEOUT_BIN=""
        for ((i=0; i<30; i++)); do run_with_timeout 2 /usr/bin/true; done
        printf complete
        """)
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "complete")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5, "Thirty instant commands must not accumulate thirty 100 ms sleeps")
    }

    func testFastTimeoutPreservesFailureDeadlineAndDescendantCleanup() async throws {
        let result = try await invoke("""
        source "$ORIGINAL_ENGINE/lib/core/timeout.sh"
        MO_TIMEOUT_BIN=""
        status=0
        run_with_timeout 2 /bin/sh -c 'exit 7' || status=$?
        [[ "$status" == 7 ]] || exit 70
        status=0
        run_with_timeout 0.15 /bin/sh -c '(sleep 0.8; touch "$FIXTURE_ROOT/survived") & wait' || status=$?
        [[ "$status" == 124 ]] || exit 71
        sleep 1
        [[ ! -e "$FIXTURE_ROOT/survived" ]] || exit 72
        printf protected
        """)
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "protected")
    }

    func testFastTimeoutStillStopsCommandsWhenTheirOwningWorkerDies() async throws {
        let result = try await invoke("""
        source "$ORIGINAL_ENGINE/lib/core/timeout.sh"
        MO_TIMEOUT_BIN=""
        (run_with_timeout 5 /bin/sh -c 'sleep 0.8; touch "$FIXTURE_ROOT/orphaned"') &
        worker=$!
        sleep 0.15
        kill -KILL "$worker"
        wait "$worker" 2>/dev/null || true
        sleep 1
        [[ ! -e "$FIXTURE_ROOT/orphaned" ]] || exit 73
        printf protected
        """)
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "protected")
    }

    private var brewSetup: String {
        """
        source "$ORIGINAL_ENGINE/lib/core/common.sh"
        source "$ORIGINAL_ENGINE/lib/uninstall/brew.sh"
        source "$GUI_APPS_ADAPTER"
        trap cleanup_temp_files EXIT
        # Keep these fixtures independent of the machine's installed casks.
        _detect_cask_via_resolved_path() { return 1; }
        _detect_cask_via_caskroom_search() { return 1; }
        mkdir "$FIXTURE_ROOT/FixtureOne.app" "$FIXTURE_ROOT/FixtureTwo.app"
        """
    }

    func testBrewListingIsSharedAcrossSubshellsButRemovalVerificationIsFresh() async throws {
        let result = try await invoke(brewSetup + """

        brew() {
            printf 'probe\\n' >> "$FIXTURE_ROOT/probes"
            [[ "$1" == list && "$2" == --cask ]] || return 90
            [[ -e "$FIXTURE_ROOT/removed" ]] || printf 'unrelated-cask\\n'
        }
        for ((i=0; i<20; i++)); do
            status=0
            value=$(get_brew_cask_name "$FIXTURE_ROOT/FixtureOne.app") || status=$?
            [[ "$status" == 1 && -z "$value" ]] || exit 74
        done
        [[ "$(wc -l < "$FIXTURE_ROOT/probes" | tr -d ' ')" == 1 ]] || exit 75
        touch "$FIXTURE_ROOT/removed"
        status=0
        is_brew_cask_installed unrelated-cask || status=$?
        [[ "$status" == 1 ]] || exit 76
        [[ "$(wc -l < "$FIXTURE_ROOT/probes" | tr -d ' ')" == 2 ]] || exit 77
        printf fresh
        """)
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "fresh")
    }

    func testBrewProbeFailureIsReusedWithoutBecomingAnAbsenceResult() async throws {
        let result = try await invoke(brewSetup + """

        brew() { printf 'probe\\n' >> "$FIXTURE_ROOT/probes"; return 124; }
        for ((i=0; i<2; i++)); do
            status=0
            value=$(get_brew_cask_name "$FIXTURE_ROOT/FixtureOne.app") || status=$?
            [[ "$status" == 124 && -z "$value" ]] || exit 78
        done
        [[ "$(wc -l < "$FIXTURE_ROOT/probes" | tr -d ' ')" == 1 ]] || exit 79
        printf refused
        """)
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "refused")
    }

    func testBrewCacheStillVerifiesEachCasksExactApplicationPath() async throws {
        let result = try await invoke(brewSetup + """

        brew() {
            [[ "${HOMEBREW_NO_ANALYTICS:-0}" == 1 && "${HOMEBREW_NO_AUTO_UPDATE:-0}" == 1 ]] || return 90
            case "$1" in
                list) printf 'list\\n' >> "$FIXTURE_ROOT/probes"; printf 'fixtureone\\nfixturetwo\\n' ;;
                info)
                    printf 'info\\n' >> "$FIXTURE_ROOT/probes"
                    # A second token must not gain ownership of another app.
                    printf '%s\\n' "$FIXTURE_ROOT/FixtureOne.app"
                    ;;
                *) return 90 ;;
            esac
        }
        value=$(get_brew_cask_name "$FIXTURE_ROOT/FixtureOne.app")
        [[ "$value" == fixtureone ]] || exit 80
        status=0
        value=$(get_brew_cask_name "$FIXTURE_ROOT/FixtureTwo.app") || status=$?
        [[ "$status" == 1 && -z "$value" ]] || exit 81
        [[ "$(cat "$FIXTURE_ROOT/probes")" == $'list\\ninfo\\ninfo' ]] || exit 82
        printf verified
        """)
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertEqual(result.text, "verified")
    }
}
