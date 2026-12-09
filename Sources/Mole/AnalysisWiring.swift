import SwiftUI
import AppKit
import MoleCore

struct DiskVisit {
    let analysis: DiskAnalysis
    let json: Data?
    let frame: AnalysisFrame?
    let selection: Set<String>
    let query: String
    let largeFiles: Bool
    let scrollOffset: CGFloat
}

// Track the native clip view, rather than a lazy row's estimated geometry.
// This keeps the same scroll offset when a saved parent listing is restored.
struct DiskScrollBridge: NSViewRepresentable {
    let restoreID: UUID
    let offset: CGFloat
    let onScroll: (CGFloat) -> Void
    let onRestore: () -> Void
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {
        view.onScroll = onScroll; view.onRestore = onRestore
        if let prior = view.restoreID, prior != restoreID { view.pendingOffset = offset }
        view.restoreID = restoreID
        DispatchQueue.main.async { [weak view] in view?.connectAndRestore() }
    }
    final class Marker: NSView {
        var restoreID: UUID?
        var pendingOffset: CGFloat?
        var onScroll: ((CGFloat) -> Void)?
        var onRestore: (() -> Void)?
        weak var trackedScrollView: NSScrollView?
        var observer: NSObjectProtocol?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); connectAndRestore() }
        func connectAndRestore() {
            guard let scroll = enclosingScrollView else { return }
            if trackedScrollView !== scroll {
                if let observer { NotificationCenter.default.removeObserver(observer) }
                trackedScrollView = scroll
                scroll.contentView.postsBoundsChangedNotifications = true
                observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self, weak scroll] _ in
                    guard let self, let scroll else { return }
                    self.onScroll?(scroll.contentView.bounds.origin.y)
                }
            }
            if let offset = pendingOffset {
                pendingOffset = nil
                scroll.layoutSubtreeIfNeeded()
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: offset))
                scroll.reflectScrolledClipView(scroll.contentView)
                DispatchQueue.main.async { [weak self] in self?.onRestore?() }
            }
        }
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

extension AppModel {
    func analyzeLocation(_ url: URL?, fresh: Bool = false, remember: Bool = true) {
        guard !isBusy else { return }
        if remember, !analysisRunning, let analysis, analysis.path != url?.path || analysis.overview == true {
            diskVisits.append(DiskVisit(analysis: analysis, json: analysisJSON, frame: analysisFrame,
                selection: selectedDiskPaths, query: search, largeFiles: largeFilesOnly, scrollOffset: diskScrollOffset))
            if diskVisits.count > 50 { diskVisits.removeFirst() }
        }
        if fresh { diskVisits = [] }
        run(url == nil ? "正在分析磁盘概览" : "正在分析 \(url!.lastPathComponent)", authorize: useAdministrator) {
            self.analysisRunning = true; self.analysisComplete = false
            self.analysis = nil; self.analysisJSON = nil; self.analysisFrame = nil
            self.diskURL = url ?? URL(fileURLWithPath: "/")
            self.selectedDiskPaths = []; self.search = ""; self.largeFilesOnly = false
            self.diskScrollOffset = 0; self.frozenDiskOrder = []; self.freezeOnBrowse = false
            defer { self.analysisRunning = false }
            var receivedFinalFrame = false
            for try await data in self.engine.watchAnalysis(url, fresh: fresh) {
                try Task.checkCancellation()
                let frame = try MoleEngine.parse(AnalysisFrame.self, data: data)
                self.analysisFrame = frame; self.analysis = frame.analysis
                if let error = frame.error { throw EngineError.failed(error) }
                if !frame.scanning {
                    receivedFinalFrame = true
                    self.analysisComplete = frame.analysis.permitsRemoval
                    // Preserve all upstream JSON fields, including those without
                    // a dedicated native control, when copying the result.
                    if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let analysis = object["analysis"] {
                        self.analysisJSON = try JSONSerialization.data(withJSONObject: analysis, options: [.prettyPrinted, .sortedKeys])
                    }
                }
            }
            try Task.checkCancellation()
            guard receivedFinalFrame else { throw EngineError.failed("扫描中断，结果尚不完整。请重新分析。") }
        }
    }

    func backInAnalysis() {
        guard !isBusy, let visit = diskVisits.popLast() else { return }
        restoringDiskPosition = true
        analysis = visit.analysis; analysisJSON = visit.json; analysisFrame = visit.frame
        diskURL = URL(fileURLWithPath: visit.analysis.path)
        selectedDiskPaths = visit.selection; search = visit.query; largeFilesOnly = visit.largeFiles
        frozenDiskOrder = []; freezeOnBrowse = false; analysisComplete = visit.analysis.permitsRemoval
        diskScrollOffset = visit.scrollOffset
        diskRestoreID = UUID()
    }

    func refreshAnalysis() {
        analyzeLocation(analysis?.overview == true ? nil : diskURL, fresh: true, remember: false)
    }

    func noteDiskBrowse() {
        guard analysisRunning, !liveSortContinuous, !freezeOnBrowse else { return }
        frozenDiskOrder = (analysis?.entries ?? []).map(\.path)
        freezeOnBrowse = true
    }

    func openDiskPaths(_ paths: [String], reveal: Bool = false) {
        run(reveal ? "正在 Finder 中定位" : "正在打开所选项目") {
            try self.check(await self.engine.openPaths(paths, reveal: reveal))
        }
    }
}
