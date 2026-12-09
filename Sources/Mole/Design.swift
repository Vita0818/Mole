import SwiftUI
import AppKit
import MoleCore

enum Theme {
    static let accent = Color(light: 0x23878A, dark: 0x6CCAC8)
    static let ink = Color(light: 0x24363A, dark: 0xE0ECEC)
    static let secondary = Color(light: 0x61747A, dark: 0x91A5A9)
    static let background = Color(light: 0xF7F9FA, dark: 0x172024)
    static let sidebar = Color(light: 0xEDF1F2, dark: 0x1D292D)
    static let surface = Color(light: 0xFFFFFF, dark: 0x202E32)
    static let line = Color(light: 0xE1E7E8, dark: 0x344348)
    static let colors: [Color] = [accent, Color(light: 0x71B2AD, dark: 0x97BCB6), Color(light: 0xA4CBCD, dark: 0x5D9399), Color(light: 0x658D9D, dark: 0x7E99B6), Color(light: 0xB2C2C7, dark: 0x627578)]
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let v = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((v >> 16) & 255) / 255,
                           green: Double((v >> 8) & 255) / 255,
                           blue: Double(v & 255) / 255, alpha: 1)
        })
    }
}

struct PrimaryButton: ButtonStyle {
    var destructive = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 18).padding(.vertical, 11)
            .foregroundStyle(.white)
            .background((destructive ? Color(red: 0.71, green: 0.29, blue: 0.24) : Color(red: 0.12, green: 0.47, blue: 0.48))
                .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.35), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(RoundedRectangle(cornerRadius: 9))
    }
}

struct SecondaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 13).padding(.vertical, 9)
            .foregroundStyle(Theme.ink.opacity(enabled ? 1 : 0.35))
            .background(configuration.isPressed ? Theme.line : Theme.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
    }
}

struct LogoMark: View {
    var size: CGFloat = 40
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27).fill(Theme.accent)
            UnevenRoundedRectangle(topLeadingRadius: size * 0.25, bottomLeadingRadius: size * 0.08,
                                   bottomTrailingRadius: size * 0.25, topTrailingRadius: size * 0.08)
                .fill(.white).frame(width: size * 0.40, height: size * 0.60).rotationEffect(.degrees(28))
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct SectionHeading: View {
    let title: String
    var trailing: String? = nil
    var body: some View {
        HStack {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
            Spacer()
            if let trailing { Text(trailing).font(.system(size: 12)).foregroundStyle(Theme.secondary) }
        }
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    var detail = ""
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 35, weight: .light)).foregroundStyle(Theme.accent)
                .padding(.bottom, 7)
            Text(title).font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.ink)
            if !detail.isEmpty {
                Text(detail).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center).lineSpacing(4).frame(maxWidth: 390)
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 46)
    }
}

struct AppIconView: View {
    let path: String
    var size: CGFloat = 38
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().interpolation(.high)
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct RevealButton: View {
    let path: String
    var body: some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: {
            Image(systemName: "arrow.up.forward.square").font(.system(size: 13)).foregroundStyle(Theme.secondary)
        }.buttonStyle(.plain).help("在 Finder 中显示").accessibilityLabel("在 Finder 中显示 \(URL(fileURLWithPath: path).lastPathComponent)")
    }
}

struct TextReport: View {
    let text: String
    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            Text(text.isEmpty ? "无附加信息" : text)
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.ink)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(16)
        }.background(Theme.sidebar, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct OperationOptions: View {
    @ObservedObject var model: AppModel
    var administrator = false
    var body: some View {
        Menu {
            Toggle("诊断日志", isOn: $model.debugOutput)
            Divider()
            Button("权限设置…") { model.showingPermissionSetup = true }
        } label: { Label("选项", systemImage: "slider.horizontal.3") }
            .menuStyle(.borderlessButton).fixedSize().disabled(model.isBusy)
    }
}

struct FileActions: View {
    @ObservedObject var model: AppModel
    let path: String
    var body: some View {
        Menu {
            Button("打开") { model.openDiskPaths([path]) }
            Button("快速查看") { model.quickLookURL = URL(fileURLWithPath: path) }
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24).disabled(model.isBusy)
            .help("项目操作").accessibilityLabel("\(URL(fileURLWithPath: path).lastPathComponent) 的操作")
    }
}
