import Foundation

struct DiskNode: Identifiable, Sendable, Equatable, Codable {
    var id: String { url.path }
    let url: URL
    let name: String
    let bytes: Int64
    let modified: Date
    let isDirectory: Bool
    let children: [DiskNode]
    var project: String? = nil
    var countedFiles: Int? = nil
    var fileCount: Int { countedFiles ?? (isDirectory ? children.reduce(0) { $0 + $1.fileCount } : 1) }
    var files: [DiskNode] { isDirectory ? children.flatMap(\.files) : [self] }
    var sortedChildren: [DiskNode] { children.sorted { $0.bytes > $1.bytes } }
}

struct ScanResult: Sendable {
    let root: DiskNode
    let skipped: Int
    let elapsed: TimeInterval
    let issues: [ScanIssue]
    let excluded: Int
}

struct ScanIssue: Identifiable, Sendable {
    var id: String { path }
    let path: String
    let reason: String
}

struct ScanProgress: Sendable {
    let items: Int
    let bytes: Int64
    let path: String
    let skipped: Int
    let issues: [ScanIssue]
    let tree: DiskNode?
}

extension DiskNode {
    static func unscanned(_ url: URL) -> DiskNode {
        let values = try? url.resourceValues(forKeys: [.volumeNameKey])
        let name = url.path == "/" ? (values?.volumeName ?? "Startup Disk") : url.lastPathComponent
        return DiskNode(url: url, name: name, bytes: 0, modified: .distantPast, isDirectory: true, children: [], countedFiles: 0)
    }
}

enum DiskScanner {
    // These paths duplicate the startup filesystem through firmlinks, mount remote
    // volumes, or expose devices. Explicit folder scans can still target a volume.
    static let mirrorRoots = ["/.nofollow", "/.resolve", "/.vol", "/.file"]
    static func excludesFromStartupScan(_ url: URL, root: URL) -> Bool {
        root.path == "/" && (["/System/Volumes", "/Volumes", "/dev", "/Network", "/net"] + mirrorRoots).contains(where: { url.path == $0 || url.path.hasPrefix($0 + "/") })
    }
    static func scan(_ root: URL, progressInterval: TimeInterval = 0.4, progress: @Sendable (ScanProgress) -> Void = { _ in }) throws -> ScanResult {
        try Task.checkCancellation()
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Orbit-scan-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temporary) }
        return try CatalogScanner.scan(root, database: temporary.appendingPathComponent("scan.sqlite"), resume: false, progressInterval: progressInterval, progress: progress)
    }
}

enum CleanupPolicy {
    static func protectionReason(_ node: DiskNode, root: DiskNode) -> String? {
        let path = node.url.standardizedFileURL.path
        let base = root.url.standardizedFileURL.path
        let protected = ["/System", "/Library", "/usr", "/bin", "/sbin", "/private", "/Applications", "/dev", "/etc", "/var", "/Volumes", "/Network", "/net"] + DiskScanner.mirrorRoots
        if protected.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return "Protected · macOS, applications or filesystem alias" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let parts = node.url.standardizedFileURL.pathComponents
        if parts.count >= 3, parts[1] == "Users" {
            if parts.count == 3 { return "Protected · user home folder" }
            if ["Library", ".ssh", ".gnupg", ".Trash"].contains(parts[3]) { return "Protected · settings, credentials or app data" }
        }
        if path == base || path == "/" || path == "/Users" || path == home || home.hasPrefix(path + "/") { return "Protected · root or home folder" }
        for folder in ["Library", ".ssh", ".gnupg", ".Trash"] {
            let prefix = home + "/" + folder
            if path == prefix || path.hasPrefix(prefix + "/") { return "Protected · settings, credentials or app data" }
        }
        if !path.hasPrefix(base == "/" ? "/" : base + "/") { return "Protected · outside this scan" }
        return nil
    }
    static func canQueue(_ node: DiskNode, root: DiskNode) -> Bool { protectionReason(node, root: root) == nil }
    static func adding(_ node: DiskNode, to queue: [DiskNode]) -> [DiskNode] {
        if queue.contains(where: { node.id == $0.id || node.id.hasPrefix($0.id + "/") }) { return queue }
        return queue.filter { !$0.id.hasPrefix(node.id + "/") } + [node]
    }
}

func sizeString(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
