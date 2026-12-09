import SwiftUI
import AppKit
import MoleCore
import Quartz

struct QuickLookFileView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) { view.previewItem = url as NSURL }
}

struct SelectionToggle: View {
    let id: String
    @Binding var selection: Set<String>
    let label: String
    var body: some View {
        Toggle(label, isOn: Binding(get: { selection.contains(id) }, set: { selected in
            if selected { selection.insert(id) } else { selection.remove(id) }
        })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("选择 \(label)")
    }
}

struct AdminAccessToggle: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 8) {
            if model.administratorReady {
                Label("root 已授权", systemImage: "checkmark.shield").font(.system(size: 12)).foregroundStyle(Theme.accent)
            } else {
                Button("完整访问…") { model.showingPermissionSetup = true }.buttonStyle(.plain).foregroundStyle(Theme.accent)
            }
        }.disabled(model.isBusy).help("在权限设置中统一授权，退出后结束。")
    }
}

struct DebugOutputToggle: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Toggle("诊断日志", isOn: $model.debugOutput).toggleStyle(.checkbox).font(.system(size: 13)).disabled(model.isBusy)
    }
}

struct MountedImagesSection: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("诊断建议弹出的磁盘映像").font(.system(size: 13, weight: .medium))
            ForEach(model.mountedImages) { item in
                HStack {
                    SelectionToggle(id: item.id, selection: $model.selectedMounts, label: item.mount)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.mount).font(.system(size: 12))
                        Text(item.image).font(.system(size: 12)).foregroundStyle(Theme.secondary).textSelection(.enabled)
                    }
                    Spacer()
                }
            }
            Button("检查并弹出所选映像") { model.previewDetach() }.buttonStyle(SecondaryButton()).disabled(model.selectedMounts.isEmpty)
        }.padding(18).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10)).disabled(model.isBusy)
    }
}

struct AuthorizationSheet: View {
    @ObservedObject var model: AppModel
    @State private var password = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("管理员授权", systemImage: "lock.shield").font(.system(size: 22, weight: .semibold))
            Text(model.authorizationTitle ?? "Mole 操作").font(.system(size: 13, weight: .medium))
            Text("本次运行内复用，退出后结束。密码不保存。")
                .font(.system(size: 13)).foregroundStyle(Theme.secondary)
            SecureField("管理员密码", text: $password).textFieldStyle(.roundedBorder).focused($focused).onSubmit(submit)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { password = ""; model.cancelAuthorization() }.buttonStyle(SecondaryButton())
                Button("授权并继续", action: submit).buttonStyle(PrimaryButton()).disabled(password.isEmpty)
            }
        }.padding(28).frame(width: 470).background(Theme.background).onAppear { focused = true }
    }
    private func submit() { guard !password.isEmpty else { return }; let input = password; password = ""; model.submitAuthorization(input) }
}

struct CandidatesPage: View {
    @ObservedObject var model: AppModel
    let kind: CandidateKind
    private var allItems: [CleanupCandidate] { kind == .purge ? model.purgeItems : model.installerItems }
    private var items: [CleanupCandidate] { allItems.filter { model.search.isEmpty || $0.path.localizedCaseInsensitiveContains(model.search) } }
    private var selection: Binding<Set<String>> { kind == .purge ? $model.selectedPurge : $model.selectedInstallers }
    private var selected: [CleanupCandidate] { allItems.filter { selection.wrappedValue.contains($0.id) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                if kind == .purge {
                    Menu {
                        Button("扫描路径…") { model.select(.settings); model.loadConfiguration(.purge) }
                        Toggle("显示空目录", isOn: $model.includeEmptyArtifacts)
                        Toggle("诊断日志", isOn: $model.debugOutput)
                    } label: { Label("选项", systemImage: "slider.horizontal.3") }.menuStyle(.borderlessButton).fixedSize()
                } else { OperationOptions(model: model) }
                Spacer()
                Button("扫描") { model.scanCandidates(kind) }.buttonStyle(PrimaryButton())
            }.disabled(model.isBusy)
            if model.candidateDates[kind] == nil {
                EmptyState(icon: kind == .purge ? "shippingbox" : "opticaldiscdrive", title: "暂无扫描结果")
            } else {
                HStack {
                    Text("已选 \(selected.count) 项 · 约 \(DisplayFormat.bytes(selected.reduce(0) { $0 + $1.bytes }))")
                        .font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    Spacer()
                    Menu("选择") {
                        Button("全选当前结果") { selection.wrappedValue.formUnion(items.map(\.id)) }
                        Button("反选") { selection.wrappedValue = CandidateSelection.invert(selection.wrappedValue, visible: items) }
                        Button("清除") { selection.wrappedValue = [] }
                        if kind == .purge {
                            Menu("跳过项目") {
                                ForEach(Array(Set(items.map(\.group))).sorted(), id: \.self) { group in
                                    Button(group) { selection.wrappedValue = CandidateSelection.skipProject(group, selection: selection.wrappedValue, items: allItems) }
                                }
                            }
                        }
                    }.fixedSize()
                    Button("移除所选") { model.reviewCandidates(kind) }.buttonStyle(PrimaryButton()).disabled(selected.isEmpty)
                }.disabled(model.isBusy)
                SearchField(text: $model.search, placeholder: "搜索名称或路径")
                if items.isEmpty { EmptyState(icon: "magnifyingglass", title: "没有匹配的项目") }
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            SelectionToggle(id: item.id, selection: selection, label: item.name).disabled(model.isBusy)
                            Image(systemName: kind == .purge ? "folder" : "doc.zipper").foregroundStyle(Theme.accent)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.name).font(.system(size: 14)).lineLimit(1)
                                Text(item.group).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
                            }.help(item.path)
                            Spacer()
                            if item.cloud { Text("云同步").font(.system(size: 12)).foregroundStyle(.orange) }
                            if item.activity == "recent" { Text("近期使用").font(.system(size: 12)).foregroundStyle(Theme.secondary) }
                            if item.activity == "uncertain" { Text("活动未知").font(.system(size: 12)).foregroundStyle(.orange) }
                            Text(item.sizeKnown ? DisplayFormat.bytes(item.bytes) : "未知")
                                .font(.system(size: 12, design: .monospaced)).frame(width: 85, alignment: .trailing)
                            RevealButton(path: item.path)
                        }.padding(.vertical, 14)
                        Divider()
                    }
                }
            }
        }
    }
}

struct ConfigurationSection: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Picker("配置项目", selection: $model.configKind) {
                ForEach(ConfigurationKind.allCases) { kind in Text(kind.title).tag(kind) }
            }.pickerStyle(.segmented).disabled(model.isBusy)
                .onChange(of: model.configKind) { _, kind in if !model.isBusy { model.loadConfiguration(kind) } }
            Text(model.configKind == .purge ? "每行一个路径，支持 ~。" : "每行一条保护规则。")
                .font(.system(size: 13)).foregroundStyle(Theme.secondary)
            TextEditor(text: $model.configText).font(.system(size: 12, design: .monospaced))
                .frame(height: 170).padding(8).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                .disabled(!model.configLoaded || model.isBusy)
                .accessibilityLabel(model.configKind.title)
            HStack {
                Text(model.configMessage).font(.system(size: 12)).foregroundStyle(Theme.accent)
                Spacer()
                Button("读取") { model.loadConfiguration(model.configKind) }.buttonStyle(SecondaryButton())
                Button("保存") { model.saveConfiguration() }.buttonStyle(PrimaryButton()).disabled(!model.configLoaded)
            }.disabled(model.isBusy)
        }
    }
}

struct MoleHistorySection: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Button("刷新") { model.loadMoleHistory() }.buttonStyle(SecondaryButton()).disabled(model.isBusy)
                Button("复制 JSON") { model.copyJSON(model.historyJSON) }.buttonStyle(SecondaryButton()).disabled(model.historyJSON == nil)
            }
            HStack {
                Text("最近").font(.system(size: 13))
                TextField("1–200", value: $model.historyLimit, format: .number).textFieldStyle(.roundedBorder).frame(width: 70)
                Text("条").font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }.disabled(model.isBusy)
            if let history = model.moleHistory {
                DisclosureGroup("操作会话（\(history.sessions.count)）") {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(history.sessions.enumerated()), id: \.offset) { _, session in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(session.command).font(.system(size: 12, weight: .semibold))
                                    Spacer(); Text("\(session.items) 项 · \(session.size)").font(.system(size: 12))
                                }
                                Text(session.startedAt + " → " + session.endedAt).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                Text("移除 \(session.actions["removed"] ?? 0) · 废纸篓 \(session.actions["trashed"] ?? 0) · 跳过 \(session.actions["skipped"] ?? 0) · 失败 \(session.actions["failed"] ?? 0)")
                                    .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
                        }
                    }.padding(.vertical, 10)
                }
                DisclosureGroup("删除记录（\(history.deletions.count)）") {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(history.deletions.enumerated()), id: \.offset) { _, entry in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.path).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                                Text("\(entry.timestamp) · \(entry.mode) · \(entry.status)")
                                    .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(.vertical, 10)
                }
            }
        }
    }
}

struct LargeFilesList: View {
    @ObservedObject var model: AppModel
    private var files: [DiskAnalysis.LargeFile] {
        (model.analysis?.largeFiles ?? []).filter { model.search.isEmpty || $0.path.localizedCaseInsensitiveContains(model.search) }
    }
    var body: some View {
        if files.isEmpty {
            EmptyState(icon: "doc", title: "没有大文件结果")
        } else {
            LazyVStack(spacing: 0) {
                ForEach(files) { file in
                    HStack(spacing: 12) {
                        SelectionToggle(id: file.path, selection: $model.selectedDiskPaths, label: file.name).disabled(model.isBusy || !model.analysisComplete)
                        Text(file.name).font(.system(size: 14)).lineLimit(1).help(file.path)
                        Spacer()
                        Text(DisplayFormat.bytes(file.size)).font(.system(size: 12, design: .monospaced))
                        FileActions(model: model, path: file.path)
                    }.padding(.vertical, 14).id(file.path)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }.scrollTargetLayout()
        }
    }
}

struct StatusPage: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text(model.isWatching ? "监控中" : "已暂停").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                Spacer()
                Menu {
                    Button("复制 JSON") { model.copyJSON(model.statusJSON) }.disabled(model.statusJSON == nil)
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("系统状态操作")
                Button(model.isWatching ? "暂停" : "开始监控") { model.isWatching ? model.stopWatching() : model.startWatching() }.buttonStyle(SecondaryButton())
            }
            DisclosureGroup("监控选项") {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("刷新间隔")
                        TextField("秒", value: $model.statusInterval, format: .number).textFieldStyle(.roundedBorder).frame(width: 80)
                        Text("秒").foregroundStyle(Theme.secondary)
                    }
                    HStack {
                        Toggle("CPU 提示", isOn: $model.statusAlerts)
                        TextField("阈值", value: $model.cpuThreshold, format: .number).textFieldStyle(.roundedBorder).frame(width: 65)
                        Text("%")
                        Stepper("持续 \(model.cpuWindow) 分钟", value: $model.cpuWindow, in: 1...60)
                    }
                }.font(.system(size: 13)).padding(.vertical, 14).disabled(model.isWatching)
                    .help("暂停监控后可修改。")
            }.font(.system(size: 13))
            if let error = model.statusError { Text(error).font(.system(size: 13)).foregroundStyle(.orange).textSelection(.enabled) }
            if let s = model.snapshot {
                HStack(spacing: 30) {
                    MetricView(title: "健康评分", value: s.healthScore.map(String.init) ?? "—", unit: " / 100", detail: s.healthScoreMsg ?? "", fraction: nil)
                    MetricView(title: "CPU", value: String(format: "%.1f", s.cpu.usage), unit: "%", detail: "\(s.cpu.coreCount) 核心", fraction: s.cpu.usage / 100)
                    MetricView(title: "内存", value: DisplayFormat.memory(Int64(s.memory.used)), unit: "", detail: "共 \(DisplayFormat.memory(Int64(s.memory.total)))", fraction: s.memory.usedPercent / 100)
                }
                ForEach(Array((s.processAlerts ?? []).enumerated()), id: \.offset) { _, alert in
                    Text("\(alert.name) · CPU \(number(alert.cpu))% · 持续 \(alert.window)")
                        .font(.system(size: 13)).foregroundStyle(.orange)
                }
                network(s)
                if let battery = s.batteries?.first { valueRow("电池", "\(Int(battery.percent))% · \(battery.status)") }
                DisclosureGroup("处理器与内存") { processor(s).padding(.top, 16) }
                Divider()
                DisclosureGroup("存储详情") { disks(s).padding(.top, 16) }
                Divider()
                DisclosureGroup("电源与温度") { power(s).padding(.top, 16) }
                Divider()
                DisclosureGroup("进程") { processes(s).padding(.top, 16) }
                if let devices = s.bluetooth, !devices.isEmpty {
                    Divider()
                    DisclosureGroup("蓝牙设备") {
                        VStack(spacing: 12) {
                            ForEach(Array(devices.enumerated()), id: \.offset) { _, device in valueRow(device.name, "\(device.connected ? "已连接" : "未连接") · \(device.battery)") }
                        }.padding(.top, 16)
                    }
                }
            } else { EmptyState(icon: "waveform.path.ecg", title: "正在读取系统状态") }
        }.font(.system(size: 13))
    }

    private func processor(_ s: SystemSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            valueRow("负载 · 1 / 5 / 15 分钟", "\(number(s.cpu.load1)) / \(number(s.cpu.load5)) / \(number(s.cpu.load15))")
            if let cores = s.cpu.perCore, !cores.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], alignment: .leading, spacing: 10) {
                    ForEach(Array(cores.enumerated()), id: \.offset) { index, usage in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("核心 \(index + 1) · \(Int(usage))%").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            ProgressView(value: min(100, max(0, usage)), total: 100).tint(Theme.accent)
                        }
                    }
                }
            }
            valueRow("可用内存", s.memory.available.map { DisplayFormat.memory(Int64($0)) } ?? "—")
            valueRow("交换空间", s.memory.swapUsed.map { DisplayFormat.memory(Int64($0)) } ?? "—")
            valueRow("内存压力", s.memory.pressure.isEmpty ? "未提供" : s.memory.pressure)
            ForEach(Array((s.gpu ?? []).enumerated()), id: \.offset) { _, gpu in
                valueRow("GPU · " + gpu.name, (gpu.usage >= 0 ? "\(number(gpu.usage))%" : "使用率未提供") + " · \(gpu.coreCount) 核心")
                if gpu.memoryTotal > 0 { valueRow("图形内存", "\(number(gpu.memoryUsed)) / \(number(gpu.memoryTotal)) MB") }
                if !gpu.note.isEmpty { valueRow("GPU 备注", gpu.note) }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    private func network(_ s: SystemSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "网络")
            ForEach(Array((s.network ?? []).enumerated()), id: \.offset) { _, network in
                valueRow(network.name + " · " + (network.ip ?? ""), "↓ \(number(network.rxRateMbs)) MB/s    ↑ \(number(network.txRateMbs)) MB/s")
            }
            if let data = s.networkHistory {
                HStack(spacing: 30) {
                    NetworkSparkline(values: data.rxHistory ?? [], title: "下载")
                    NetworkSparkline(values: data.txHistory ?? [], title: "上传")
                }
            }
            if let proxy = s.proxy { valueRow("代理", proxy.enabled ? "\(proxy.type) · \(proxy.host)" : "未启用") }
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    private func disks(_ s: SystemSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(s.disks.enumerated()), id: \.offset) { _, disk in
                valueRow(disk.mount, "\(DisplayFormat.bytes(Int64(disk.used))) / \(DisplayFormat.bytes(Int64(disk.total))) · SMART \(disk.smartStatus ?? "未知")")
            }
            if let io = s.diskIo { valueRow("磁盘 I/O", "读取 \(number(io.readRate)) MB/s · 写入 \(number(io.writeRate)) MB/s") }
            if let trash = s.trashSize { valueRow("废纸篓", (s.trashApprox == true ? "约 " : "") + DisplayFormat.bytes(Int64(trash))) }
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    private func power(_ s: SystemSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array((s.batteries ?? []).enumerated()), id: \.offset) { _, battery in
                valueRow("电池", "\(Int(battery.percent))% · \(battery.status) · \(battery.timeLeft ?? "")")
                valueRow("电池健康", "\(battery.health ?? "—") · 循环 \(battery.cycleCount.map(String.init) ?? "—") · 最大容量 \(battery.capacity.map(String.init) ?? "—")%")
            }
            if let t = s.thermal {
                valueRow("CPU / GPU 温度", "\(temperature(t.cpuTemp)) / \(temperature(t.gpuTemp))")
                valueRow("电池温度", temperature(t.batteryTemp))
                valueRow("风扇", t.fanCount > 0 ? "\(t.fanSpeed) RPM · \(t.fanCount) 个风扇" : "未提供")
                valueRow("系统 / 电池功率", "\(number(t.systemPower)) W / \(number(t.batteryPower)) W")
            }
            ForEach(Array((s.sensors ?? []).enumerated()), id: \.offset) { _, sensor in valueRow(sensor.label, "\(number(sensor.value)) \(sensor.unit) · \(sensor.note)") }
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    private func processes(_ s: SystemSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(s.topProcesses ?? []) { process in valueRow("\(process.name) · \(process.pid)", "CPU \(number(process.cpu))% · 内存 \(number(process.memory))%") }
            valueRow("僵尸进程", s.zombieCount.map(String.init) ?? "未采样")
            ForEach(Array((s.zombieParents ?? []).enumerated()), id: \.offset) { _, owner in valueRow("\(owner.name) · \(owner.pid)", "\(owner.count) 个") }

        }
    }

    private func valueRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.secondary).textSelection(.enabled)
            Spacer()
            Text(value).font(.system(size: 12, design: .monospaced)).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
    private func number(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "—" }
    private func temperature(_ value: Double) -> String { value > 0 ? number(value) + " °C" : "未提供" }
}

struct NetworkSparkline: View {
    let values: [Double]
    let title: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            GeometryReader { geo in
                Path { path in
                    let peak = max(values.max() ?? 0, 0.01)
                    for (index, value) in values.enumerated() {
                        let point = CGPoint(x: geo.size.width * Double(index) / Double(max(1, values.count - 1)),
                                            y: geo.size.height * (1 - min(1, max(0, value / peak))))
                        if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }.stroke(Theme.accent, lineWidth: 1.5)
            }.frame(height: 40)
        }.accessibilityLabel("\(title)最近采样曲线")
    }
}
