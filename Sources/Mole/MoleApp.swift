import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard let model else { return .terminateNow }
            Task { @MainActor in
                await model.shutdown()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.stopAll() }
    }
}

@main struct MoleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var prepared = false
    @State private var minimized = false
    @State private var hidden = false
    private var readsActive: Bool {
        prepared && !model.isShuttingDown && scenePhase == .active && !minimized && !hidden && !model.showingPermissionSetup
    }
    private var overviewActive: Bool {
        readsActive && model.page == .overview && model.refreshOverview
    }
    var body: some Scene {
        Window("Mole", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 960, minHeight: 680)
                .preferredColorScheme(model.appearance == "light" ? .light : model.appearance == "dark" ? .dark : nil)
                .task {
                    delegate.model = model
                    model.preparePermissions()
                    prepared = true
                    model.setForeground(readsActive)
                }
                .onChange(of: scenePhase) { _, phase in
                    if prepared { model.setForeground(phase == .active && !minimized && !hidden && !model.showingPermissionSetup) }
                }
                .onChange(of: model.showingPermissionSetup) { _, showing in
                    if prepared { model.setForeground(scenePhase == .active && !minimized && !hidden && !showing) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { _ in minimized = true; model.setForeground(false) }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { _ in minimized = false; model.setForeground(readsActive) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in hidden = true; model.setForeground(false) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in hidden = false; model.setForeground(readsActive) }
                .task(id: overviewActive) {
                    guard overviewActive else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(10)) } catch { break }
                        if model.refreshOverview && model.page == .overview && NSApp.isActive { model.refreshStatus() }
                    }
                }
        }
        .defaultSize(width: 1120, height: 780)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 Mole") { model.showingAbout = true; model.select(.settings) }
            }
            CommandGroup(after: .newItem) {
                Button("权限设置…") { model.showingPermissionSetup = true }
                    .disabled(model.isBusy)
                Button("选择文件夹…") { model.select(.disk); model.chooseFolder() }
                    .keyboardShortcut("o", modifiers: .command).disabled(model.isBusy)
                Button("刷新当前页面") {
                    switch model.page {
                    case .overview: model.refreshStatus()
                    case .apps: model.scanApps()
                    case .disk: model.refreshAnalysis()
                    case .clean: model.scanCleanup()
                    default: break
                    }
                }.keyboardShortcut("r", modifiers: .command).disabled(model.isBusy)
            }
            CommandMenu("导航") {
                ForEach(Array(Page.allCases.prefix(9).enumerated()), id: \.element) { index, page in
                    Button(page.rawValue) { model.select(page) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                }
                Button("系统状态") { model.select(.status) }
            }
        }
    }
}
