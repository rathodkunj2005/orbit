import Foundation
import Darwin

struct ScheduledFile: Codable, Identifiable {
    var id: String { path }
    let path: String
    let rootPath: String
    let bytes: Int64
    let modified: Date
    let inode: UInt64
    var node: DiskNode { DiskNode(url: URL(fileURLWithPath: path), name: URL(fileURLWithPath: path).lastPathComponent, bytes: bytes, modified: modified, isDirectory: false, children: []) }
    var root: DiskNode { DiskNode(url: URL(fileURLWithPath: rootPath), name: rootPath, bytes: 0, modified: .distantPast, isDirectory: true, children: []) }
    func validate() throws {
        guard URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path,
              CleanupPolicy.canQueue(node, root: root) else { throw ScheduleError.message("Protected or redirected path: \(path)") }
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.size] as? NSNumber)?.int64Value == bytes,
              attrs[.modificationDate] as? Date == modified,
              (attrs[.systemFileNumber] as? NSNumber)?.uint64Value == inode else {
            throw ScheduleError.message("Changed since scheduling: \(path)")
        }
    }
}

enum ScheduleError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

struct CleanupJob: Codable, Identifiable {
    let id: UUID
    let date: Date
    let files: [ScheduledFile]
    var result: String? = nil
    var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
}

enum ScheduleEngine {
    static var directory: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Orbit") }
    static var database: URL { directory.appendingPathComponent("schedules.json") }
    static func load(from url: URL = database) throws -> [CleanupJob] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([CleanupJob].self, from: Data(contentsOf: url))
    }
    static func save(_ jobs: [CleanupJob], to url: URL = database) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(jobs).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    static func snapshot(_ nodes: [DiskNode], root: DiskNode) throws -> [ScheduledFile] {
        var seen = Set<String>()
        return try nodes.flatMap(\.files).filter { seen.insert($0.id).inserted }.map { node in
            guard CleanupPolicy.canQueue(node, root: root) else { throw ScheduleError.message("Cannot schedule protected file: \(node.name)") }
            let attrs = try FileManager.default.attributesOfItem(atPath: node.id)
            let file = ScheduledFile(path: node.id, rootPath: root.id, bytes: node.bytes, modified: node.modified, inode: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
            try file.validate()
            return file
        }
    }
    static func agentURL(_ id: UUID) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/dev.kunj.orbit.\(id.uuidString).plist")
    }
    static func install(_ job: CleanupJob) throws {
        guard Bundle.main.bundleURL.pathExtension == "app", let executable = Bundle.main.executablePath else {
            throw ScheduleError.message("Scheduling requires the packaged Orbit.app. Open it and try again.")
        }
        let date = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: job.date)
        let calendar = ["Month": date.month!, "Day": date.day!, "Hour": date.hour!, "Minute": date.minute!]
        let label = "dev.kunj.orbit.\(job.id.uuidString)"
        let plist: [String: Any] = ["Label": label, "ProgramArguments": [executable, "--run-schedules"], "StartCalendarInterval": calendar, "ProcessType": "Background"]
        let url = agentURL(job.id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url, options: .atomic)
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootstrap", "gui/\(getuid())", url.path]
        try process.run(); process.waitUntilExit()
        if process.terminationStatus != 0 {
            try? FileManager.default.removeItem(at: url)
            throw ScheduleError.message("macOS could not register this schedule. Check Login Items & Extensions permissions.")
        }
    }
    static func uninstall(_ id: UUID) {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(getuid())/dev.kunj.orbit.\(id.uuidString)"]
        try? process.run(); process.waitUntilExit()
        try? FileManager.default.removeItem(at: agentURL(id))
    }
    static func withLock<T>(at databaseURL: URL = database, _ action: () throws -> T) throws -> T {
        let lockURL = databaseURL.deletingLastPathComponent().appendingPathComponent("scheduler.lock")
        try FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw ScheduleError.message("Cannot lock schedule store") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw ScheduleError.message("A cleanup is in progress. Try again when it finishes.") }
        defer { flock(descriptor, LOCK_UN) }
        return try action()
    }
    static func runDue(databaseURL: URL = database, trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }, removeAgents: Bool = true) throws {
        try withLock(at: databaseURL) {
        var jobs = try load(from: databaseURL)
        for index in jobs.indices where jobs[index].date <= Date() && jobs[index].result == nil {
            var moved = 0
            var failures: [String] = []
            for file in jobs[index].files {
                do { try file.validate(); try trash(file.node.url); moved += 1 }
                catch { failures.append(error.localizedDescription) }
            }
            jobs[index].result = "Moved \(moved) of \(jobs[index].files.count) files to Trash." + (failures.isEmpty ? "" : " Skipped: " + failures.joined(separator: "; "))
            try save(jobs, to: databaseURL)
            // A completed record prevents a second run even if macOS invokes this agent again.
            if removeAgents { try? FileManager.default.removeItem(at: agentURL(jobs[index].id)) }
        }
        }
    }
}
