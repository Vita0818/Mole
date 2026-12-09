import XCTest
@testable import MoleCore
import Darwin

final class CoreTests: XCTestCase {
    private var project: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var launcher: URL { project.appendingPathComponent(".build/Engine/process-group") }

    func testCleanupPreviewPreservesLiteralPathsAndUnknownSizes() {
        let preview = CleanupPreview(text: """
        # Metadata is not a candidate
        === User Essentials ===
        /Users/example/Library/Caches/space # in name  # 1.50GB
        /Users/example/Library/Caches/space # in name  # 1.50GB
        /Users/example/Library/Caches/unknown  # size unknown
        # /Users/example/Documents  # 100GB
        === Browsers ===
        /Users/example/Library/Caches/a;$(touch PWNED)  # 20MB
        """)
        XCTAssertEqual(preview.items.count, 3)
        XCTAssertEqual(preview.items[0].path, "/Users/example/Library/Caches/space # in name")
        XCTAssertEqual(preview.items[2].path, "/Users/example/Library/Caches/a;$(touch PWNED)")
        XCTAssertEqual(preview.estimatedBytes, 1_631_584_256)
        XCTAssertEqual(preview.categories.count, 2)
    }

    func testStalePlanCannotBeExecuted() {
        XCTAssertFalse(CleanupPreview(text: "", createdAt: Date(timeIntervalSinceNow: -601)).isFresh)
        XCTAssertTrue(CleanupPreview(text: "").isFresh)
    }

    func testHumanSizesAndControlSequences() {
        XCTAssertEqual(DisplayFormat.parseBytes("1.5GB"), 1_610_612_736)
        XCTAssertEqual(DisplayFormat.parseBytes("12 KB"), 12_288)
        XCTAssertNil(DisplayFormat.parseBytes("size unknown"))
        XCTAssertNil(DisplayFormat.parseBytes("99999999999999999999999999TB"))
        XCTAssertEqual(DisplayFormat.stripTerminalCodes("\u{1b}[32mDone\u{1b}[0m\rNext"), "Done\nNext")
    }

    func testLiteralArgumentsAndSeparateDiagnostics() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: launcher.path), "Build the engine before process integration tests.")
        let literal = "/tmp/a b;$(touch SHOULD_NOT_EXIST)\n'\"*"
        let runner = ProcessRunner(launcher: launcher)
        let result = try await runner.run(executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["%s", literal], timeout: 5)
        XCTAssertEqual(result.text, literal)
        XCTAssertEqual(result.exitCode, 0)
        let failed = try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", "printf out; printf err >&2; exit 7"], timeout: 5)
        XCTAssertEqual(failed.text, "out")
        XCTAssertEqual(failed.diagnostics, "err")
        XCTAssertEqual(failed.exitCode, 7)
    }

    func testTimeoutStopsProcessGroup() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: launcher.path))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("liubai-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pidFile = folder.appendingPathComponent("child.pid")
        let runner = ProcessRunner(launcher: launcher)
        do {
            _ = try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"),
                arguments: ["-c", "sleep 30 & child=$!; printf '%s' \"$child\" > \"$1\"; wait", "liubai-test", pidFile.path], timeout: 0.5)
            XCTFail("A timed-out command must not report success")
        } catch EngineError.timedOut { }
        let pid = Int32(try String(contentsOf: pidFile))!
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(kill(pid, 0), -1, "Cancellation must stop descendants too")
    }

    func testTaskCancellationStopsOperation() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: launcher.path))
        let runner = ProcessRunner(launcher: launcher)
        let task = Task { try await runner.run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], timeout: 35) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled operation reported completion") }
        catch is CancellationError { }
    }

    func testCancellationRetainsOutputFromCompletedWork() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: launcher.path))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("liubai-cancel-evidence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ready = folder.appendingPathComponent("ready")
        let runner = ProcessRunner(launcher: launcher)
        let task = Task {
            try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"),
                arguments: ["-c", "printf 'first item completed\\n'; printf ready > \"$1\"; sleep 30", "fixture", ready.path], timeout: 35)
        }
        for _ in 0..<40 {
            if FileManager.default.fileExists(atPath: ready.path) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ready.path), "The fixture must emit output before cancellation")
        task.cancel()
        do { _ = try await task.value; XCTFail("Interrupted operation reported success") }
        catch let interruption as EngineInterruption {
            XCTAssertTrue(interruption.wasCancelled)
            XCTAssertTrue(interruption.result.text.contains("first item completed"))
        }
    }

    func testHistoryRoundTripAndRetention() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("liubai-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(directory: folder)
        let records = (0..<110).map { OperationRecord(title: "Scan \($0)", outcome: "已扫描", details: "literal \n result") }
        try store.save(records)
        XCTAssertEqual(store.load().count, 100)
        XCTAssertEqual(store.load().first?.id, records.first?.id)
        XCTAssertEqual(store.load().first?.details, "literal \n result")
    }

    func testBundledAnalyzerAgainstFixtureWithMinimalPath() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: launcher.path))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("liubai-disk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(repeating: 0x31, count: 8192).write(to: folder.appendingPathComponent("文件 with spaces.bin"))
        let runner = ProcessRunner(launcher: launcher)
        let result = try await runner.run(executable: project.appendingPathComponent(".build/Engine/bin/analyze-go"),
            arguments: ["--json", folder.path], environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "MOLE_TEST_NO_AUTH": "1"], timeout: 30)
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        let analysis = try decoder.decode(DiskAnalysis.self, from: result.output)
        XCTAssertEqual(analysis.path, folder.path)
        XCTAssertEqual(analysis.entries?.first?.name, "文件 with spaces.bin")
        XCTAssertEqual(analysis.entries?.first?.size, 8192)
    }

    func testUnsupportedActionsAndUnconfirmedMutationsAreRejected() async throws {
        let runner = ProcessRunner(launcher: launcher)
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: launcher.path))
        let bridge = project.appendingPathComponent(".build/Engine/bridge.sh")
        for arguments in [["not-an-action"], ["maintenance-run", "cache_refresh"], ["maintenance-run", "injected; command", "--confirmed"]] {
            let result = try await runner.run(executable: URL(fileURLWithPath: "/bin/bash"), arguments: [bridge.path] + arguments,
                environment: ["MOLE_TEST_NO_AUTH": "1", "MOLE_DRY_RUN": "1", "MO_NO_OPLOG": "1"], timeout: 5)
            XCTAssertEqual(result.exitCode, 64)
        }
    }

    func testOriginalCleanupEnginePreviewInNoAuthTestMode() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: launcher.path))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("liubai-original-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try await ProcessRunner(launcher: launcher).run(executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [project.appendingPathComponent(".build/Engine/bridge.sh").path, "clean-preview", folder.path],
            environment: ["MOLE_TEST_MODE": "1", "MOLE_TEST_NO_AUTH": "1", "MO_NO_OPLOG": "1"], timeout: 20)
        XCTAssertEqual(result.exitCode, 0, result.combinedText)
        XCTAssertTrue(result.text.contains("no actual cleanup performed"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("clean-preview.txt").path))
    }

    func testEveryOriginalMaintenanceHandlerReturnsItsReadOnlyOutcome() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: launcher.path))
        let tasks = try await MoleEngine(root: project.appendingPathComponent(".build/Engine")).maintenanceCatalog()
        XCTAssertEqual(tasks.count, 21)
        for task in tasks {
            let result = try await ProcessRunner(launcher: launcher).run(executable: URL(fileURLWithPath: "/bin/bash"),
                arguments: [project.appendingPathComponent(".build/Engine/bridge.sh").path, "maintenance-preview", task.id],
                environment: ["MOLE_TEST_NO_AUTH": "1", "MO_NO_OPLOG": "1"], timeout: 25)
            let line = result.text.components(separatedBy: .newlines).first { $0.hasPrefix("Outcome: \(task.id) — ") }
            let outcome = line?.components(separatedBy: " — ").last
            XCTAssertNotNil(outcome, result.combinedText)
            XCTAssertTrue(["applied", "unchanged", "skipped", "unavailable", "attention", "failed"].contains(outcome ?? ""), result.combinedText)
            // Real read probes may be denied by the test sandbox. Preserve that
            // engine failure as a failure, rather than asserting host health.
            XCTAssertEqual(result.exitCode, outcome == "failed" ? 1 : 0, result.combinedText)
            XCTAssertFalse(result.combinedText.contains("Unknown optimize option"))
        }
    }
}
