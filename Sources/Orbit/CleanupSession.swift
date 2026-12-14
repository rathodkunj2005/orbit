import Foundation

struct CleanupSession: Codable {
    var queue: [DiskNode]
    var scopes: [String: String]
    var advisorSelection: [DiskNode]
    var selected: Set<String>

    static func location(database: URL) -> URL { database.deletingPathExtension().appendingPathExtension("selection.json") }
    static func load(from url: URL) throws -> Self? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

struct VolumeUsage: Sendable {
    let capacity: Int64
    let free: Int64
    var used: Int64 { max(0, capacity - free) }
    static func read(at url: URL) -> Self? {
        guard let values = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
              let total = values[.systemSize] as? NSNumber, let free = values[.systemFreeSize] as? NSNumber else { return nil }
        return Self(capacity: total.int64Value, free: free.int64Value)
    }
}
