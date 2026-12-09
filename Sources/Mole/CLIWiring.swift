import SwiftUI
import AppKit
import MoleCore
import MolePrivilege

extension AppModel {
    func submitAuthorization(_ password: String) {
        guard !password.isEmpty, !password.contains("\n"), password.utf8.count < 4095 else { return }
        let action = pendingAuthorization
        authorizationTitle = nil; pendingAuthorization = nil
        action?(Data((password + "\n").utf8))
    }

    func cancelAuthorization() { authorizationTitle = nil; pendingAuthorization = nil }

    func writeSelection(_ data: Data, in folder: URL) throws -> URL {
        let file = folder.appendingPathComponent("selection")
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    func previewUninstallApps(_ apps: [InstalledApp]) {
        guard !apps.isEmpty, isForeground, !isShuttingDown, !isBusy else { return }
        stopApplicationRefresh()
        let mode = uninstallPermanently ? "permanent" : "trash"
        let admin = useAdministrator
        let description = mode == "permanent" ? "永久删除应用及关联文件，无法撤销。正在运行的应用可能会退出。" : "将应用及关联文件移入废纸篓；包管理器应用使用自身卸载流程。"
        let pending = ReviewRequest(action: .preparingUninstall, title: "卸载 \(apps.count) 个应用？", description: description,
            details: apps.map { $0.name + "\n" + $0.path }.joined(separator: "\n\n"), requiresAdmin: admin)
        review = pending
        run("正在检查 \(apps.count) 个应用的关联文件") {
            defer { if self.review?.id == pending.id && self.review?.isPreparing == true { self.review = nil } }
            do {
                let identities = try await self.engine.command("selection-identities", arguments: apps.map(\.path))
                try self.check(identities)
                guard self.review?.id == pending.id else { throw CancellationError() }
                let fields = try WireRecords.decode(identities.output, width: 2)
                guard fields.count == apps.count else { throw EngineError.invalidPreview }
                let folder = try self.privateWorkDirectory()
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = try self.writeSelection(identities.output, in: folder)
                let result = try await self.engine.command("uninstall-batch-preview", arguments: [file.path], timeout: 600,
                                                          environment: self.debugEnvironment.merging(["LIUBAI_UNINSTALL_MODE": mode]) { _, new in new })
                try self.check(result)
                guard self.review?.id == pending.id else { throw CancellationError() }
                self.review = ReviewRequest(id: pending.id, action: .uninstall(apps, identities.output, mode), title: pending.title,
                    description: description,
                    details: result.combinedText, requiresAdmin: admin)
            } catch {
                // Closing a read-only check has no mutation report to show.
                // A late subprocess response must not bring its sheet back.
                if Task.isCancelled || self.review?.id != pending.id { throw CancellationError() }
                throw error
            }
        }
    }

    func loadMaintenance() {
        run("正在读取维护任务") { self.maintenanceActions = try await self.engine.maintenanceCatalog() }
    }

    func diagnosePerformance() {
        run("正在读取性能诊断") {
            self.mountedImages = []; self.selectedMounts = []; self.diagnosisDate = nil
            let folder = try self.privateWorkDirectory()
            defer { try? FileManager.default.removeItem(at: folder) }
            let result = try await self.engine.command("maintenance-diagnostics", arguments: [folder.path], timeout: 120, environment: self.debugEnvironment)
            try self.check(result)
            self.diagnosticText = result.combinedText
            self.mountedImages = try MountedImage.decode(Data(contentsOf: folder.appendingPathComponent("mounted-images.bin")))
            self.diagnosisDate = Date()
            self.appendRecord(title: "性能诊断", outcome: "只读", details: result.combinedText)
        }
    }

    func previewDetach() {
        guard let date = diagnosisDate, Date().timeIntervalSince(date) < 600 else { error = EngineError.invalidPreview.localizedDescription; return }
        let images = mountedImages.filter { selectedMounts.contains($0.id) }
        guard !images.isEmpty else { return }
        review = ReviewRequest(action: .detach(images), title: "弹出 \(images.count) 个磁盘映像？",
            description: "将弹出所选挂载卷，映像文件会保留。执行前重新核对挂载来源和保护规则；正在使用的卷由系统拒绝弹出。",
            details: images.map { "\($0.image)\n→ \($0.mount)" }.joined(separator: "\n\n"))
    }

    func previewMaintenanceActions(_ tasks: [MaintenanceAction]) {
        guard !tasks.isEmpty else { return }
        let admin = useAdministrator
        let persistentEligible = tasks.allSatisfy { MaintenancePrivilegePolicy.supportsTask($0.id) }
        // A preview can use an existing authorization, but never interrupts
        // the user just to acquire one. Execution performs the single check.
        let alreadyAuthorized = administratorSession.isActive || (persistentEligible && persistentHelperReady)
        run("正在预览 \(tasks.count) 项维护", authorize: admin && alreadyAuthorized, persistentEligible: persistentEligible) {
            var previews = [String]()
            var failed = 0
            for task in tasks {
                try Task.checkCancellation()
                let result = try await self.engine.command("maintenance-preview", arguments: [task.id], timeout: 180, environment: self.debugEnvironment, administrator: self.activeAdministrator, persistentAdministrator: self.activePersistentAdministrator, maintenanceToken: self.activeMaintenanceToken)
                if result.exitCode != 0 {
                    guard result.text.contains("Outcome: \(task.id) — ") else { try self.check(result); continue }
                    failed += 1
                }
                previews.append("\(task.title)\n\(result.combinedText)")
            }
            self.review = ReviewRequest(action: .maintenance(tasks), title: "执行 \(tasks.count) 项维护？",
                description: failed > 0 ? "\(failed) 项预览未完成，请检查详情。" : "",
                details: previews.joined(separator: "\n\n"), requiresAdmin: admin, persistentAdministrator: persistentEligible)
        }
    }

    func executeMaintenance(_ tasks: [MaintenanceAction]) async throws -> CommandResult {
        var reports = [String]()
        var code: Int32 = 0
        for task in tasks {
            try Task.checkCancellation()
            let result = try await engine.command("maintenance-run", arguments: [task.id, "--confirmed"], timeout: 300, environment: debugEnvironment, administrator: activeAdministrator, persistentAdministrator: activePersistentAdministrator, maintenanceToken: activeMaintenanceToken)
            if result.exitCode != 0 { code = result.exitCode }
            reports.append(task.title + "\n" + result.combinedText)
        }
        return CommandResult(output: Data(reports.joined(separator: "\n\n").utf8), diagnostics: "", exitCode: code)
    }

    func scanCandidates(_ kind: CandidateKind) {
        guard !isBusy else { return }
        candidateDates[kind] = nil
        if kind == .purge { purgeItems = []; selectedPurge = [] } else { installerItems = []; selectedInstallers = [] }
        let includeEmpty = includeEmptyArtifacts
        run("正在扫描\(kind.title)", authorize: useAdministrator) {
            let folder = try self.privateWorkDirectory()
            defer { try? FileManager.default.removeItem(at: folder) }
            let result = try await self.engine.command(kind.rawValue + "-scan", arguments: [folder.path, includeEmpty ? "1" : "0"], timeout: 600, environment: self.debugEnvironment)
            try self.check(result)
            let items = try CleanupCandidate.decode(Data(contentsOf: folder.appendingPathComponent("candidates.bin")))
            if kind == .purge {
                self.purgeItems = items; self.selectedPurge = Set(items.filter(\.selectedByDefault).map(\.id))
            } else {
                self.installerItems = items; self.selectedInstallers = Set(items.filter(\.selectedByDefault).map(\.id))
            }
            self.candidateDates[kind] = Date()
            self.appendRecord(title: "\(kind.title)扫描", outcome: "已扫描", details: result.combinedText)
        }
    }

    func reviewCandidates(_ kind: CandidateKind) {
        guard let date = candidateDates[kind], Date().timeIntervalSince(date) < 600 else {
            error = EngineError.invalidPreview.localizedDescription; return
        }
        let selected = kind == .purge ? selectedPurge : selectedInstallers
        let items = (kind == .purge ? purgeItems : installerItems).filter { selected.contains($0.id) }
        guard !items.isEmpty else { return }
        let cloud = items.contains { $0.cloud } ? "包含云同步目录，移除也可能同步到其他设备。" : ""
        let uncertain = items.contains { $0.activity == "uncertain" } ? "部分项目的近期活动无法确定，请逐项核对。" : ""
        review = ReviewRequest(action: .candidates(kind, items), title: "移除 \(items.count) 个\(kind.title)？",
            description: "将永久移除所选项目。执行前会重新扫描并核对原项目身份；保护规则继续由 Mole 检查。" + cloud + uncertain,
            details: items.map { "\($0.path)\n\($0.sizeKnown ? DisplayFormat.bytes($0.bytes) : "大小未测得") · \($0.group)" }.joined(separator: "\n\n"), requiresAdmin: useAdministrator)
    }

    func loadMoleHistory() {
        guard (1...200).contains(historyLimit) else { error = "记录条数需要在 1–200 之间。"; return }
        run("正在读取 Mole 操作日志") {
            let result = try await self.engine.command("history", arguments: [String(self.historyLimit)], timeout: 30)
            try self.check(result)
            self.moleHistory = try MoleEngine.parse(MoleHistory.self, data: result.output)
            self.historyJSON = result.output
        }
    }

    func loadConfiguration(_ kind: ConfigurationKind) {
        showingConfiguration = true
        configLoaded = false; configMessage = ""; configText = ""; configKind = kind
        run("正在读取\(kind.title)") {
            let result = try await self.engine.command("config-read", arguments: [kind.rawValue], timeout: 120)
            try self.check(result)
            self.configText = result.text; self.configLoaded = true
        }
    }

    func saveConfiguration() {
        guard configLoaded else { return }
        let kind = configKind
        let lines = configText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        run("正在保存\(kind.title)", readOnly: false) {
            let result = try await self.engine.command("config-write", arguments: [kind.rawValue, "--confirmed"] + lines)
            try self.check(result)
            self.configMessage = "已保存，后续扫描将使用这些规则。"
            self.cleanup = nil; self.candidateDates = [:]
        }
    }

    func startWatching() {
        guard !isShuttingDown, isForeground, !isWatching else { return }
        guard cpuThreshold.isFinite, cpuThreshold >= 0, cpuWindow > 0, statusInterval.isFinite, statusInterval > 0 else { statusError = "请输入非负 CPU 阈值、正数刷新间隔和有效的持续时间。"; return }
        let generation = UUID()
        watchGeneration = generation
        isWatching = true
        statusError = nil
        watchWork = Task {
            defer { if watchGeneration == generation { isWatching = false; watchWork = nil } }
            do {
                for try await data in engine.watchStatus(threshold: cpuThreshold, window: cpuWindow, alerts: statusAlerts, interval: statusInterval, onDiagnostic: { [weak model = self] message in
                    Task { @MainActor in
                        guard let model, model.watchGeneration == generation else { return }
                        model.statusError = message
                    }
                }) {
                    try Task.checkCancellation()
                    snapshot = try MoleEngine.parse(SystemSnapshot.self, data: data)
                    statusJSON = data; statusDate = Date()
                }
            } catch is CancellationError { }
            catch { if !Task.isCancelled { statusError = error.localizedDescription } }
        }
    }

    func stopWatching() { watchWork?.cancel(); watchWork = nil; isWatching = false; watchGeneration = UUID() }

    func scanOverview() {
        analyzeLocation(nil)
    }

    func previewTrash() {
        let paths = selectedDiskPaths.sorted()
        guard !paths.isEmpty, analysisComplete else { return }
        run("正在检查所选项目") {
            let plan = try await self.engine.trashPreview(paths)
            self.review = ReviewRequest(action: .trash(plan), title: "将 \(paths.count) 个项目移至废纸篓？",
                description: "由 Mole 磁盘分析器检查保护规则并移动所选项目。",
                details: plan.items.map(\.path).joined(separator: "\n"))
        }
    }

    func readTouchIDStatus() {
        run("正在读取 Touch ID 状态") {
            let result = try await self.engine.command("touchid-status", timeout: 30)
            try self.check(result); self.touchIDStatus = result.text
        }
    }

    func previewTouchID(_ action: String) {
        run("正在预览 Touch ID 设置") {
            let result = try await self.engine.command("touchid-preview", arguments: [action], timeout: 30)
            try self.check(result)
            self.review = ReviewRequest(action: .touchID(action), title: action == "enable" ? "启用 sudo 的 Touch ID？" : "停用 sudo 的 Touch ID？",
                description: "修改 sudo 的 Touch ID 认证设置，需要管理员授权。", details: result.combinedText, requiresAdmin: true)
        }
    }

    func showCLIHelp(version: Bool = false) {
        run("正在读取内置引擎信息") {
            let result = try await self.engine.command(version ? "cli-version" : "cli-help", timeout: 30)
            try self.check(result)
            self.report = OperationRecord(title: version ? "Mole 引擎版本" : "Mole CLI 帮助", outcome: "内置引擎", details: result.combinedText)
        }
    }

    func copyJSON(_ data: Data?) {
        guard let data, let text = String(data: data, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
