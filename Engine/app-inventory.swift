import Foundation
import Darwin

// Read-only transport. Deletion and its final policy checks stay in Mole's
// original shell engine. Neither mode runs commands or requests privileges.
struct ListPolicy: Decodable {
    let allowed: String
    let protected: String
}

struct AppRow: Encodable {
    let name: String
    let bundleId: String
    let source = ""
    let uninstallName: String
    let path: String
    let size = "—"
}

let fm = FileManager.default

func physicalPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
}

func fileIdentity(_ path: String) -> String? {
    var value = Darwin.stat()
    guard lstat(path, &value) == 0, value.st_mode & S_IFMT == S_IFREG,
          value.st_size >= 0, value.st_size <= 8 * 1024 * 1024 else { return nil }
    let modified = "\(value.st_mtimespec.tv_sec)." + String(format: "%09ld", value.st_mtimespec.tv_nsec)
    let changed = "\(value.st_ctimespec.tv_sec)." + String(format: "%09ld", value.st_ctimespec.tv_nsec)
    return "\(value.st_dev):\(value.st_ino):\(modified):\(changed):\(value.st_size)"
}

func plist(_ path: String) -> [String: Any]? {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count <= 8 * 1024 * 1024 else { return nil }
    return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
}

func infoPath(_ app: URL) -> String? {
    let normal = app.appendingPathComponent("Contents/Info.plist").path
    if fm.fileExists(atPath: normal) { return normal }
    let wrapper = app.appendingPathComponent("Wrapper")
    let candidates = ((try? fm.contentsOfDirectory(at: wrapper, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension.lowercased() == "app" }
        .map { wrapper.appendingPathComponent($0.lastPathComponent).appendingPathComponent("Info.plist").path }
        .filter { fm.fileExists(atPath: $0) }
    // Leave ambiguous wrappers to the original reader and its own ordering.
    return candidates.count == 1 ? candidates[0] : nil
}

func metadata(cache: URL? = nil) throws {
    let data = try FileHandle.standardInput.readToEnd() ?? Data()
    guard data.count <= 8 * 1024 * 1024, data.isEmpty || data.last == 0 else { exit(64) }
    var output = Data()
    for bytes in data.split(separator: 0, omittingEmptySubsequences: false).dropLast() {
        guard let path = String(data: bytes, encoding: .utf8), path.hasPrefix("/"), !path.isEmpty else { exit(64) }
        let app = URL(fileURLWithPath: path)
        guard app.pathExtension.lowercased() == "app", let info = infoPath(app),
              let before = fileIdentity(info), let values = plist(info),
              before == fileIdentity(info) else { continue }
        let identifier = (values["CFBundleIdentifier"] as? String) ?? ""
        // Shell's line-based app index cannot represent these values either.
        guard !identifier.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" || $0 == "|" }) else { continue }
        let fields = [before, identifier.isEmpty ? "1" : "0", identifier]
        if let cache {
            var row = Data()
            // Match LC_ALL=C tr exactly: only ASCII A-Z are folded.
            let lower = String(decoding: identifier.utf8.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }, as: UTF8.self)
            for field in fields + [lower] { row.append(contentsOf: field.utf8); row.append(0) }
            let key = before.split(separator: ":").prefix(2).joined(separator: "_")
            try row.write(to: cache.appendingPathComponent(key), options: .atomic)
        } else {
            for field in [info] + fields {
                output.append(contentsOf: field.utf8); output.append(0)
            }
        }
    }
    try FileHandle.standardOutput.write(contentsOf: output)
}

func defaultRoots() -> [URL] {
    let home = fm.homeDirectoryForCurrentUser
    var roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications"),
                 URL(fileURLWithPath: "/Library/Input Methods"), home.appendingPathComponent("Library/Input Methods")]
    for volume in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes"), includingPropertiesForKeys: nil)) ?? [] {
        let applications = volume.appendingPathComponent("Applications")
        if fm.fileExists(atPath: applications.path) {
            let physical = applications.resolvingSymlinksInPath().standardizedFileURL
            if !roots.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL == physical }) { roots.append(applications) }
        }
    }
    return roots
}

func list(policyURL: URL, roots: [String], includeReceipts: Bool) throws {
    let policy = try JSONDecoder().decode(ListPolicy.self, from: Data(contentsOf: policyURL))
    let allowed = try NSRegularExpression(pattern: policy.allowed)
    let protected = try NSRegularExpression(pattern: policy.protected)
    func matches(_ regex: NSRegularExpression, _ value: String) -> Bool {
        regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }
    var candidates = [(url: URL, path: String)]()
    for spelling in roots {
        let root = URL(fileURLWithPath: spelling)
        let physicalRoot = physicalPath(spelling)
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                             options: [.skipsPackageDescendants, .skipsHiddenFiles]) else { continue }
        while let url = enumerator.nextObject() as? URL {
            if enumerator.level > 3 { enumerator.skipDescendants(); continue }
            if url.pathExtension.lowercased() == "app" {
                enumerator.skipDescendants()
                // Foundation may canonicalize /var to /private/var while
                // enumerating. The shell inventory and selected-path check
                // use the caller's literal root, so preserve that spelling.
                if url.path.hasPrefix(physicalRoot + "/") {
                    candidates.append((url, spelling + url.path.dropFirst(physicalRoot.count)))
                } else { candidates.append((url, url.path)) }
            } else if enumerator.level == 3 { enumerator.skipDescendants() }
        }
    }
    // This cache only discovers additional rows for display. Its absence or
    // staleness never authorizes deleting anything; the original scan follows.
    if includeReceipts {
        let cache = fm.homeDirectoryForCurrentUser.appendingPathComponent(".cache/mole/pkg_receipt_apps_v1")
        if let text = try? String(contentsOf: cache), text.utf8.count <= 1024 * 1024 {
            candidates += text.split(separator: "\n").dropFirst().filter { $0.hasPrefix("/") }.map { (URL(fileURLWithPath: String($0)), String($0)) }
        }
    }
    let homeApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
    func rank(_ path: String) -> Int {
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        if parent == "/Applications" { return 1 }
        if parent == homeApps { return 2 }
        return path.hasPrefix("/Volumes/") ? 4 : 3
    }
    var seen = Set<String>()
    var rows = [String: AppRow]()
    for candidate in candidates {
        let url = candidate.url, path = candidate.path
        guard seen.insert(path).inserted,
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { continue }
        let parent = url.deletingLastPathComponent().path
        guard !parent.lowercased().contains(".app/"), !parent.lowercased().hasSuffix(".app") else { continue }
        let info = plist(url.appendingPathComponent("Contents/Info.plist").path) ?? [:]
        let identifier = (info["CFBundleIdentifier"] as? String) ?? "unknown"
        if !matches(allowed, identifier) && matches(protected, identifier) { continue }
        let background = (info["LSBackgroundOnly"] as? NSNumber)?.boolValue == true ||
            ["true", "yes", "1"].contains((info["LSBackgroundOnly"] as? String)?.lowercased() ?? "")
        if background && !roots.contains(where: { URL(fileURLWithPath: $0).resolvingSymlinksInPath() == url.deletingLastPathComponent().resolvingSymlinksInPath() }) { continue }
        let bundle = Bundle(url: url)
        let localized = bundle?.localizedInfoDictionary ?? [:]
        let name = [localized["CFBundleDisplayName"], localized["CFBundleName"], info["CFBundleDisplayName"], info["CFBundleName"]]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? url.deletingPathExtension().lastPathComponent
        let key = identifier == "unknown" ? path : identifier + "|" + url.lastPathComponent
        if let prior = rows[key], rank(prior.path) <= rank(path) { continue }
        rows[key] = AppRow(name: name, bundleId: identifier, uninstallName: name, path: path)
    }
    let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase
    try FileHandle.standardOutput.write(contentsOf: encoder.encode(rows.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }))
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--metadata"] { try metadata() }
    else if args.count == 2, args[0] == "--metadata-cache" {
        var directory = Darwin.stat()
        guard lstat(args[1], &directory) == 0, directory.st_mode & S_IFMT == S_IFDIR,
              directory.st_uid == getuid(), directory.st_mode & 0o777 == 0o700 else { exit(64) }
        try metadata(cache: URL(fileURLWithPath: args[1]))
    }
    else if args.count >= 2, args[0] == "--list" {
        let custom = Array(args.dropFirst(2))
        guard custom.allSatisfy({ $0.hasPrefix("/") }) else { exit(64) }
        try list(policyURL: URL(fileURLWithPath: args[1]), roots: custom.isEmpty ? defaultRoots().map(\.path) : custom, includeReceipts: custom.isEmpty)
    } else { exit(64) }
} catch {
    try? FileHandle.standardError.write(contentsOf: Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
