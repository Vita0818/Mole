import SwiftUI
import AppKit
import MoleCore

struct CleanupPage: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                if let preview = model.cleanup {
                    Text("\(preview.items.count) 个项目").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button { model.scanCleanup() } label: {
                    Label(model.cleanup == nil ? "开始扫描" : "重新扫描", systemImage: "magnifyingglass")
                }.buttonStyle(PrimaryButton()).disabled(model.isBusy)
            }
            DisclosureGroup("扫描选项") {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        AdminAccessToggle(model: model)
                        DebugOutputToggle(model: model)
                        Spacer()
                        Button("保护列表") { model.select(.settings); model.loadConfiguration(.clean) }.buttonStyle(SecondaryButton())
                    }
                    TextField("外置卷路径（可选）", text: $model.cleanExternal).textFieldStyle(.roundedBorder)
                        .help("留空扫描本机，例如 /Volumes/USB。")
                }.font(.system(size: 13)).padding(.vertical, 12).disabled(model.isBusy)
            }.font(.system(size: 13)).foregroundStyle(Theme.secondary)
            if let preview = model.cleanup {
                HStack {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("预计可清理").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        Text(DisplayFormat.bytes(preview.estimatedBytes))
                            .font(.system(size: 35, weight: .medium, design: .rounded)).foregroundStyle(Theme.accent)
                    }
                    Spacer()
                    Button("清理所选（\(model.selectedCleanup.count)）") { model.reviewCleanup() }
                        .buttonStyle(PrimaryButton()).disabled(model.isBusy || model.selectedCleanup.isEmpty)
                }.padding(22).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                HStack {
                    Button("全选") { model.selectedCleanup = Set(preview.identities.keys) }.buttonStyle(SecondaryButton())
                    Button("清除") { model.selectedCleanup = [] }.buttonStyle(SecondaryButton())
                    Spacer()
                    Button("扫描记录") { model.report = OperationRecord(title: "扫描记录", outcome: "只读预览", details: model.cleanupLog) }
                        .buttonStyle(.plain).foregroundStyle(Theme.accent)
                }.font(.system(size: 13)).disabled(model.isBusy)
                if preview.items.isEmpty {
                    EmptyState(icon: "checkmark.circle", title: "没有可清理项目")
                } else {
                    VStack(spacing: 0) {
                        ForEach(preview.categories, id: \.self) { category in
                            let items = preview.items.filter { $0.category == category }
                            DisclosureGroup {
                                VStack(spacing: 16) {
                                    ForEach(items) { item in
                                        HStack(spacing: 12) {
                                            SelectionToggle(id: item.path, selection: $model.selectedCleanup, label: item.name)
                                                .disabled(model.isBusy || preview.identities[item.path] == nil)
                                            Text(item.name).font(.system(size: 13)).lineLimit(1)
                                                .frame(maxWidth: .infinity, alignment: .leading).help(item.path)
                                            if preview.identities[item.path] == nil {
                                                Text("仅供查看").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                                    .help("此项目不在本次可删除清单中。")
                                            }
                                            Text(item.size).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondary)
                                            RevealButton(path: item.path)
                                        }
                                    }
                                }.padding(.vertical, 14).padding(.leading, 6)
                            } label: {
                                HStack {
                                    Text(categoryTitle(category)).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                                    Spacer()
                                    Text("\(items.count)").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                }.padding(.vertical, 14)
                            }
                            Rectangle().fill(Theme.line).frame(height: 1)
                        }
                    }
                }
            } else {
                EmptyState(icon: "sparkles", title: "暂无扫描结果")
            }
        }
    }
    private func categoryTitle(_ category: String) -> String {
        let map = ["User essentials": "用户缓存与日志", "Browsers": "浏览器缓存", "Developer tools": "开发工具", "App caches": "应用缓存", "System": "系统缓存", "Cloud & Office": "云盘与办公应用", "App leftovers": "应用残留", "Apps & utilities": "应用与实用工具", "Virtualization": "虚拟机缓存", "Application Support": "应用支持文件", "Device backups & firmware": "设备备份与固件", "Time Machine": "时间机器", "Large files": "大文件", "Project artifacts": "项目构建产物", "External volume": "外置磁盘"]
        return map[category] ?? category
    }
}

struct ApplicationsPage: View {
    @ObservedObject var model: AppModel
    var filtered: [InstalledApp] {
        model.appSort.sorted(model.applications.filter { model.search.isEmpty || $0.name.localizedCaseInsensitiveContains(model.search) || $0.bundleId.localizedCaseInsensitiveContains(model.search) }, ascending: model.appSortAscending)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                SearchField(text: $model.search, placeholder: "搜索应用")
                Menu {
                    Picker("排序", selection: $model.appSort) { ForEach(ApplicationSort.allCases) { Text($0.rawValue).tag($0) } }
                    Toggle("升序", isOn: $model.appSortAscending)
                    Divider()
                    Button("全选当前结果") { model.selectedApps.formUnion(filtered.map(\.id)) }
                    Button("清除选择") { model.selectedApps = [] }
                    Divider()
                    Toggle("永久删除", isOn: $model.uninstallPermanently)
                    Button("权限设置…") { model.showingPermissionSetup = true }
                    Toggle("诊断日志", isOn: $model.debugOutput)
                } label: { Label("选项", systemImage: "slider.horizontal.3") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(model.isBusy)
                Button { model.scanApps() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(SecondaryButton()).disabled(model.isBusy || model.appListLoading).help("重新扫描").accessibilityLabel("重新扫描应用")
                Button(model.selectedApps.isEmpty ? "卸载" : "卸载（\(model.selectedApps.count)）") {
                    model.previewUninstallApps(model.applications.filter { model.selectedApps.contains($0.id) })
                }.buttonStyle(PrimaryButton()).disabled(model.isBusy || model.selectedApps.isEmpty)
            }
            if model.appsScanned || model.uninstallPermanently {
                HStack {
                    if model.appsScanned { Text("\(filtered.count) 个应用").font(.system(size: 13)).foregroundStyle(Theme.secondary) }
                    if model.appDetailsLoading {
                        ProgressView().controlSize(.small)
                        Text("正在补全信息").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    } else if let detailError = model.appDetailsError {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                            .help(detailError).accessibilityLabel("部分应用信息未能读取：\(detailError)")
                    }
                    if model.uninstallPermanently {
                        Label("永久删除模式", systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(.orange)
                    }
                    Spacer()
                }
            }
            if !model.appsScanned {
                EmptyState(icon: "square.stack.3d.up", title: model.appListLoading ? "正在读取应用" : "暂无应用列表")
                if !model.isBusy && !model.appListLoading {
                    Button("扫描应用") { model.scanApps() }.buttonStyle(PrimaryButton()).frame(maxWidth: .infinity)
                }
            } else if filtered.isEmpty {
                EmptyState(icon: "magnifyingglass", title: "没有匹配的应用")
            } else {
                HStack(spacing: 13) {
                    Color.clear.frame(width: 18, height: 1)
                    Color.clear.frame(width: 34, height: 1)
                    Text("应用").frame(maxWidth: .infinity, alignment: .leading)
                    Text("最近使用").frame(width: 95)
                    Text("大小").frame(width: 85, alignment: .trailing)
                    Color.clear.frame(width: 24, height: 1)
                    Color.clear.frame(width: 32, height: 1)
                }.font(.system(size: 12)).foregroundStyle(Theme.secondary)
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { app in
                        HStack(spacing: 13) {
                            SelectionToggle(id: app.id, selection: $model.selectedApps, label: app.name).frame(width: 18).disabled(model.isBusy)
                            AppIconView(path: app.path, size: 34)
                            Text(app.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .help([app.path, app.bundleId, app.source].filter { !$0.isEmpty }.joined(separator: "\n"))
                            Text(app.lastUsedEpoch.map { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)).formatted(date: .abbreviated, time: .omitted) : "—" } ?? "—")
                                .font(.system(size: 12)).foregroundStyle(Theme.secondary).frame(width: 95)
                            Text(app.size).font(.system(size: 12, design: .monospaced)).frame(width: 85, alignment: .trailing)
                            RevealButton(path: app.path).frame(width: 24)
                            Button("卸载") { model.previewUninstall(app) }.buttonStyle(.plain)
                                .font(.system(size: 13)).foregroundStyle(Theme.accent).frame(width: 32, alignment: .trailing).disabled(model.isBusy)
                        }.padding(.vertical, 13)
                        Rectangle().fill(Theme.line).frame(height: 1)
                    }
                }
            }
        }
    }
}

struct SearchField: View {
    @Binding var text: String
    let placeholder: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
            TextField(placeholder, text: $text).textFieldStyle(.plain).font(.system(size: 13))
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }.padding(.horizontal, 12).frame(height: 35).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
    }
}

struct DiskPage: View {
    @ObservedObject var model: AppModel
    @State private var locationText = ""
    var entries: [DiskEntry] {
        let entries = (model.analysis?.entries ?? []).filter { model.search.isEmpty || $0.name.localizedCaseInsensitiveContains(model.search) }
        guard model.analysisRunning, model.freezeOnBrowse, !model.liveSortContinuous else { return entries }
        let order = Dictionary(uniqueKeysWithValues: model.frozenDiskOrder.enumerated().map { ($0.element, $0.offset) })
        return entries.enumerated().sorted { (order[$0.element.path] ?? (order.count + $0.offset)) < (order[$1.element.path] ?? (order.count + $1.offset)) }.map(\.element)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                Button { model.backInAnalysis() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(SecondaryButton()).disabled(model.isBusy || model.diskVisits.isEmpty)
                    .help("返回").accessibilityLabel("返回上次位置")
                Button { model.scanDisk(model.diskURL.deletingLastPathComponent()) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(SecondaryButton()).disabled(model.isBusy || model.diskURL.path == "/")
                    .help("上一级").accessibilityLabel("上一级文件夹")
                TextField("文件夹路径", text: $locationText).font(.system(size: 13, design: .monospaced))
                    .textFieldStyle(.plain).padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
                    .accessibilityLabel("分析文件夹路径").onSubmit { if !model.isBusy { model.scanTypedPath(locationText) } }
                Button { model.chooseFolder() } label: { Image(systemName: "folder") }
                    .buttonStyle(SecondaryButton()).disabled(model.isBusy).help("选择文件夹").accessibilityLabel("选择文件夹")
                Button("分析") { model.scanTypedPath(locationText) }.buttonStyle(PrimaryButton()).disabled(model.isBusy)
            }
            HStack(spacing: 16) {
                Picker("显示", selection: $model.largeFilesOnly) {
                    Text("全部").tag(false)
                    Text("大文件").tag(true)
                }.pickerStyle(.segmented).frame(width: 160)
                Menu {
                    Button("磁盘概览") { model.scanOverview() }.disabled(model.isBusy)
                    Button("重新扫描") { model.refreshAnalysis() }.disabled(model.isBusy || model.analysis == nil)
                    Toggle("实时按大小排序", isOn: $model.liveSortContinuous)
                        .onChange(of: model.liveSortContinuous) { _, _ in model.freezeOnBrowse = false; model.frozenDiskOrder = [] }
                    Divider()
                    Button("复制 JSON") { model.copyJSON(model.analysisJSON) }.disabled(model.analysisJSON == nil)
                    Button("权限设置…") { model.showingPermissionSetup = true }.disabled(model.isBusy)
                } label: { Label("选项", systemImage: "slider.horizontal.3") }
                    .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                if !model.selectedDiskPaths.isEmpty {
                    Menu("已选 \(model.selectedDiskPaths.count) 项") {
                        Button("打开") { model.openDiskPaths(model.selectedDiskPaths.sorted()) }.disabled(model.selectedDiskPaths.count > 20)
                        Button("在 Finder 中显示") { model.openDiskPaths(model.selectedDiskPaths.sorted(), reveal: true) }.disabled(model.selectedDiskPaths.count > 20)
                        Button("清除选择") { model.selectedDiskPaths = [] }
                    }.fixedSize().disabled(model.isBusy).help("批量打开最多 20 项")
                    Button("移至废纸篓") { model.previewTrash() }.buttonStyle(SecondaryButton())
                        .disabled(model.isBusy || !model.analysisComplete)
                }
            }
            if let frame = model.analysisFrame {
                HStack {
                    if model.analysisRunning {
                        Text("已扫描 \(frame.filesScanned) 个文件 · \(DisplayFormat.bytes(frame.bytesScanned))").help(frame.currentPath)
                    } else if !model.analysisComplete && !frame.analysis.hasIncompleteResults {
                        Text("扫描未完成，已禁用删除。").foregroundStyle(.orange)
                    }
                    Spacer()
                    if frame.analysis.overview == true, let count = frame.snapshotCount, count > 0 {
                        Text("\(count) 个本地快照").help("仅由 Time Machine 快照保留的空间不包含在列表中。")
                    }
                }.font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }
            if let analysis = model.analysis {
                if analysis.hasIncompleteResults {
                    HStack(spacing: 14) {
                        Label("\(analysis.readIssueCount ?? analysis.readIssues?.count ?? 0) 处无法读取，已禁用删除", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 13)).foregroundStyle(.orange)
                        Spacer()
                        Button("详情") {
                            model.report = OperationRecord(title: "读取问题", outcome: "部分结果",
                                details: (analysis.readIssues ?? []).map { $0.explanation + "\n" + $0.path + "\n" + $0.detail }.joined(separator: "\n\n")
                                    + ((analysis.readIssueCount ?? 0) > (analysis.readIssues?.count ?? 0) ? "\n\n仅展示前 200 个路径。其余大小尚未确认。" : ""))
                        }.buttonStyle(SecondaryButton())
                    }.padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(analysis.hasIncompleteResults && analysis.totalSize == 0 ? "未知" : (analysis.hasIncompleteResults ? "至少 " : "") + DisplayFormat.bytes(analysis.totalSize))
                        .font(.system(size: 30, weight: .medium, design: .rounded))
                        .help("文件占用按可读取内容计算，可能与 APFS 卷容量不同。")
                    Text("文件占用").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    Spacer()
                    Text("\(analysis.entries?.count ?? 0) 项").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                SpaceBar(entries: analysis.entries ?? [], total: analysis.totalSize).frame(height: 24)
                SearchField(text: $model.search, placeholder: "搜索当前文件夹")
                if model.largeFilesOnly {
                    LargeFilesList(model: model)
                } else if entries.isEmpty {
                    EmptyState(icon: "folder", title: model.search.isEmpty ? "没有可显示的项目" : "没有匹配的项目")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            HStack(spacing: 12) {
                                SelectionToggle(id: entry.path, selection: $model.selectedDiskPaths, label: entry.name).disabled(model.isBusy || !model.analysisComplete)
                                Image(systemName: entry.isDir ? "folder.fill" : "doc.fill")
                                    .foregroundStyle(Theme.colors[index % Theme.colors.count]).font(.system(size: 19)).frame(width: 25)
                                Button {
                                    if entry.isDir { model.scanDisk(URL(fileURLWithPath: entry.path)) }
                                    else { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)]) }
                                } label: {
                                    Text(entry.name).font(.system(size: 14)).lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(model.isBusy).help(entryDetails(entry))
                                if analysis.hasReadIssue(at: entry.path) {
                                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).help("未能完整读取")
                                } else if entry.cleanable == true {
                                    Text("可清理").font(.system(size: 12)).foregroundStyle(Theme.accent)
                                }
                                GeometryReader { geo in
                                    Capsule().fill(Theme.line).overlay(alignment: .leading) {
                                        Capsule().fill(Theme.accent.opacity(0.6)).frame(width: geo.size.width * max(0, min(1, Double(entry.size) / Double(max(1, analysis.totalSize)))))
                                    }
                                }.frame(width: 64, height: 3)
                                Text(entry.size < 0 ? "扫描中" : (analysis.hasReadIssue(at: entry.path) ? (entry.size == 0 ? "未知" : "≥ " + DisplayFormat.bytes(entry.size)) : DisplayFormat.bytes(entry.size)))
                                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(analysis.hasReadIssue(at: entry.path) ? .orange : Theme.secondary).frame(width: 95, alignment: .trailing)
                                FileActions(model: model, path: entry.path)
                                if entry.isDir { Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.secondary).frame(width: 9) }
                                else { Color.clear.frame(width: 9, height: 12) }
                            }.padding(.vertical, 14).id(entry.path).onHover { if $0 { model.noteDiskBrowse() } }
                            Divider()
                        }
                    }.scrollTargetLayout()
                }
            } else {
                EmptyState(icon: "internaldrive", title: "选择要分析的文件夹")
                HStack(spacing: 12) {
                    quickFolder("用户文件夹", path: FileManager.default.homeDirectoryForCurrentUser)
                    quickFolder("应用程序", path: URL(fileURLWithPath: "/Applications"))
                    quickFolder("下载", path: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))
                }.frame(maxWidth: .infinity)
            }
        }.onAppear { locationText = model.diskURL.path }
            .onChange(of: model.diskURL) { _, url in locationText = url.path }
    }
    private func entryDetails(_ entry: DiskEntry) -> String {
        var details = [entry.path]
        if entry.insight == true { details.append("空间概览项目") }
        if let access = entry.lastAccess {
            details.append("最近访问：" + (ISO8601DateFormatter().date(from: access)?.formatted(date: .abbreviated, time: .omitted) ?? access))
        }
        return details.joined(separator: "\n")
    }
    private func quickFolder(_ name: String, path: URL) -> some View {
        Button(name) { model.scanDisk(path) }.buttonStyle(SecondaryButton()).disabled(model.isBusy)
    }
}

struct SpaceBar: View {
    let entries: [DiskEntry]
    let total: Int64
    private var visible: [DiskEntry] { Array(entries.filter { $0.size > 0 }.sorted { $0.size > $1.size }.prefix(8)) }
    private var denominator: Int64 { max(1, max(total, visible.reduce(0) { $0 + $1.size })) }
    private var remainder: Int64 { max(0, denominator - visible.reduce(0) { $0 + $1.size }) }
    var body: some View {
        GeometryReader { geo in
            let parts = visible.count + (remainder > 0 ? 1 : 0)
            let availableWidth = max(0, geo.size.width - CGFloat(max(0, parts - 1)) * 2)
            HStack(spacing: 2) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, entry in
                    Rectangle().fill(Theme.colors[index % Theme.colors.count])
                        .frame(width: availableWidth * Double(entry.size) / Double(denominator))
                        .help("\(entry.name) · \(DisplayFormat.bytes(entry.size))")
                }
                if remainder > 0 {
                    Theme.line.frame(width: availableWidth * Double(remainder) / Double(denominator))
                        .help("其他项目 · \(DisplayFormat.bytes(remainder))")
                }
            }.clipShape(RoundedRectangle(cornerRadius: 6))
        }.accessibilityLabel("当前文件夹空间分布；下方列表包含各项目大小")
    }
}

struct LocationPickerSheet: View {
    @ObservedObject var model: AppModel
    @State private var path = ""
    @State private var validation: String?
    @FocusState private var pathFocused: Bool
    private let userHome = FileManager.default.homeDirectoryForCurrentUser

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                Image(systemName: "folder").font(.system(size: 25, weight: .light)).foregroundStyle(Theme.accent)
                Text("选择分析位置").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.ink)
            }
            HStack(spacing: 10) {
                location("用户文件夹", icon: "house", url: userHome)
                location("下载", icon: "arrow.down.circle", url: userHome.appendingPathComponent("Downloads"))
                location("应用程序", icon: "square.stack.3d.up", url: URL(fileURLWithPath: "/Applications"))
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("文件夹路径").font(.system(size: 12, weight: .medium))
                TextField("例如 ~/Downloads", text: $path).textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced)).padding(12)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
                    .focused($pathFocused).onSubmit(analyze)
                if let validation { Text(validation).font(.system(size: 12)).foregroundStyle(.orange) }
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { model.choosingFolder = false }.buttonStyle(SecondaryButton()).keyboardShortcut(.cancelAction)
                Button("开始分析", action: analyze).buttonStyle(PrimaryButton()).disabled(model.isBusy)
            }
        }.padding(28).frame(width: 550).background(Theme.background)
            .onAppear { path = model.diskURL.path; pathFocused = true }
    }
    private func location(_ name: String, icon: String, url: URL) -> some View {
        Button { path = url.path; validation = nil } label: { Label(name, systemImage: icon) }.buttonStyle(SecondaryButton())
    }
    private func analyze() {
        guard !model.isBusy else { return }
        let expanded = (path as NSString).expandingTildeInPath
        var directory: ObjCBool = false
        let ordinaryAccess = FileManager.default.fileExists(atPath: expanded, isDirectory: &directory) && directory.boolValue
        guard expanded.hasPrefix("/"), !expanded.contains("\0"), ordinaryAccess || model.administratorSession.isActive else {
            validation = "这个文件夹不存在，请检查路径后重试。"
            return
        }
        model.choosingFolder = false
        model.page = .disk
        model.scanTypedPath(path)
    }
}

struct MaintenancePage: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Menu {
                    Button("全选") { model.selectedMaintenance = Set(model.maintenanceActions.map(\.id)) }
                    Button("清除选择") { model.selectedMaintenance = [] }
                    Divider()
                    Button("权限设置…") { model.showingPermissionSetup = true }
                    Toggle("诊断日志", isOn: $model.debugOutput)
                    Divider()
                    Button("性能诊断") { model.diagnosePerformance() }
                    Button("重新载入") { model.loadMaintenance() }
                } label: { Label("选项", systemImage: "slider.horizontal.3") }
                    .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                Button(model.selectedMaintenance.isEmpty ? "预览所选" : "预览所选（\(model.selectedMaintenance.count)）") {
                    model.previewMaintenanceActions(model.maintenanceActions.filter { model.selectedMaintenance.contains($0.id) })
                }.buttonStyle(PrimaryButton()).disabled(model.selectedMaintenance.isEmpty)
            }.disabled(model.isBusy)
            if !model.diagnosticText.isEmpty {
                DisclosureGroup("诊断结果") { TextReport(text: model.diagnosticText).frame(height: 240).padding(.top, 12) }
                    .font(.system(size: 13))
            }
            if !model.mountedImages.isEmpty { MountedImagesSection(model: model) }
            LazyVStack(spacing: 0) {
                ForEach(model.maintenanceActions) { action in
                    HStack(spacing: 12) {
                        SelectionToggle(id: action.id, selection: $model.selectedMaintenance, label: action.title)
                        Button { model.previewMaintenanceActions([action]) } label: {
                            HStack {
                                Text(action.title).font(.system(size: 14))
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help(action.detail).accessibilityLabel("预览 \(action.title)")
                    }.padding(.vertical, 13).disabled(model.isBusy)
                    Divider()
                }
            }
        }
    }
}

struct HistoryPage: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if model.history.isEmpty {
                EmptyState(icon: "clock.arrow.circlepath", title: "暂无操作记录")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(model.history) { record in
                        Button { model.report = record } label: {
                            HStack(spacing: 15) {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(record.title).font(.system(size: 14)).foregroundStyle(Theme.ink)
                                    Text(record.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                }
                                Spacer()
                                Text(record.outcome).font(.system(size: 12))
                                    .foregroundStyle(record.outcome == "未完成" ? .orange : Theme.secondary)
                                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            }.padding(.vertical, 16).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            DisclosureGroup("引擎记录") { MoleHistorySection(model: model).padding(.top, 16) }
                .font(.system(size: 13))
        }
    }
}

struct SettingsPage: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text("外观").font(.system(size: 14))
                Spacer()
                Picker("外观", selection: $model.appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }.pickerStyle(.segmented).labelsHidden().frame(width: 250)
            }
            HStack {
                Text("自动刷新概览").font(.system(size: 14))
                Spacer()
                Toggle("自动刷新概览", isOn: $model.refreshOverview).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .help("概览在前台时每 10 秒刷新。")
            }
            Divider()
            PermissionsSection(model: model)
            Divider()
            DisclosureGroup("保护规则与扫描路径", isExpanded: $model.showingConfiguration) { ConfigurationSection(model: model).padding(.top, 16) }
            Divider()
            DisclosureGroup("Touch ID") {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Button("读取状态") { model.readTouchIDStatus() }
                        Button("预览启用") { model.previewTouchID("enable") }
                        Button("预览停用") { model.previewTouchID("disable") }
                    }.buttonStyle(SecondaryButton()).disabled(model.isBusy)
                    if !model.touchIDStatus.isEmpty { TextReport(text: model.touchIDStatus).frame(height: 150) }
                }.padding(.top, 16)
            }
            Divider()
            DisclosureGroup("关于 Mole", isExpanded: $model.showingAbout) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        LogoMark(size: 36)
                        Text("Mole " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版"))
                            .font(.system(size: 17, weight: .medium))
                    }
                    Text("基于 Mole 开源引擎的独立版本，与官方无隶属关系。")
                    Text("© tw93 及贡献者 · GPL-3.0").foregroundStyle(Theme.secondary)
                    if let hardware = model.snapshot?.hardware {
                        Text("\(hardware.model) · \(hardware.cpuModel) · \(hardware.osVersion)").foregroundStyle(Theme.secondary)
                    }
                    HStack(spacing: 16) {
                        Link("源码", destination: URL(string: "https://github.com/tw93/Mole/tree/2ab192fb59674d12f95b95d46a13b956c50e8b1a")!)
                        Button("许可证") { NSWorkspace.shared.open(model.engine.root.appendingPathComponent("LICENSE")) }
                        Button("记录文件夹") { NSWorkspace.shared.open(model.supportDirectory) }
                    }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                    HStack {
                        Button("引擎帮助") { model.showCLIHelp() }
                        Button("引擎版本") { model.showCLIHelp(version: true) }
                    }.buttonStyle(SecondaryButton()).disabled(model.isBusy)
                    if !model.engine.isAvailable { Label("内置引擎缺失", systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
                }.font(.system(size: 13)).padding(.top, 16)
            }
        }.font(.system(size: 14))
    }
}

struct ReviewSheet: View {
    @ObservedObject var model: AppModel
    let request: ReviewRequest
    private var current: ReviewRequest { model.review.flatMap { $0.id == request.id ? $0 : nil } ?? request }
    var body: some View {
        let request = current
        VStack(alignment: .leading, spacing: 20) {
            Text(request.title).font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.ink)
            if !request.description.isEmpty {
                Text(request.description).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineSpacing(4)
            }
            if request.isPreparing {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在检查关联文件…").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
            }
            if case .maintenance(let tasks) = request.action {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(tasks) { task in Text(task.title).font(.system(size: 14)) }
                        DisclosureGroup("预览详情") { TextReport(text: request.details).frame(height: 220).padding(.top, 12) }
                            .font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else { TextReport(text: request.details) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { model.dismissReview() }.buttonStyle(SecondaryButton()).keyboardShortcut(.cancelAction)
                Button(confirmLabel) { model.execute(request) }.buttonStyle(PrimaryButton(destructive: isDestructive))
                    .disabled(model.isBusy || request.isPreparing)
            }
        }.padding(26).frame(width: 720, height: preferredHeight).background(Theme.background)
    }
    private var preferredHeight: CGFloat {
        if case .maintenance(let tasks) = current.action { return min(600, CGFloat(280 + tasks.count * 38)) }
        return 570
    }
    private var isDestructive: Bool {
        switch current.action {
        case .clean, .preparingUninstall, .uninstall, .candidates, .trash: return true
        case .maintenance, .touchID, .detach: return false
        }
    }
    private var confirmLabel: String {
        switch current.action {
        case .preparingUninstall: return "正在检查"
        case .clean: return "永久清理"
        case .uninstall(_, _, let mode): return mode == "permanent" ? "永久卸载" : "卸载"
        case .maintenance, .touchID: return "执行"
        case .candidates: return "永久移除"
        case .trash: return "移至废纸篓"
        case .detach: return "弹出"
        }
    }
}
