import Foundation

public struct SystemSnapshot: Decodable, Sendable {
    public let host: String
    public let uptime: String
    public let hardware: Hardware
    public let cpu: CPU
    public let memory: Memory
    public let disks: [Disk]
    public let topProcesses: [SystemProcess]?
    public let network: [Network]?
    public let batteries: [Battery]?
    public let healthScore: Int?
    public let healthScoreMsg: String?
    public let gpu: [GPU]?
    public let diskIo: DiskIO?
    public let networkHistory: NetworkHistory?
    public let proxy: Proxy?
    public let thermal: Thermal?
    public let bluetooth: [Bluetooth]?
    public let sensors: [Sensor]?
    public let zombieCount: Int?
    public let zombieParents: [ZombieParent]?
    public let processStale: Bool?
    public let processCollectedAt: String?
    public let processAlerts: [ProcessAlert]?
    public let trashSize: UInt64?
    public let trashApprox: Bool?

    public var mainDisk: Disk? {
        disks.first { $0.mount == "/System/Volumes/Data" } ?? disks.first { $0.mount == "/" } ?? disks.first
    }
    public struct Hardware: Decodable, Sendable {
        public let model: String
        public let cpuModel: String
        public let totalRam: String
        public let osVersion: String
    }
    public struct CPU: Decodable, Sendable {
        public let usage: Double
        public let coreCount: Int
        public let perCore: [Double]?
        public let load1: Double?
        public let load5: Double?
        public let load15: Double?
        public let pCoreCount: Int?
        public let eCoreCount: Int?
    }
    public struct Memory: Decodable, Sendable {
        public let used: UInt64
        public let total: UInt64
        public let usedPercent: Double
        public let pressure: String
        public let swapUsed: UInt64?
        public let available: UInt64?
        public let cached: UInt64?
    }
    public struct Disk: Decodable, Sendable {
        public let mount: String
        public let used: UInt64
        public let total: UInt64
        public let usedPercent: Double
        public let external: Bool?
        public let smartStatus: String?
        public var available: UInt64 { total > used ? total - used : 0 }
    }
    public struct Network: Decodable, Sendable {
        public let name: String
        public let rxRateMbs: Double
        public let txRateMbs: Double
        public let ip: String?
    }
    public struct Battery: Decodable, Sendable {
        public let percent: Double
        public let status: String
        public let timeLeft: String?
        public let health: String?
        public let cycleCount: Int?
        public let capacity: Int?
    }
    public struct GPU: Decodable, Sendable {
        public let name: String; public let usage: Double; public let memoryUsed: Double
        public let memoryTotal: Double; public let coreCount: Int; public let note: String
    }
    public struct DiskIO: Decodable, Sendable { public let readRate: Double; public let writeRate: Double }
    public struct NetworkHistory: Decodable, Sendable { public let rxHistory: [Double]?; public let txHistory: [Double]? }
    public struct Proxy: Decodable, Sendable { public let enabled: Bool; public let type: String; public let host: String }
    public struct Thermal: Decodable, Sendable {
        public let cpuTemp: Double; public let gpuTemp: Double; public let batteryTemp: Double
        public let fanSpeed: Int; public let fanCount: Int; public let systemPower: Double
        public let adapterPower: Double; public let batteryPower: Double
    }
    public struct Bluetooth: Decodable, Sendable { public let name: String; public let connected: Bool; public let battery: String }
    public struct Sensor: Decodable, Sendable { public let label: String; public let value: Double; public let unit: String; public let note: String }
    public struct ZombieParent: Decodable, Sendable { public let pid: Int; public let name: String; public let count: Int }
    public struct ProcessAlert: Decodable, Sendable {
        public let pid: Int; public let name: String
        public let cpu: Double; public let threshold: Double; public let window: String
        public let triggeredAt: String; public let status: String
    }
}

public struct SystemProcess: Decodable, Identifiable, Sendable {
    public let pid: Int
    public let name: String
    public let cpu: Double
    public let memory: Double
    public var id: Int { pid }
}

public struct DiskAnalysis: Codable, Sendable {
    public let path: String
    public let entries: [DiskEntry]?
    public let totalSize: Int64
    public let totalFiles: Int64?
    public let largeFiles: [LargeFile]?
    public let overview: Bool?
    public var coverageChecked: Bool? = nil
    public var readIssues: [ScanReadIssue]? = nil
    public var readIssueCount: Int? = nil
    public var hasIncompleteResults: Bool { (readIssueCount ?? readIssues?.count ?? 0) > 0 }
    public var permitsRemoval: Bool { coverageChecked == true && !hasIncompleteResults }
    public func hasReadIssue(at path: String) -> Bool {
        let issues = readIssues ?? []
        // The engine bounds the displayed issue list. Do not label an omitted
        // affected entry as measured just because its diagnostic was truncated.
        if (readIssueCount ?? issues.count) > issues.count { return true }
        let path = URL(fileURLWithPath: path).standardizedFileURL.path
        return issues.contains {
            let affected = URL(fileURLWithPath: $0.path).standardizedFileURL.path
            return affected == path || affected.hasPrefix(path + "/") || path.hasPrefix(affected == "/" ? "/" : affected + "/")
        }
    }
    public struct LargeFile: Codable, Identifiable, Sendable {
        public let name: String
        public let path: String
        public let size: Int64
        public var id: String { path }
    }
}

public struct ScanReadIssue: Codable, Sendable {
    public let path: String
    public let kind: String
    public let detail: String
    public var explanation: String {
        switch kind {
        case "permission": return "没有读取权限"
        case "missing": return "扫描时项目已移动或消失"
        case "timeout": return "读取超时"
        default: return "未能完整读取"
        }
    }
}

public struct DiskEntry: Codable, Identifiable, Sendable {
    public let name: String
    public let path: String
    public let size: Int64
    public let isDir: Bool
    public var insight: Bool? = nil
    public var cleanable: Bool? = nil
    public var lastAccess: String? = nil
    public var id: String { path }
}

public struct InstalledApp: Codable, Identifiable, Sendable {
    public let name: String
    public let bundleId: String
    public let source: String
    public let uninstallName: String
    public let path: String
    public let size: String
    public var lastUsedEpoch: Int64? = nil
    public var lastUsed: String? = nil
    public var sizeKb: Int64? = nil
    public var id: String { path }
    public var sizeBytes: Int64 { sizeKb.flatMap { $0 > 0 && $0 <= Int64.max / 1024 ? $0 * 1024 : nil } ?? DisplayFormat.parseBytes(size) ?? 0 }
}

public struct CleanupItem: Identifiable, Sendable {
    public let path: String
    public let size: String
    public let category: String
    public var id: String { path }
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

public struct CleanupPreview: Sendable {
    public let items: [CleanupItem]
    public let identities: [String: String]
    public let rawText: String
    public let createdAt: Date
    public var estimatedBytes: Int64 { items.reduce(0) { $0 + (DisplayFormat.parseBytes($1.size) ?? 0) } }
    public var categories: [String] { Array(Set(items.map(\.category))).sorted() }
    public var isFresh: Bool { Date().timeIntervalSince(createdAt) < 600 }

    public init(text: String, createdAt: Date = Date(), identities: [String: String] = [:]) {
        self.rawText = text
        self.createdAt = createdAt
        var section = "其他项目"
        var entries: [CleanupItem] = []
        var seen = Set<String>()
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("=== "), line.hasSuffix(" ===") {
                section = String(line.dropFirst(4).dropLast(4))
            } else if line.hasPrefix("/"), let delimiter = line.range(of: "  # ", options: .backwards) {
                let path = String(line[..<delimiter.lowerBound])
                let size = String(line[delimiter.upperBound...])
                if seen.insert(path).inserted {
                    entries.append(CleanupItem(path: path, size: size, category: section))
                }
            }
        }
        self.items = entries
        self.identities = identities.filter { seen.contains($0.key) }
    }
}

public struct OperationRecord: Codable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let title: String
    public let outcome: String
    public let details: String
    public init(title: String, outcome: String, details: String) {
        id = UUID(); date = Date(); self.title = title; self.outcome = outcome; self.details = details
    }
}

public enum DisplayFormat {
    public static func memory(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter.string(fromByteCount: max(0, bytes))
    }
    public static func bytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.includesActualByteCount = false
        return formatter.string(fromByteCount: max(0, bytes))
    }
    public static func parseBytes(_ text: String) -> Int64? {
        guard let regex = try? NSRegularExpression(pattern: #"^\s*([0-9]+(?:\.[0-9]+)?)\s*(B|[KMGT]i?B)\b"#, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let nr = Range(match.range(at: 1), in: text), let ur = Range(match.range(at: 2), in: text),
              let number = Double(text[nr]) else { return nil }
        let unit = String(text[ur]).uppercased()
        let exp = ["B": 0, "KB": 1, "KIB": 1, "MB": 2, "MIB": 2, "GB": 3, "GIB": 3, "TB": 4, "TIB": 4][unit] ?? 0
        // Mole's human-readable sizes use binary units even when abbreviated KB/MB/GB.
        let value = number * pow(1024, Double(exp))
        guard value.isFinite, value >= 0, value < Double(Int64.max) else { return nil }
        return Int64(value)
    }
    public static func stripTerminalCodes(_ text: String) -> String {
        let ansi = #"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|\x1B\\))"#
        return text.replacingOccurrences(of: ansi, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "\n")
    }
}
