import XCTest
@testable import Mole
import MoleCore
import Darwin

@MainActor final class ApplicationFlowTests: XCTestCase {
    private let fm = FileManager.default
    private var project: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func fixture() throws -> (URL, AppModel) {
        let root = fm.temporaryDirectory.appendingPathComponent("mole-app-flow-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: root.appendingPathComponent("lib/core"), withIntermediateDirectories: true)
        for name in ["bin/status-go", "bin/analyze-go", "lib/core/common.sh"] {
            try Data().write(to: root.appendingPathComponent(name))
        }
        try fm.copyItem(at: project.appendingPathComponent(".build/Engine/process-group"), to: root.appendingPathComponent("process-group"))
        let app = root.appendingPathComponent("Reader.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: false)
        let row = ["name": "Reader", "bundle_id": "org.fixture.reader", "source": "", "uninstall_name": "Reader", "path": app.path, "size": "—"]
        try JSONSerialization.data(withJSONObject: [row]).write(to: root.appendingPathComponent("quick.json"))
        var detailed = row; detailed["size"] = "1KB"
        try JSONSerialization.data(withJSONObject: [detailed]).write(to: root.appendingPathComponent("detailed.json"))
        let native = """
        #!/bin/bash
        root="$(cd "$(dirname "$0")/.." && pwd)"
        cat "$root/quick.json"
        """
        let bridge = """
        #!/bin/bash
        set -euo pipefail
        root="$(cd "$(dirname "$0")" && pwd)"
        case "$1" in
            apps)
                : > "$root/details-started"
                printf '%s' "$$" > "$root/details.pid"
                sleep 2
                : > "$root/details-finished"
                printf '%s\\0%s\\0%s\\0%s\\0' "$root/Reader.app" 0 Unknown 1 > "$2/app-metadata.bin"
                cat "$root/detailed.json"
                ;;
            selection-identities) printf '%s\\0fixture-identity\\0' "$2" ;;
            uninstall-batch-preview)
                : > "$root/preview-started"
                printf 'checking...\\n'
                sleep 0.4
                printf 'Fixture reviewed paths\\n'
                ;;
            *) : > "$root/unexpected-command"; exit 90 ;;
        esac
        """
        for (name, script) in [("bin/apps-native", native), ("bridge.sh", bridge)] {
            try script.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent(name).path)
        }
        return (root, AppModel(engineRoot: root, supportDirectory: root.appendingPathComponent("history")))
    }

    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !condition() {
            if Date() > deadline { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    func testListIsUsableDuringSlowDetailsAndPreviewOpensBeforeChecksFinish() async throws {
        let (root, model) = try fixture()
        defer { model.stopAll(); try? fm.removeItem(at: root) }
        model.scanApps()
        let displayed = try await waitUntil { model.appsScanned }
        XCTAssertTrue(displayed)
        XCTAssertTrue(model.appDetailsLoading)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(model.applications.first?.size, "—")
        model.previewUninstallApps(model.applications)
        let request = try XCTUnwrap(model.review)
        XCTAssertTrue(request.isPreparing)
        XCTAssertFalse(model.appDetailsLoading)
        let reviewed = try await waitUntil { model.review?.isPreparing == false }
        XCTAssertTrue(reviewed)
        XCTAssertEqual(model.review?.id, request.id)
        XCTAssertTrue(model.review?.details.contains("Fixture reviewed paths") == true)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("unexpected-command").path))
    }

    func testPreparingRequestCannotExecuteAnUninstall() async throws {
        let (root, model) = try fixture()
        defer { model.stopAll(); try? fm.removeItem(at: root) }
        let row = try MoleEngine.parse([InstalledApp].self, data: Data(contentsOf: root.appendingPathComponent("quick.json")))
        model.previewUninstallApps(row)
        let preparing = try XCTUnwrap(model.review)
        model.execute(preparing)
        let finished = try await waitUntil { !model.isBusy }
        XCTAssertTrue(finished)
        XCTAssertNil(model.review)
        XCTAssertNotNil(model.error)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("unexpected-command").path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("Reader.app").path))
    }

    func testCancellingPreparationDoesNotReopenTheSheetOrShowAnOperationReport() async throws {
        let (root, model) = try fixture()
        defer { model.stopAll(); try? fm.removeItem(at: root) }
        let row = try MoleEngine.parse([InstalledApp].self, data: Data(contentsOf: root.appendingPathComponent("quick.json")))
        model.previewUninstallApps(row)
        let started = try await waitUntil { fm.fileExists(atPath: root.appendingPathComponent("preview-started").path) }
        XCTAssertTrue(started)
        model.dismissReview()
        let finished = try await waitUntil { !model.isBusy }
        XCTAssertTrue(finished)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertNil(model.review)
        XCTAssertNil(model.report)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("unexpected-command").path))
    }

    func testLeavingApplicationsStopsItsDetailsWorker() async throws {
        let (root, model) = try fixture()
        defer { model.stopAll(); try? fm.removeItem(at: root) }
        model.select(.apps)
        let started = try await waitUntil { fm.fileExists(atPath: root.appendingPathComponent("details.pid").path) }
        XCTAssertTrue(started)
        model.select(.settings)
        await model.engine.processes.waitUntilIdle()
        let pid = try XCTUnwrap(Int32(String(contentsOf: root.appendingPathComponent("details.pid"))))
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertFalse(model.appDetailsLoading)
        XCTAssertFalse(model.appDetailsComplete)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("details-finished").path))
    }

    func testInactiveApplicationStopsReadingAndShutdownWaitsForWorkers() async throws {
        let (root, model) = try fixture()
        defer { try? fm.removeItem(at: root) }
        model.select(.apps)
        let started = try await waitUntil { fm.fileExists(atPath: root.appendingPathComponent("details.pid").path) }
        XCTAssertTrue(started)
        model.setForeground(false)
        await model.engine.processes.waitUntilIdle()
        let pid = try XCTUnwrap(Int32(String(contentsOf: root.appendingPathComponent("details.pid"))))
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertFalse(model.appDetailsLoading)
        model.scanApps()
        XCTAssertFalse(model.appDetailsLoading, "An inactive application must not start another scan")
        await model.shutdown()
        XCTAssertEqual(model.engine.processes.activeCount, 0)
        XCTAssertTrue(model.isShuttingDown)
        model.scanApps()
        XCTAssertFalse(model.appDetailsLoading)
    }

    func testShutdownDuringPreviewClosesEveryOwnedProcess() async throws {
        let (root, model) = try fixture()
        defer { try? fm.removeItem(at: root) }
        let row = try MoleEngine.parse([InstalledApp].self, data: Data(contentsOf: root.appendingPathComponent("quick.json")))
        model.previewUninstallApps(row)
        let started = try await waitUntil { fm.fileExists(atPath: root.appendingPathComponent("preview-started").path) }
        XCTAssertTrue(started)
        await model.shutdown()
        XCTAssertEqual(model.engine.processes.activeCount, 0)
        XCTAssertFalse(model.isBusy)
        XCTAssertNil(model.review)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("unexpected-command").path))
    }
}
