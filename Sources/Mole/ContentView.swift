import SwiftUI
import AppKit
import MoleCore

struct ContentView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Theme.line).frame(width: 1)
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        pageHeader
                        switch model.page {
                        case .overview: OverviewPage(model: model)
                        case .clean: CleanupPage(model: model)
                        case .apps: ApplicationsPage(model: model)
                        case .disk: DiskPage(model: model)
                        case .maintenance: MaintenancePage(model: model)
                        case .history: HistoryPage(model: model)
                        case .settings: SettingsPage(model: model)
                        case .purge: CandidatesPage(model: model, kind: .purge)
                        case .installer: CandidatesPage(model: model, kind: .installer)
                        case .status: StatusPage(model: model)
                        }
                    }.padding(.horizontal, 32).padding(.top, 34).padding(.bottom, 32)
                        .frame(maxWidth: 1200, alignment: .topLeading).frame(maxWidth: .infinity)
                        .background(DiskScrollBridge(restoreID: model.diskRestoreID, offset: model.diskScrollOffset, onScroll: { offset in
                            if model.page == .disk && !model.isBusy && !model.restoringDiskPosition { model.diskScrollOffset = offset }
                        }, onRestore: { model.restoringDiskPosition = false }))
                }
                if model.isBusy { progressFooter }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.background)
        }.tint(Theme.accent)
        .sheet(isPresented: $model.choosingFolder) { LocationPickerSheet(model: model) }
        .sheet(isPresented: $model.showingPermissionSetup) { PermissionSetupSheet(model: model) }
        .sheet(isPresented: Binding(get: { model.authorizationTitle != nil }, set: { if !$0 { model.cancelAuthorization() } })) { AuthorizationSheet(model: model) }
        .sheet(isPresented: Binding(get: { model.quickLookURL != nil }, set: { if !$0 { model.quickLookURL = nil } })) {
            if let url = model.quickLookURL {
                VStack(spacing: 14) {
                    HStack { Text(url.lastPathComponent).font(.headline); Spacer(); Button("完成") { model.quickLookURL = nil } }
                    QuickLookFileView(url: url)
                }.padding(22).frame(width: 740, height: 560)
            }
        }
        .sheet(item: Binding(get: { model.review }, set: { next in
            if let next { model.review = next } else { model.dismissReview() }
        })) { ReviewSheet(model: model, request: $0) }
        .sheet(item: $model.report) { record in
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(record.title).font(.system(size: 22, weight: .semibold))
                        Text(record.outcome).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                    Spacer()
                    Button("完成") { model.report = nil }.buttonStyle(SecondaryButton()).keyboardShortcut(.defaultAction)
                }
                TextReport(text: record.details)
            }.padding(28).frame(width: 720, height: 570).background(Theme.background)
        }
        .alert("操作未能完成", isPresented: Binding(get: { model.error != nil && !model.showingPermissionSetup }, set: { if !$0 { model.error = nil } })) {
            Button("知道了", role: .cancel) { model.error = nil }
        } message: { Text(String((model.error ?? "").prefix(1200))) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                LogoMark(size: 36)
                Text("Mole").font(.system(size: 21, weight: .semibold, design: .rounded))
            }.foregroundStyle(Theme.ink).padding(.horizontal, 23).padding(.top, 49).padding(.bottom, 30)
            ScrollView {
                VStack(spacing: 5) {
                    ForEach([Page.overview, .clean, .purge, .installer, .apps, .disk, .status, .maintenance, .history]) { page in navRow(page) }
                }.padding(.horizontal, 14)
            }.scrollIndicators(.hidden)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 9) {
                    Image(systemName: "desktopcomputer").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    Text(model.snapshot?.hardware.model.isEmpty == false ? model.snapshot!.hardware.model : "我的 Mac")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                }.padding(.horizontal, 10)
                Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 10)
                navRow(.settings)
            }.padding(.horizontal, 14).padding(.bottom, 24)
        }.frame(width: 200).frame(maxHeight: .infinity).background(Theme.sidebar)
    }

    private func navRow(_ page: Page) -> some View {
        Button { model.select(page) } label: {
            HStack(spacing: 12) {
                Image(systemName: page.symbol).font(.system(size: 15, weight: model.page == page ? .semibold : .regular))
                    .frame(width: 19)
                Text(page.rawValue).font(.system(size: 13, weight: model.page == page ? .semibold : .regular))
                Spacer()
            }.foregroundStyle(model.page == page ? Theme.accent : Theme.ink.opacity(0.78))
                .padding(.horizontal, 13).frame(height: 39)
                .background(model.page == page ? Theme.accent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(model.page == page ? .isSelected : [])
    }

    private var pageHeader: some View {
        HStack {
            Text(model.page.rawValue).font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.ink)
            Spacer()
            if model.page == .overview {
                Button { model.refreshStatus() } label: {
                    Label(model.isRefreshing ? "读取中" : "刷新", systemImage: "arrow.clockwise")
                }.buttonStyle(SecondaryButton()).disabled(model.isRefreshing)
                    .help(model.statusDate.map { "更新于 " + $0.formatted(date: .omitted, time: .standard) } ?? "刷新系统状态")
            }
        }
    }

    private var progressFooter: some View {
        HStack(spacing: 14) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.operation ?? "正在处理").font(.system(size: 12, weight: .medium))
                if let started = model.startedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("\(Int(context.date.timeIntervalSince(started))) 秒")
                            .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                }
            }
            Spacer()
            Button("取消") { model.cancel() }.buttonStyle(SecondaryButton()).keyboardShortcut(.cancelAction)
        }.padding(.horizontal, 30).padding(.vertical, 17).background(Theme.surface)
            .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }
}

struct OverviewPage: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 29) {
            if let error = model.statusError {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    Text(error).font(.system(size: 12)).textSelection(.enabled)
                    Spacer()
                    Button("重试") { model.refreshStatus() }.buttonStyle(SecondaryButton())
                }.padding(16).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            }
            diskSummary
            HStack(alignment: .top, spacing: 0) {
                MetricView(title: "处理器", value: model.snapshot.map { String(format: "%.0f", $0.cpu.usage) } ?? "—", unit: "%",
                           detail: model.snapshot.map { "\($0.cpu.coreCount) 核心 · 当前使用率" } ?? "等待引擎读取", fraction: (model.snapshot?.cpu.usage ?? 0) / 100)
                Rectangle().fill(Theme.line).frame(width: 1, height: 70).padding(.horizontal, 25)
                MetricView(title: "内存", value: model.snapshot.map { DisplayFormat.memory(Int64($0.memory.used)) } ?? "—", unit: "",
                           detail: model.snapshot.map { "共 \(DisplayFormat.memory(Int64($0.memory.total)))" + ($0.memory.pressure.isEmpty ? "" : " · \(pressure($0.memory.pressure))") } ?? "等待引擎读取", fraction: (model.snapshot?.memory.usedPercent ?? 0) / 100)
                Rectangle().fill(Theme.line).frame(width: 1, height: 70).padding(.horizontal, 25)
                MetricView(title: "本次运行", value: model.snapshot.map { $0.uptime.replacingOccurrences(of: "d", with: "天").replacingOccurrences(of: "h", with: "时").replacingOccurrences(of: "m", with: "分") } ?? "—", unit: "", detail: "自上次启动以来", fraction: nil)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 14) {
                shortcut(.clean, title: "清理空间")
                shortcut(.apps, title: "卸载应用")
                shortcut(.disk, title: "分析磁盘")
            }
            if let processes = model.snapshot?.topProcesses, !processes.isEmpty {
                DisclosureGroup("活跃进程") {
                    VStack(spacing: 14) {
                    ForEach(Array(processes.prefix(3))) { process in
                        HStack {
                            Text(process.name).font(.system(size: 13)).lineLimit(1)
                            Spacer()
                            Text(String(format: "%.1f%%", process.cpu)).font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    }.padding(.top, 16)
                }.font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }
        }
    }

    private var diskSummary: some View {
        HStack(spacing: 25) {
            VStack(alignment: .leading, spacing: 13) {
                Text("可用空间").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(model.snapshot?.mainDisk.map { DisplayFormat.bytes(Int64($0.available)) } ?? "—")
                        .font(.system(size: 41, weight: .medium, design: .rounded)).tracking(-1)
                }
                if let disk = model.snapshot?.mainDisk {
                    Text("共 \(DisplayFormat.bytes(Int64(disk.total)))")
                        .font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                Button { model.select(.disk); if model.analysis == nil && !model.isBusy { model.scanDisk() } } label: {
                    HStack(spacing: 5) { Text("查看空间分布"); Image(systemName: "arrow.right") }
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
                }.buttonStyle(.plain).padding(.top, 5)
            }.frame(maxWidth: .infinity, alignment: .leading)
            DiskRing(fraction: (model.snapshot?.mainDisk?.usedPercent ?? 0) / 100, available: model.snapshot != nil)
                .frame(width: 168, height: 168)
        }.padding(.horizontal, 28).padding(.vertical, 18)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line.opacity(0.65), lineWidth: 1))
    }

    private func shortcut(_ page: Page, title: String) -> some View {
        Button { model.select(page) } label: {
            HStack(spacing: 12) {
                Image(systemName: page.symbol).font(.system(size: 18)).foregroundStyle(Theme.accent)
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink)
                Spacer()
            }.frame(maxWidth: .infinity, alignment: .leading).padding(17)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(Theme.line, lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func pressure(_ value: String) -> String {
        switch value.lowercased() { case "normal": return "压力正常"; case "warn", "warning": return "压力偏高"; case "critical": return "压力较高"; default: return "压力未知" }
    }
}

struct DiskRing: View {
    let fraction: Double
    let available: Bool
    var body: some View {
        ZStack {
            ForEach(0..<48, id: \.self) { index in
                Circle().trim(from: Double(index) / 48 + 0.0018, to: Double(index + 1) / 48 - 0.0018)
                    .stroke(available && Double(index) / 48 < min(max(fraction, 0), 1) ? Theme.accent : Theme.line, style: StrokeStyle(lineWidth: 22, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 6) {
                Image(systemName: "internaldrive").font(.system(size: 23, weight: .light)).foregroundStyle(Theme.secondary)
                Text(available ? String(format: "%.0f%%", fraction * 100) : "—")
                    .font(.system(size: 23, weight: .medium, design: .rounded)).foregroundStyle(Theme.ink)
                Text("已用").font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
        }.padding(17).accessibilityElement(children: .ignore)
            .accessibilityLabel(available ? "磁盘已使用百分之 \(Int(fraction * 100))" : "磁盘容量读取中")
    }
}

struct MetricView: View {
    let title: String
    let value: String
    let unit: String
    let detail: String
    let fraction: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13)).foregroundStyle(Theme.secondary)
            (Text(value).font(.system(size: 24, weight: .medium, design: .rounded)) + Text(unit).font(.system(size: 13)))
                .foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
            if let fraction {
                GeometryReader { geo in
                    Capsule().fill(Theme.line)
                        .overlay(alignment: .leading) { Capsule().fill(Theme.accent.opacity(0.75)).frame(width: geo.size.width * min(max(fraction, 0), 1)) }
                }.frame(height: 3)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).help(detail)
    }
}
