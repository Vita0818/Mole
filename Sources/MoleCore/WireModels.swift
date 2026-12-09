import Foundation

public enum WireRecords {
    public static func decode(_ data: Data, width: Int) throws -> [[String]] {
        guard let text = String(data: data, encoding: .utf8), width > 0 else { throw EngineError.failed("引擎返回了无效的文件名编码。") }
        if text.isEmpty { return [] }
        var fields = text.components(separatedBy: "\0")
        guard fields.removeLast() == "", fields.count % width == 0 else { throw EngineError.failed("扫描结果不完整，请重试。") }
        return stride(from: 0, to: fields.count, by: width).map { Array(fields[$0..<$0+width]) }
    }
    public static func selection(_ items: [(path: String, identity: String)]) -> Data {
        Data(items.map { $0.path + "\0" + $0.identity + "\0" }.joined().utf8)
    }
}

public struct AnalysisFrame: Decodable, Sendable {
    public let analysis: DiskAnalysis
    public let scanning: Bool
    public let filesScanned: Int64
    public let dirsScanned: Int64
    public let bytesScanned: Int64
    public let currentPath: String
    public let status: String
    public let snapshotCount: Int?
    public let snapshotFresh: Bool
    public let error: String?
}

public enum ApplicationMetadata {
    public static func attach(_ data: Data, to apps: [InstalledApp]) throws -> [InstalledApp] {
        var records = [String: (Int64, String, Int64)]()
        for row in try WireRecords.decode(data, width: 4) {
            guard let epoch = Int64(row[1]), let size = Int64(row[3]), epoch >= 0, size >= 0 else {
                throw EngineError.failed("应用使用信息格式无效。")
            }
            records[row[0]] = (epoch, row[2], size)
        }
        return apps.map { app in
            var item = app
            if let (epoch, label, size) = records[app.path] {
                item.lastUsedEpoch = epoch; item.lastUsed = label; item.sizeKb = size
            }
            return item
        }
    }
}

public enum ApplicationSort: String, CaseIterable, Identifiable {
    case size = "占用空间", name = "名称", lastUsed = "使用时间"
    public var id: String { rawValue }
    public func sorted(_ apps: [InstalledApp], ascending: Bool) -> [InstalledApp] {
        apps.sorted { a, b in
            if self == .lastUsed {
                let aKnown = (a.lastUsedEpoch ?? 0) > 0, bKnown = (b.lastUsedEpoch ?? 0) > 0
                if aKnown != bKnown { return aKnown }
            }
            let comparison: ComparisonResult
            switch self {
            case .name: comparison = a.name.localizedStandardCompare(b.name)
            case .size: comparison = a.sizeBytes == b.sizeBytes ? .orderedSame : (a.sizeBytes < b.sizeBytes ? .orderedAscending : .orderedDescending)
            case .lastUsed:
                let x = a.lastUsedEpoch ?? 0, y = b.lastUsedEpoch ?? 0
                comparison = x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
            }
            if comparison == .orderedSame { return a.path < b.path }
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
    }
}

public enum CandidateSelection {
    public static func invert(_ selection: Set<String>, visible: [CleanupCandidate]) -> Set<String> {
        selection.symmetricDifference(visible.map(\.id))
    }
    public static func skipProject(_ group: String, selection: Set<String>, items: [CleanupCandidate]) -> Set<String> {
        selection.subtracting(items.filter { $0.group == group }.map(\.id))
    }
}

public struct MountedImage: Identifiable, Sendable {
    public let image: String
    public let mount: String
    public let identity: String
    public var id: String { mount }
    public var selection: (path: String, identity: String) { (mount, identity) }
    public static func decode(_ data: Data) throws -> [Self] {
        try WireRecords.decode(data, width: 3).map { row in
            guard row[0].hasPrefix("/"), row[1].hasPrefix("/Volumes/"), !row[2].isEmpty else { throw EngineError.invalidPreview }
            return Self(image: row[0], mount: row[1], identity: row[2])
        }
    }
}

public enum CandidateKind: String, CaseIterable, Identifiable, Sendable {
    case purge, installer
    public var id: String { rawValue }
    public var title: String { self == .purge ? "项目产物" : "安装包" }
}

public struct CleanupCandidate: Identifiable, Sendable {
    public let path: String
    public let bytes: Int64
    public let group: String
    public let activity: String
    public let identity: String
    public let cloud: Bool
    public let sizeKnown: Bool
    public var id: String { path }
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
    public var selectedByDefault: Bool { activity == "old" || activity == "installer" }
    public var selection: (path: String, identity: String) { (path, identity) }
    public static func decode(_ data: Data) throws -> [Self] {
        try WireRecords.decode(data, width: 7).map { row in
            guard row[0].hasPrefix("/"), let size = Int64(row[1]), size >= 0, !row[4].isEmpty,
                  ["true", "false"].contains(row[5]), ["true", "false"].contains(row[6]) else { throw EngineError.failed("无法读取扫描项目。") }
            return Self(path: row[0], bytes: size, group: row[2], activity: row[3], identity: row[4], cloud: row[5] == "true", sizeKnown: row[6] == "true")
        }
    }
}

public struct MaintenanceAction: Identifiable, Hashable, Sendable {
    public let id: String
    public let engineTitle: String
    public let detail: String
    public var title: String {
        Self.titles[id] ?? engineTitle
    }
    public static let titles = [
        "system_maintenance": "DNS 与 Spotlight 检查", "cache_refresh": "刷新文件预览",
        "saved_state_cleanup": "清理旧应用状态", "fix_broken_configs": "修复损坏的偏好设置",
        "network_optimization": "刷新网络缓存", "sqlite_vacuum": "优化应用数据库",
        "launch_services_rebuild": "修复「打开方式」", "prevent_network_dsstore": "减少网络磁盘的 .DS_Store 文件",
        "legacy_overrides_audit": "检查旧工具遗留设置", "network_stack_optimize": "刷新网络路由与 ARP",
        "disk_permissions_repair": "修复用户目录权限", "spotlight_index_optimize": "检查与重建 Spotlight 索引",
        "spotlight_orphan_rules_cleanup": "清理 Spotlight 失效规则", "periodic_maintenance": "运行系统定期维护",
        "shared_file_list_repair": "修复收藏与最近使用列表", "disk_verify": "检查磁盘文件系统",
        "login_items_audit": "检查登录项", "quarantine_cleanup": "清理下载隔离记录",
        "launch_agents_cleanup": "清理失效的启动代理", "notification_cleanup": "清理旧通知",
        "coreduet_cleanup": "清理旧使用统计"
    ]
    public static func decode(_ data: Data) throws -> [Self] {
        try WireRecords.decode(data, width: 3).map { Self(id: $0[0], engineTitle: $0[1], detail: $0[2]) }
    }
}

public struct MoleHistory: Decodable, Sendable {
    public let sessions: [Session]
    public let deletions: [Deletion]
    public let logs: Logs
    public struct Logs: Decodable, Sendable { public let operations: String; public let deletions: String }
    public struct Session: Decodable, Sendable {
        public let command: String
        public let startedAt: String
        public let endedAt: String
        public let items: Int
        public let size: String
        public let operationCount: Int
        public let failedTasks: Int
        public let actions: [String: Int]
    }
    public struct Deletion: Decodable, Sendable {
        public let timestamp: String
        public let mode: String
        public let status: String
        public let sizeKb: Int64?
        public let path: String
    }
}

public struct TrashPlan: Codable, Sendable {
    public let createdAt: Int64
    public let items: [Item]
    public struct Item: Codable, Sendable { public let path: String; public let identity: String }
}

public enum ConfigurationKind: String, CaseIterable, Identifiable {
    case clean, optimize, purge
    public var id: String { rawValue }
    public var title: String {
        switch self { case .clean: return "清理保护列表"; case .optimize: return "维护排除列表"; case .purge: return "项目扫描路径" }
    }
}
