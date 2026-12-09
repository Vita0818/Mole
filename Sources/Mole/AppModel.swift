import SwiftUI
import AppKit
import MoleCore
import MolePrivilege

enum Page: String, CaseIterable, Identifiable {
    case overview = "概览", clean = "空间清理", apps = "应用管理", disk = "磁盘空间"
    case maintenance = "系统维护", history = "操作记录", settings = "设置与关于"
    case purge = "项目产物", installer = "安装包", status = "系统状态"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .clean: return "sparkles"
        case .apps: return "square.stack.3d.up"
        case .disk: return "internaldrive"
        case .maintenance: return "slider.horizontal.3"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        case .purge: return "shippingbox"
        case .installer: return "opticaldiscdrive"
        case .status: return "waveform.path.ecg"
        }
    }
}

struct ReviewRequest: Identifiable {
    enum Action {
        case clean([String: String], Data)
        case preparingUninstall
        case uninstall([InstalledApp], Data, String)
        case maintenance([MaintenanceAction])
        case candidates(CandidateKind, [CleanupCandidate])
        case trash(TrashPlan)
        case touchID(String)
        case detach([MountedImage])
    }
    var id = UUID()
    let created = Date()
    let action: Action
    let title: String
    let description: String
    let details: String
    var requiresAdmin = false
    var persistentAdministrator = false
    var isPreparing: Bool { if case .preparingUninstall = action { return true }; return false }
}

@MainActor final class AppModel: ObservableObject {
    @Published var page: Page = .overview
    @Published var snapshot: SystemSnapshot?
    @Published var statusError: String?
    @Published var statusDate: Date?
    @Published var isRefreshing = false
    @Published var cleanup: CleanupPreview?
    @Published var selectedCleanup = Set<String>()
    @Published var cleanupLog = ""
    @Published var applications: [InstalledApp] = []
    @Published var appsScanned = false
    @Published var appListLoading = false
    @Published var appDetailsLoading = false
    @Published var appDetailsError: String?
    var appDetailsComplete = false
    @Published var appSort: ApplicationSort = .size
    @Published var appSortAscending = false
    @Published var analysis: DiskAnalysis?
    @Published var diskURL = FileManager.default.homeDirectoryForCurrentUser
    @Published var operation: String?
    @Published var startedAt: Date?
    @Published var review: ReviewRequest?
    @Published var error: String?
    @Published var report: OperationRecord?
    @Published var history: [OperationRecord]
    @Published var search = ""
    @Published var choosingFolder = false
    @Published var selectedApps = Set<String>()
    @Published var uninstallPermanently = false
    @Published var maintenanceActions: [MaintenanceAction] = []
    @Published var selectedMaintenance = Set<String>()
    @Published var purgeItems: [CleanupCandidate] = []
    @Published var installerItems: [CleanupCandidate] = []
    @Published var selectedPurge = Set<String>()
    @Published var selectedInstallers = Set<String>()
    @Published var candidateDates: [CandidateKind: Date] = [:]
    @Published var includeEmptyArtifacts = false
    @Published var moleHistory: MoleHistory?
    @Published var historyJSON: Data?
    @Published var statusJSON: Data?
    @Published var analysisJSON: Data?
    @Published var isWatching = false
    @Published var statusAlerts = true
    @Published var cpuThreshold = 100.0
    @Published var cpuWindow = 5
    @Published var statusInterval = 2.0
    @Published var historyLimit = 200
    @Published var selectedDiskPaths = Set<String>()
    @Published var largeFilesOnly = false
    @Published var quickLookURL: URL?
    @Published var configKind: ConfigurationKind = .clean
    @Published var configText = ""
    @Published var configLoaded = false
    @Published var showingConfiguration = false
    @Published var showingAbout = false
    @Published var configMessage = ""
    @AppStorage("useAdministrator") var useAdministrator = false
    @AppStorage("permissionMode") var permissionMode = "full"
    var fullAccessRequested: Bool { permissionMode == "full" }
    @Published var permissions = PermissionStatus()
    @Published var showingPermissionSetup = false
    @Published var administratorReady = false
    @AppStorage("permissionSetupSeenV1") var permissionSetupSeen = false
    @AppStorage("permissionSetupBundleLocation") var permissionSetupBundleLocation = ""
    @Published var cleanExternal = ""
    @Published var debugOutput = false
    @Published var authorizationTitle: String?
    @Published var touchIDStatus = ""
    @Published var diagnosticText = ""
    @Published var mountedImages: [MountedImage] = []
    @Published var selectedMounts = Set<String>()
    var diagnosisDate: Date?
    @Published var analysisFrame: AnalysisFrame?
    @Published var analysisRunning = false
    @Published var analysisComplete = false
    @Published var liveSortContinuous = true
    @Published var freezeOnBrowse = false
    @Published var frozenDiskOrder: [String] = []
    var diskScrollOffset: CGFloat = 0
    @Published var diskRestoreID = UUID()
    var restoringDiskPosition = false
    @Published var diskVisits: [DiskVisit] = []
    var pendingAuthorization: ((Data) -> Void)?
    var activeAdministrator = false
    var activePersistentAdministrator = false
    var activeMaintenanceToken: String?
    var watchWork: Task<Void, Never>?
    var watchGeneration = UUID()
    var cleanupEnvironment: [String: String]?
    @AppStorage("appearance") var appearance = "system"
    @AppStorage("refreshOverview") var refreshOverview = true

    let engine: MoleEngine
    let administratorSession: AdministratorSession
    let maintenanceAuthorization = MaintenanceAuthorization()
    let supportDirectory: URL
    private let historyStore: HistoryStore
    private var work: Task<Void, Never>?
    private var statusWork: Task<Void, Never>?
    private var applicationWork: Task<Void, Never>?
    private var applicationGeneration = UUID()
    private var statusGeneration = UUID()
    private var workPage: Page?
    private var workReadOnly = true
    private var pendingPageActivation = false
    @Published private(set) var isShuttingDown = false
    private(set) var isForeground = true
    var isBusy: Bool { operation != nil || authorizationTitle != nil }
    var debugEnvironment: [String: String] { ["LIUBAI_DEBUG": debugOutput ? "1" : "0"] }

    init(engineRoot: URL? = nil, supportDirectory: URL? = nil) {
        let resources = Bundle.main.resourceURL ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let engineRoot = engineRoot ?? resources.appendingPathComponent("Engine")
        administratorSession = AdministratorSession(root: engineRoot)
        engine = MoleEngine(root: engineRoot, administratorSession: administratorSession)
        // Preserve the existing storage identity across the Mole brand rename.
        self.supportDirectory = supportDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Liubai", isDirectory: true)
        historyStore = HistoryStore(directory: self.supportDirectory)
        history = historyStore.load()
    }

    func refreshStatus() {
        guard !isShuttingDown, isForeground, !isRefreshing && !isWatching else { return }
        let generation = UUID(); statusGeneration = generation
        isRefreshing = true
        statusWork = Task {
            defer { if statusGeneration == generation { isRefreshing = false; statusWork = nil } }
            do {
                let data = try await engine.rawSnapshot()
                try Task.checkCancellation()
                guard statusGeneration == generation else { return }
                snapshot = try MoleEngine.parse(SystemSnapshot.self, data: data)
                statusJSON = data
                statusDate = Date()
                statusError = nil
            } catch is CancellationError { }
            catch { if !Task.isCancelled && statusGeneration == generation { statusError = error.localizedDescription } }
        }
    }

    func stopStatusRefresh() {
        statusWork?.cancel(); statusWork = nil; statusGeneration = UUID(); isRefreshing = false
    }

    func setForeground(_ active: Bool) {
        guard !isShuttingDown else { return }
        isForeground = active
        if active { activateCurrentPage() }
        else {
            stopApplicationRefresh(); stopStatusRefresh(); stopWatching()
            if workReadOnly { work?.cancel(); if review?.isPreparing == true { review = nil } }
        }
    }

    func select(_ page: Page) {
        guard !isShuttingDown, !showingPermissionSetup else { return }
        if page != self.page {
            stopApplicationRefresh(); stopStatusRefresh(); stopWatching()
            if workPage == self.page && workReadOnly { work?.cancel(); if review?.isPreparing == true { review = nil } }
        }
        self.page = page
        search = ""
        activateCurrentPage()
    }

    private func activateCurrentPage() {
        guard !isShuttingDown, isForeground, !showingPermissionSetup else { return }
        guard !isBusy else { pendingPageActivation = true; return }
        pendingPageActivation = false
        if page == .apps && (!appsScanned || !appDetailsComplete) && !appDetailsLoading { scanApps() }
        if page == .maintenance && maintenanceActions.isEmpty { loadMaintenance() }
        if page == .history { loadMoleHistory() }
        if page == .status { startWatching() }
        if page == .overview && (snapshot == nil || refreshOverview) { refreshStatus() }
    }

    func run(_ title: String, authorize: Bool = false, persistentEligible: Bool = false, readOnly: Bool = true, action: @escaping @MainActor () async throws -> Void) {
        guard !isShuttingDown, !isBusy, !readOnly || isForeground else { return }
        if authorize && showingPermissionSetup && !administratorSession.isActive { return }
        if authorize && persistentEligible && persistentHelperReady {
            startWork(title, administrator: false, persistent: true, readOnly: readOnly, action: action)
            return
        }
        if authorize && !administratorSession.isActive {
            authorizationTitle = title
            pendingAuthorization = { [weak self] input in
                guard let self else { return }
                self.startWork(title, administrator: true, password: input, readOnly: readOnly, action: action)
            }
            return
        }
        startWork(title, administrator: authorize, readOnly: readOnly, action: action)
    }

    private func startWork(_ title: String, administrator: Bool, persistent: Bool = false, password: Data? = nil, readOnly: Bool, action: @escaping @MainActor () async throws -> Void) {
        operation = title
        startedAt = Date()
        error = nil
        workPage = page; workReadOnly = readOnly
        var authentication = password
        work = Task {
            defer {
                operation = nil; startedAt = nil; work = nil; activeAdministrator = false; activePersistentAdministrator = false; activeMaintenanceToken = nil
                administratorReady = administratorSession.isActive
                workPage = nil
                if pendingPageActivation { activateCurrentPage() }
            }
            do {
                if let input = authentication {
                    defer { authentication = nil }
                    try await administratorSession.authorize(input)
                }
                try Task.checkCancellation()
                activeAdministrator = administrator
                activePersistentAdministrator = persistent
                if persistent { activeMaintenanceToken = try await maintenanceAuthorization.authorize() }
                administratorReady = administratorSession.isActive
                try await action()
            }
            catch let interruption as EngineInterruption {
                if readOnly && interruption.wasCancelled { return }
                let record = OperationRecord(title: title, outcome: interruption.wasCancelled ? "已取消" : "已超时",
                    details: (interruption.errorDescription ?? "操作已停止。") + "已完成的文件变更不会自动撤销。\n\n中断前的引擎输出：\n" + interruption.result.combinedText)
                saveRecord(record)
                report = record
            }
            catch is CancellationError { if !readOnly { appendRecord(title: title, outcome: "已取消", details: "操作已停止。已完成的文件变更不会自动撤销。") } }
            catch {
                if !isShuttingDown { self.error = error.localizedDescription }
                appendRecord(title: title, outcome: "未完成", details: error.localizedDescription)
            }
        }
    }

    func cancel() { work?.cancel() }
    func stopAll() {
        isShuttingDown = true; pendingPageActivation = false
        work?.cancel(); stopStatusRefresh(); stopApplicationRefresh(); stopWatching(); cancelAuthorization()
        engine.processes.cancelAll(); administratorSession.stop(); maintenanceAuthorization.stop()
    }

    func shutdown() async {
        let tasks = [work, statusWork, applicationWork, watchWork]
        stopAll()
        await engine.processes.waitUntilIdle()
        await administratorSession.stopAndWait()
        for task in tasks { await task?.value }
    }

    func scanCleanup() {
        guard !isBusy else { return }
        cleanup = nil
        selectedCleanup = []
        let environment = ["LIUBAI_EXTERNAL": cleanExternal, "LIUBAI_DEBUG": debugOutput ? "1" : "0"]
        let admin = useAdministrator
        run("正在扫描可清理空间", authorize: admin) {
            let folder = try self.privateWorkDirectory()
            defer { try? FileManager.default.removeItem(at: folder) }
            let result = try await self.engine.command("clean-preview", arguments: [folder.path], environment: environment, administrator: self.activeAdministrator)
            self.cleanupLog = result.combinedText
            try self.check(result)
            let plan = try String(contentsOf: folder.appendingPathComponent("clean-preview.txt"), encoding: .utf8)
            let records = try WireRecords.decode(Data(contentsOf: folder.appendingPathComponent("clean-identities.bin")), width: 2)
            var identities = [String: String]()
            for row in records {
                // Keep the first observation. A changing item must fail the
                // execution identity check instead of silently refreshing it.
                if identities[row[0]] == nil { identities[row[0]] = row[1] }
            }
            self.cleanup = CleanupPreview(text: plan, identities: identities)
            self.cleanupEnvironment = environment
            self.appendRecord(title: "空间清理预览", outcome: "已扫描", details: result.combinedText)
        }
    }

    func reviewCleanup() {
        guard let cleanup, cleanup.isFresh else { error = EngineError.invalidPreview.localizedDescription; return }
        let environment = cleanupEnvironment ?? [:]
        let items = cleanup.items.filter { selectedCleanup.contains($0.path) && cleanup.identities[$0.path] != nil }
        guard !items.isEmpty else { return }
        let selection = WireRecords.selection(items.map { ($0.path, cleanup.identities[$0.path]!) })
        review = ReviewRequest(action: .clean(environment, selection), title: "永久清理所选的 \(items.count) 个项目？",
            description: "永久删除所选项目及其内容，无法撤销。已变化或受保护的项目会跳过。",
            details: items.map { $0.path + "\n" + $0.size }.joined(separator: "\n\n"), requiresAdmin: useAdministrator)
    }

    func scanApps() {
        guard !isShuttingDown, isForeground, !isBusy else { return }
        stopApplicationRefresh()
        let generation = UUID()
        applicationGeneration = generation
        appListLoading = true; appDetailsLoading = true; appDetailsError = nil; appDetailsComplete = false
        applicationWork = Task {
            defer {
                if applicationGeneration == generation {
                    applicationWork = nil; appListLoading = false; appDetailsLoading = false
                }
            }
            do {
                let quick = try await engine.quickInstalledApps()
                try Task.checkCancellation()
                guard applicationGeneration == generation else { return }
                // Retain already loaded details during a manual refresh.
                let previous = Dictionary(applications.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
                applications = quick.map { row in
                    guard let old = previous[row.path], old.bundleId == row.bundleId else { return row }
                    return old
                }
                appsScanned = true; appListLoading = false
                selectedApps.formIntersection(Set(applications.map(\.id)))
                // Background detail collection must not occupy the serialized
                // administrator session or block a selected-app preview.
                let detailed = try await engine.installedApps(debug: debugOutput, administrator: false)
                try Task.checkCancellation()
                guard applicationGeneration == generation else { return }
                applications = detailed
                appDetailsComplete = true
                selectedApps.formIntersection(Set(applications.map(\.id)))
            } catch is CancellationError { }
            catch {
                guard applicationGeneration == generation else { return }
                appDetailsError = error.localizedDescription
                if !appsScanned { self.error = error.localizedDescription }
            }
        }
    }

    func stopApplicationRefresh() {
        applicationWork?.cancel(); applicationWork = nil
        applicationGeneration = UUID()
        appListLoading = false; appDetailsLoading = false
    }

    func previewUninstall(_ app: InstalledApp) {
        previewUninstallApps([app])
    }

    func dismissReview() {
        if review?.isPreparing == true { work?.cancel() }
        review = nil
    }

    func scanDisk(_ url: URL? = nil) {
        analyzeLocation(url ?? diskURL)
    }

    @discardableResult func scanTypedPath(_ path: String) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        let ordinaryAccess = FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory) && isDirectory.boolValue
        guard expanded.hasPrefix("/"), !expanded.contains("\0"), ordinaryAccess || administratorSession.isActive else {
            error = "请输入一个存在的文件夹路径，例如 ~/Downloads。"
            return false
        }
        scanDisk(URL(fileURLWithPath: expanded).standardizedFileURL)
        return true
    }

    func chooseFolder() {
        guard !showingPermissionSetup else { return }
        choosingFolder = true
    }

    func execute(_ request: ReviewRequest) {
        guard !request.isPreparing, review?.id == request.id, Date().timeIntervalSince(request.created) < 600 else {
            error = EngineError.invalidPreview.localizedDescription; review = nil; return
        }
        review = nil
        run(request.title, authorize: request.requiresAdmin, persistentEligible: request.persistentAdministrator, readOnly: false) {
            let result: CommandResult
            switch request.action {
            case .clean(let environment, let selection):
                guard self.cleanup?.isFresh == true else { throw EngineError.invalidPreview }
                // A cancelled or partial cleanup must never leave an actionable old plan.
                self.cleanup = nil
                self.selectedCleanup = []
                let folder = try self.privateWorkDirectory()
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = try self.writeSelection(selection, in: folder)
                result = try await self.engine.command("clean-run", arguments: [folder.path, "--confirmed", file.path], environment: environment, administrator: self.activeAdministrator)
            case .uninstall(let apps, let selection, let mode):
                self.stopApplicationRefresh()
                let folder = try self.privateWorkDirectory()
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = try self.writeSelection(selection, in: folder)
                result = try await self.engine.command("uninstall-batch-run", arguments: [file.path, "--confirmed"], timeout: 600,
                    environment: self.debugEnvironment.merging(["LIUBAI_UNINSTALL_MODE": mode]) { _, new in new }, administrator: self.activeAdministrator)
                for app in apps where !FileManager.default.fileExists(atPath: app.path) { self.applications.removeAll { $0.id == app.id }; self.selectedApps.remove(app.id) }
            case .preparingUninstall:
                throw EngineError.invalidPreview
            case .maintenance(let tasks):
                result = try await self.executeMaintenance(tasks)
            case .candidates(let kind, let items):
                let folder = try self.privateWorkDirectory()
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = try self.writeSelection(WireRecords.selection(items.map(\.selection)), in: folder)
                self.candidateDates[kind] = nil
                result = try await self.engine.command(kind.rawValue + "-run", arguments: [file.path, "--confirmed"], timeout: 600, environment: self.debugEnvironment)
                if kind == .purge { self.purgeItems = []; self.selectedPurge = [] } else { self.installerItems = []; self.selectedInstallers = [] }
            case .trash(let plan):
                let folder = try self.privateWorkDirectory()
                defer { try? FileManager.default.removeItem(at: folder) }
                let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase
                let file = try self.writeSelection(encoder.encode(plan), in: folder)
                result = try await self.engine.trashRun(file)
                self.analysis = nil; self.analysisJSON = nil; self.selectedDiskPaths = []
                self.diskVisits = []; self.analysisFrame = nil; self.analysisComplete = false
            case .touchID(let action):
                result = try await self.engine.command("touchid-run", arguments: [action, "--confirmed"], timeout: 60, administrator: self.activeAdministrator)
            case .detach(let images):
                let folder = try self.privateWorkDirectory()
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = try self.writeSelection(WireRecords.selection(images.map(\.selection)), in: folder)
                self.mountedImages = []; self.selectedMounts = []; self.diagnosisDate = nil
                result = try await self.engine.command("maintenance-detach", arguments: [file.path, "--confirmed"], timeout: 300, environment: self.debugEnvironment)
            }
            // Shell commands can complete with skipped/failed individual items.
            // Preserve their report instead of inferring reclaimed bytes or claiming all succeeded.
            let record = OperationRecord(title: request.title, outcome: result.exitCode == 0 ? "请查看结果" : "未完成", details: result.combinedText)
            self.saveRecord(record)
            self.report = record
            self.refreshStatus()
        }
    }

    func check(_ result: CommandResult) throws {
        guard result.exitCode == 0 else { throw EngineError.failed(result.combinedText) }
    }

    func privateWorkDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("liubai-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }

    func appendRecord(title: String, outcome: String, details: String) {
        saveRecord(OperationRecord(title: title, outcome: outcome, details: details))
    }

    private func saveRecord(_ record: OperationRecord) {
        history.insert(record, at: 0)
        history = Array(history.prefix(100))
        do { try historyStore.save(history) }
        catch { self.error = "操作记录未能保存：\(error.localizedDescription)" }
    }
}
