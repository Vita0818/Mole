import SwiftUI
import AppKit
import ApplicationServices
import ServiceManagement
import MoleCore
import MolePrivilege

enum PersistentHelperState {
    case unsigned, notRegistered, approvalRequired, enabled, missing
    var title: String {
        switch self {
        case .unsigned: return "本地版本"
        case .notRegistered: return "尚未启用"
        case .approvalRequired: return "等待系统批准"
        case .enabled: return "已启用"
        case .missing: return "组件未就绪"
        }
    }
}

struct PermissionStatus {
    var fileAccess: FileAccessProbe = .unchecked
    var finderAutomation: OSStatus = OSStatus(errAEEventNotPermitted)
    var automationChecked = false
    var persistentHelper: PersistentHelperState = .unsigned
}

extension AppModel {
    var persistentHelperReady: Bool { permissions.persistentHelper == .enabled }
    func preparePermissions() {
        refreshPermissions()
        if fullAccessRequested {
            useAdministrator = true
            if !administratorSession.isActive { showingPermissionSetup = true; return }
        }
        if !permissionSetupSeen || permissionSetupBundleLocation != Bundle.main.bundleURL.standardizedFileURL.path {
            showingPermissionSetup = true
        }
    }
    func refreshPermissions() {
        administratorReady = administratorSession.isActive
        if permissions.fileAccess != .unchecked { permissions.fileAccess = FileAccessProbe.check() }
        if permissions.automationChecked { permissions.finderAutomation = finderPermission(request: false) }
        guard Bundle.main.object(forInfoDictionaryKey: "MolePersistentHelperAvailable") as? Bool == true,
              PrivilegeIdentity.teamIdentifier() != nil else { permissions.persistentHelper = .unsigned; return }
        switch SMAppService.daemon(plistName: PrivilegeIdentity.plist).status {
        case .notRegistered: permissions.persistentHelper = .notRegistered
        case .enabled: permissions.persistentHelper = .enabled
        case .requiresApproval: permissions.persistentHelper = .approvalRequired
        case .notFound: permissions.persistentHelper = .missing
        @unknown default: permissions.persistentHelper = .missing
        }
    }
    func rememberPermissionSetup() {
        permissionSetupSeen = true
        permissionSetupBundleLocation = Bundle.main.bundleURL.standardizedFileURL.path
    }
    func completePermissionSetup() {
        guard !fullAccessRequested || administratorSession.isActive else { return }
        rememberPermissionSetup(); showingPermissionSetup = false
    }
    func useBasicAccess() {
        guard !isBusy else { return }
        permissionMode = "basic"; useAdministrator = false
        administratorSession.stop(); administratorReady = false
        completePermissionSetup()
    }
    func checkFileAccess() { permissions.fileAccess = FileAccessProbe.check() }
    func openPrivacy(_ pane: String) {
        guard ["Privacy_AllFiles", "Privacy_AppBundles", "Privacy_Automation"].contains(pane),
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) else { return }
        NSWorkspace.shared.open(url)
    }
    func authorizeFromSetup(_ password: String) {
        guard !password.isEmpty, !password.contains("\n"), password.utf8.count < 4095 else { return }
        let data = Data((password + "\n").utf8)
        run("正在启用管理员会话", readOnly: false) {
            try await self.administratorSession.authorize(data)
            self.permissionMode = "full"
            self.useAdministrator = true
            self.administratorReady = true
            self.permissions.fileAccess = FileAccessProbe.check()
            self.requestFinderPermission()
            if self.permissions.fileAccess != .accessible { self.openPrivacy("Privacy_AllFiles") }
        }
    }
    func lockAdministrator() {
        guard !isBusy else { return }
        administratorSession.stop(); administratorReady = false
    }
    func registerMaintenanceHelper() {
        guard !isBusy, permissions.persistentHelper != .unsigned else { return }
        do {
            try SMAppService.daemon(plistName: PrivilegeIdentity.plist).register()
            useAdministrator = true
            refreshPermissions()
            if permissions.persistentHelper == .approvalRequired { SMAppService.openSystemSettingsLoginItems() }
        } catch { self.error = "后台维护助手未能启用：" + error.localizedDescription; refreshPermissions() }
    }
    func unregisterMaintenanceHelper() {
        guard !isBusy else { return }
        run("正在停用后台维护助手", readOnly: false) {
            self.maintenanceAuthorization.stop()
            try await SMAppService.daemon(plistName: PrivilegeIdentity.plist).unregister()
            self.refreshPermissions()
        }
    }
    func openBackgroundSettings() { SMAppService.openSystemSettingsLoginItems() }
    func requestFinderPermission() {
        permissions.automationChecked = true
        permissions.finderAutomation = finderPermission(request: true)
    }
    private func finderPermission(request: Bool) -> OSStatus {
        var target = AEAddressDesc()
        let id = "com.apple.finder"
        let created = id.withCString { AECreateDesc(DescType(typeApplicationBundleID), $0, id.utf8.count, &target) }
        guard created == noErr else { return OSStatus(created) }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), request)
    }
}

struct PermissionsSection: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 14) {
            Text("权限").font(.system(size: 14, weight: .medium))
            if model.administratorReady {
                Text("管理员已授权").font(.system(size: 12)).foregroundStyle(Theme.accent)
                Button("锁定") { model.lockAdministrator() }.buttonStyle(.plain).foregroundStyle(Theme.accent)
            } else if model.persistentHelperReady {
                Text("维护助手已启用").font(.system(size: 12)).foregroundStyle(Theme.accent)
            }
            Spacer()
            Button("管理权限…") { model.showingPermissionSetup = true }.buttonStyle(SecondaryButton())
        }.disabled(model.isBusy)
    }
}

struct PermissionSetupSheet: View {
    @ObservedObject var model: AppModel
    @State private var password = ""
    @State private var enteringPassword = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text(model.fullAccessRequested ? "完整访问" : "权限设置").font(.system(size: 24, weight: .semibold))
                Spacer()
                if model.administratorReady { Label("root 已验证", systemImage: "checkmark.shield").font(.system(size: 13)).foregroundStyle(Theme.accent) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    permissionRow("root 管理员", detail: "所有管理功能共用，退出后结束", symbol: "lock.shield") {
                        if model.administratorReady {
                            Label("已授权", systemImage: "checkmark").font(.system(size: 12)).foregroundStyle(Theme.accent)
                            Button("锁定") { model.lockAdministrator() }.buttonStyle(SecondaryButton())
                        } else if !enteringPassword && !model.fullAccessRequested {
                            Button("授权") { enteringPassword = true }.buttonStyle(SecondaryButton())
                        }
                    }
                    if (enteringPassword || model.fullAccessRequested) && !model.administratorReady {
                        HStack(spacing: 10) {
                            SecureField("管理员密码", text: $password).textFieldStyle(.roundedBorder).onSubmit(authorize)
                                .help("密码不保存。退出 Mole 后会话结束。")
                            if !model.fullAccessRequested {
                                Button("授权", action: authorize).buttonStyle(PrimaryButton()).disabled(password.isEmpty)
                                Button("取消") { password = ""; enteringPassword = false }.buttonStyle(SecondaryButton())
                            }
                        }.padding(.bottom, 18).padding(.leading, 40)
                    }
                    Divider()
                    permissionRow("完全磁盘访问", detail: "扫描受保护文件，设置后重启 Mole", symbol: "internaldrive") {
                        if !fileAccessTitle.isEmpty { Text(fileAccessTitle).font(.system(size: 12)).foregroundStyle(Theme.secondary) }
                        Button("设置") { model.openPrivacy("Privacy_AllFiles") }.buttonStyle(SecondaryButton())
                    }
                    Divider()
                    permissionRow("应用管理", detail: "卸载其他应用", symbol: "app.badge.checkmark") {
                        Button("设置") { model.openPrivacy("Privacy_AppBundles") }.buttonStyle(SecondaryButton())
                    }
                    Divider()
                    permissionRow("Finder 自动化", detail: "将文件移入废纸篓", symbol: "folder") {
                        if model.permissions.automationChecked && model.permissions.finderAutomation == noErr {
                            Label("已允许", systemImage: "checkmark").font(.system(size: 12)).foregroundStyle(Theme.accent)
                        } else {
                            Button("授权") { model.requestFinderPermission() }.buttonStyle(SecondaryButton())
                        }
                    }
                    Divider()
                    DisclosureGroup("高级设置") {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack {
                                Button("检查文件访问") { model.checkFileAccess() }
                                Button("显示 Mole") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                                Button("自动化设置") { model.openPrivacy("Privacy_Automation") }
                            }.buttonStyle(SecondaryButton())
                            Text(Bundle.main.bundleURL.path).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            if model.permissions.fileAccess == .unavailable {
                                Text("无法自动验证访问状态，请在系统设置中确认。")
                            }
                            Divider()
                            HStack {
                                Text("后台维护助手").fontWeight(.medium)
                                Spacer()
                                Text(model.permissions.persistentHelper.title).foregroundStyle(Theme.secondary)
                            }
                            switch model.permissions.persistentHelper {
                            case .unsigned:
                                Text("本地版使用本次运行授权；长期助手需要正式签名版本。")
                            case .enabled:
                                Button("停用助手") { model.unregisterMaintenanceHelper() }.buttonStyle(SecondaryButton())
                            case .approvalRequired:
                                Button("在系统设置中批准") { model.openBackgroundSettings() }.buttonStyle(SecondaryButton())
                            case .notRegistered:
                                Button("启用助手") { model.registerMaintenanceHelper() }.buttonStyle(SecondaryButton())
                            case .missing:
                                Text("请重新安装完整应用。")
                            }
                            Text("长期助手处理固定维护任务；卸载和 Touch ID 使用本次运行授权。")
                                .foregroundStyle(Theme.secondary)
                        }.font(.system(size: 13)).padding(.vertical, 16)
                    }.font(.system(size: 13)).padding(.top, 18)
                }.padding(.trailing, 6)
            }.disabled(model.isBusy)
            if let error = model.error {
                HStack(alignment: .top) {
                    Text(error).font(.system(size: 13)).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)
                    Spacer()
                    Button("关闭") { model.error = nil }.buttonStyle(.plain)
                }
            }
            HStack {
                if model.isBusy {
                    ProgressView().controlSize(.small)
                    Text(model.operation ?? "正在处理").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    Button("取消") { model.cancel() }.buttonStyle(SecondaryButton())
                }
                if model.fullAccessRequested && !model.administratorReady {
                    Button("基础模式") { password = ""; model.useBasicAccess() }.buttonStyle(SecondaryButton()).disabled(model.isBusy)
                }
                Spacer()
                if model.fullAccessRequested && !model.administratorReady {
                    Button("启用完整访问", action: authorize).buttonStyle(PrimaryButton())
                        .disabled(model.isBusy || password.isEmpty).keyboardShortcut(.defaultAction)
                } else {
                    Button("完成") { password = ""; model.completePermissionSetup() }
                        .buttonStyle(PrimaryButton()).disabled(model.isBusy).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(26).frame(width: 660, height: 600).background(Theme.background)
            .interactiveDismissDisabled(model.fullAccessRequested && !model.administratorReady)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshPermissions() }
            .onDisappear { password = ""; if !model.fullAccessRequested || model.administratorReady { model.rememberPermissionSetup() } }
    }
    private var fileAccessTitle: String {
        switch model.permissions.fileAccess {
        case .unchecked, .unavailable: return ""
        case .accessible: return "可访问"
        case .denied: return "待设置"
        }
    }
    private func permissionRow<Actions: View>(_ title: String, detail: String, symbol: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(Theme.accent).frame(width: 24)
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                Text(detail).font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 12)
            actions()
        }.padding(.vertical, 17)
    }
    private func authorize() {
        guard !password.isEmpty, !model.isBusy else { return }
        let input = password; password = ""; enteringPassword = false
        model.authorizeFromSetup(input)
    }
}
