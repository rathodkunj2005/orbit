import Foundation
import SQLite3
import CryptoKit

struct CatalogState: Codable {
    var rootPath: String
    var items = 1
    var skipped = 0
    var excluded = 0
    var complete = false
    var updated = Date()
}

final class DiskCatalog: @unchecked Sendable {
    let url: URL
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var statements: [String: OpaquePointer] = [:]
    static func location(for root: URL, directory: URL? = nil) -> URL {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Orbit/Scans")
        let key = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return base.appendingPathComponent(key + ".sqlite")
    }
    init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open catalog"
            if let db { sqlite3_close(db) }; db = nil
            throw ScheduleError.message(message)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        sqlite3_busy_timeout(db, 5000)
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=NORMAL")
        try execute("PRAGMA cache_size=-8192")
        try execute("CREATE TABLE IF NOT EXISTS nodes(path TEXT PRIMARY KEY, parent TEXT, name TEXT, bytes INTEGER, modified TEXT, isdir INTEGER, files INTEGER, kind TEXT)")
        try execute("CREATE INDEX IF NOT EXISTS children_size ON nodes(parent, bytes DESC)")
        try execute("CREATE INDEX IF NOT EXISTS file_sizes ON nodes(isdir, bytes DESC)")
        try execute("CREATE TABLE IF NOT EXISTS pending(path TEXT PRIMARY KEY, depth INTEGER, priority INTEGER)")
        try execute("CREATE INDEX IF NOT EXISTS pending_order ON pending(priority,depth DESC,path)")
        try execute("CREATE TABLE IF NOT EXISTS projects(path TEXT PRIMARY KEY)")
        try execute("CREATE TABLE IF NOT EXISTS metadata(key TEXT PRIMARY KEY, value TEXT)")
        try execute("CREATE TABLE IF NOT EXISTS issues(path TEXT PRIMARY KEY, reason TEXT)")
    }
    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        if let db { sqlite3_close(db) }
    }
    private func statement<T>(_ sql: String, _ args: [String], body: (OpaquePointer) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        let stmt: OpaquePointer
        if let cached = statements[sql] { stmt = cached }
        else {
            var value: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &value, nil) == SQLITE_OK, let value else { throw failure() }
            stmt = value; statements[sql] = stmt
        }
        sqlite3_reset(stmt); sqlite3_clear_bindings(stmt)
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
        for (index, value) in args.enumerated() {
            sqlite3_bind_text(stmt, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        return try body(stmt)
    }
    private func failure() -> Error { ScheduleError.message("Scan catalog: " + String(cString: sqlite3_errmsg(db))) }
    func execute(_ sql: String, _ args: [String] = []) throws {
        try statement(sql, args) { stmt in
            let status = sqlite3_step(stmt)
            guard status == SQLITE_DONE || status == SQLITE_ROW else { throw failure() }
        }
    }
    private func strings(_ sql: String, _ args: [String] = []) throws -> [[String]] {
        try statement(sql, args) { stmt in
            var result: [[String]] = []
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { return result }
                guard status == SQLITE_ROW else { throw failure() }
                result.append((0..<sqlite3_column_count(stmt)).map { index in
                    sqlite3_column_text(stmt, index).map { String(cString: $0) } ?? ""
                })
            }
        }
    }
    func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do { let value = try body(); try execute("COMMIT"); return value }
        catch { try? execute("ROLLBACK"); throw error }
    }
    func state() throws -> CatalogState? {
        guard let text = try strings("SELECT value FROM metadata WHERE key='state'").first?.first else { return nil }
        return try JSONDecoder().decode(CatalogState.self, from: Data(text.utf8))
    }
    func save(_ state: CatalogState) throws {
        let data = try JSONEncoder().encode(state)
        try execute("INSERT OR REPLACE INTO metadata VALUES('state', ?)", [String(decoding: data, as: UTF8.self)])
    }
    func reset(root: URL) throws {
        try transaction {
            for table in ["nodes", "pending", "projects", "issues", "metadata"] { try execute("DELETE FROM \(table)") }
            var node = DiskNode.unscanned(root)
            node = DiskNode(url: root, name: node.name, bytes: 0, modified: (try? root.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast, isDirectory: true, children: [], countedFiles: 0)
            try insert(node)
            try execute("INSERT INTO pending VALUES(?,0,0)", [root.path])
            try save(CatalogState(rootPath: root.path))
        }
    }
    func insert(_ node: DiskNode) throws {
        try execute("INSERT OR REPLACE INTO nodes VALUES(?,?,?,?,?,?,?,?)", [node.id, node.url.deletingLastPathComponent().path, node.name, String(node.bytes), String(node.modified.timeIntervalSinceReferenceDate), node.isDirectory ? "1" : "0", String(node.fileCount), node.kind])
    }
    func addTotals(bytes: Int64, files: Int, from path: String, rootPath: String) throws {
        var ancestor = URL(fileURLWithPath: path)
        while true {
            try execute("UPDATE nodes SET bytes=bytes+?, files=files+? WHERE path=?", [String(bytes), String(files), ancestor.path])
            if ancestor.path == rootPath || ancestor.path == "/" { break }
            ancestor.deleteLastPathComponent()
        }
    }
    private func decode(_ row: [String]) -> DiskNode {
        DiskNode(url: URL(fileURLWithPath: row[0]), name: row[1], bytes: Int64(row[2]) ?? 0, modified: Date(timeIntervalSinceReferenceDate: Double(row[3]) ?? 0), isDirectory: row[4] == "1", children: [], countedFiles: Int(row[5]) ?? 0)
    }
    private func withProject(_ node: DiskNode) throws -> DiskNode {
        var result = node
        var ancestor = node.isDirectory ? node.url : node.url.deletingLastPathComponent()
        while true {
            if try !strings("SELECT path FROM projects WHERE path=?", [ancestor.path]).isEmpty { result.project = ancestor.path; break }
            if ancestor.path == "/" { break }
            ancestor.deleteLastPathComponent()
        }
        return result
    }
    func node(at path: String) throws -> DiskNode? {
        guard let row = try strings("SELECT path,name,bytes,modified,isdir,files FROM nodes WHERE path=?", [path]).first else { return nil }
        return try withProject(decode(row))
    }
    func children(of path: String, limit: Int = 300) throws -> [DiskNode] {
        try strings("SELECT path,name,bytes,modified,isdir,files FROM nodes WHERE parent=? AND path!=? ORDER BY bytes DESC,path LIMIT ?", [path, path, String(limit)]).map { try withProject(decode($0)) }
    }
    func tree(at path: String, budget: Int = 800, depth: Int = 3) throws -> DiskNode? {
        var remaining = max(0, budget - 1)
        func build(_ original: DiskNode, level: Int) throws -> DiskNode {
            guard original.isDirectory, level > 0, remaining > 0 else { return original }
            let rows = try children(of: original.id, limit: min(300, remaining))
            remaining -= rows.count
            var children: [DiskNode] = []
            for row in rows { children.append(try build(row, level: level - 1)) }
            return DiskNode(url: original.url, name: original.name, bytes: original.bytes, modified: original.modified, isDirectory: true, children: children, project: original.project, countedFiles: original.fileCount)
        }
        guard let root = try node(at: path) else { return nil }
        return try build(root, level: depth)
    }
    private func fileQuery(path: String, filter: String, search: String) -> (String, [String]) {
        let prefix = path == "/" ? "/" : path + "/"
        var sql = "SELECT path,name,bytes,modified,isdir,files FROM nodes WHERE isdir=0 AND path>=? AND path<?"
        var args = [prefix, prefix + "\u{10ffff}"]
        if !search.isEmpty { sql += " AND instr(lower(name),lower(?))>0"; args.append(search) }
        if filter == "Large files" { sql += " AND bytes>=100000000" }
        if filter == "Older than 90 days" { sql += " AND CAST(modified AS REAL)<?"; args.append(String(Date().addingTimeInterval(-90 * 86400).timeIntervalSinceReferenceDate)) }
        if filter == "Cleanup candidates" {
            sql += " AND (instr(path,'/node_modules/')>0 OR instr(path,'/__pycache__/')>0 OR instr(path,'/.pytest_cache/')>0 OR instr(path,'/.build/')>0 OR instr(path,'/.next/')>0 OR name LIKE '%.pyc' OR kind='Installers')"
        }
        return (sql + " ORDER BY bytes DESC,path", args)
    }
    func files(under path: String, filter: String = "All items", search: String = "", limit: Int = 300) throws -> [DiskNode] {
        let (sql, args) = fileQuery(path: path, filter: filter, search: search)
        let nodes = try strings(sql + " LIMIT ?", args + [String(filter == "Cleanup candidates" ? max(limit, 1000) : limit)]).map { try withProject(decode($0)) }
        return Array(nodes.filter { filter != "Cleanup candidates" || $0.cleanupHint != nil }.prefix(limit))
    }
    func cleanupTargets(under path: String, limit: Int = 50) throws -> [DiskNode] {
        let prefix = path == "/" ? "/" : path + "/"
        let rows = try strings("SELECT path,name,bytes,modified,isdir,files FROM nodes WHERE isdir=1 AND path>=? AND path<? AND name IN ('node_modules','.build','.next','__pycache__','.pytest_cache') ORDER BY bytes DESC,path LIMIT 200", [prefix, prefix + "\u{10ffff}"])
        var result: [DiskNode] = []
        for row in rows {
            let node = try withProject(decode(row))
            if node.cleanupHint != nil, !result.contains(where: { node.id.hasPrefix($0.id + "/") }) { result.append(node) }
            if result.count >= limit { break }
        }
        let loose = try files(under: path, filter: "Cleanup candidates", limit: limit).filter { file in
            !result.contains { file.id.hasPrefix($0.id + "/") }
        }
        return Array((result + loose).prefix(limit))
    }
    func exportCSV(under path: String, to url: URL) throws {
        let (sql, args) = fileQuery(path: path, filter: "All items", search: "")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url); defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("Path,Logical bytes,Modified\n".utf8))
        try statement(sql, args) { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw failure() }
                let path = String(cString: sqlite3_column_text(stmt, 0)).replacingOccurrences(of: "\"", with: "\"\"")
                let bytes = sqlite3_column_int64(stmt, 2)
                let date = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 3)).ISO8601Format()
                try handle.write(contentsOf: Data("\"\(path)\",\(bytes),\(date)\n".utf8))
            }
        }
    }
    func remove(_ path: String, rootPath: String) throws {
        guard path != rootPath, let node = try node(at: path) else { return }
        let prefix = path + "/"
        try transaction {
            try execute("DELETE FROM nodes WHERE path=? OR (path>=? AND path<?)", [path, prefix, prefix + "\u{10ffff}"])
            try execute("DELETE FROM pending WHERE path=? OR (path>=? AND path<?)", [path, prefix, prefix + "\u{10ffff}"])
            try addTotals(bytes: -node.bytes, files: -node.fileCount, from: URL(fileURLWithPath: path).deletingLastPathComponent().path, rootPath: rootPath)
            if var state = try state() { state.updated = Date(); try save(state) }
        }
    }
    func invalidateFolder(_ path: String, rootPath: String) throws {
        if path == rootPath { try reset(root: URL(fileURLWithPath: rootPath)); return }
        guard let node = try node(at: path), node.isDirectory else { throw ScheduleError.message("Folder is no longer in the saved scan") }
        let prefix = path + "/"
        try transaction {
            try execute("DELETE FROM nodes WHERE path=? OR (path>=? AND path<?)", [path, prefix, prefix + "\u{10ffff}"])
            try execute("DELETE FROM pending WHERE path=? OR (path>=? AND path<?)", [path, prefix, prefix + "\u{10ffff}"])
            try addTotals(bytes: -node.bytes, files: -node.fileCount, from: node.url.deletingLastPathComponent().path, rootPath: rootPath)
            let modified = try node.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? node.modified
            try insert(DiskNode(url: node.url, name: node.name, bytes: 0, modified: modified, isDirectory: true, children: [], countedFiles: 0))
            try execute("INSERT OR REPLACE INTO pending VALUES(?,?,0)", [path, String(node.url.pathComponents.count)])
            if var state = try state() { state.complete = false; state.updated = Date(); try save(state) }
        }
    }
    func issues() throws -> [ScanIssue] { try strings("SELECT path,reason FROM issues LIMIT 200").map { ScanIssue(path: $0[0], reason: $0[1]) } }
    /// Remove obsolete filesystem mirrors without discarding the canonical scan or resume queue.
    @discardableResult func repairStartupAliases() throws -> Int {
        guard var state = try state(), state.rootPath == "/" else { return 0 }
        guard try strings("SELECT value FROM metadata WHERE key='alias-policy'").first?.first != "2" else { return 0 }
        let removed = try transaction {
            var removed = 0
            for path in DiskScanner.mirrorRoots {
                let prefix = path + "/"
                let totals = try strings("SELECT bytes,files FROM nodes WHERE path=?", [path]).first
                for table in ["nodes", "pending", "projects", "issues"] {
                    try execute("DELETE FROM \(table) WHERE path>=? AND path<?", [prefix, prefix + "\u{10ffff}"])
                    if table == "nodes" { removed += Int(sqlite3_changes(db)) }
                    try execute("DELETE FROM \(table) WHERE path=?", [path])
                    if table == "nodes" { removed += Int(sqlite3_changes(db)) }
                }
                if let totals {
                    try addTotals(bytes: -(Int64(totals[0]) ?? 0), files: -(Int(totals[1]) ?? 0), from: "/", rootPath: "/")
                }
            }
            state.items = max(1, state.items - removed); state.excluded += removed; state.updated = Date()
            try save(state)
            try execute("INSERT OR REPLACE INTO metadata VALUES('alias-policy','2')")
            if removed > 0 { try execute("INSERT OR REPLACE INTO metadata VALUES('needs-compaction','1')") }
            return removed
        }
        return removed
    }
    func compactIfNeeded() throws {
        guard try strings("SELECT value FROM metadata WHERE key='needs-compaction'").first?.first == "1" else { return }
        try execute("PRAGMA wal_checkpoint(TRUNCATE)")
        try execute("VACUUM")
        try execute("DELETE FROM metadata WHERE key='needs-compaction'")
        try execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
    func nextDirectory() throws -> String? { try strings("SELECT path FROM pending ORDER BY priority,depth DESC,path LIMIT 1").first?.first }
}

enum CatalogScanner {
    static func scan(_ root: URL, database: URL, resume: Bool, progressInterval: TimeInterval = 2, progress: @Sendable (ScanProgress) -> Void = { _ in }) throws -> ScanResult {
        try Task.checkCancellation()
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw CocoaError(.fileReadNoSuchFile) }
        let catalog = try DiskCatalog(url: database)
        if !resume { try catalog.reset(root: root) }
        else if try catalog.state() == nil { try catalog.reset(root: root) }
        try catalog.repairStartupAliases()
        guard var state = try catalog.state() else { throw ScheduleError.message("Missing scan state") }
        let start = Date()
        var lastProgress = Date.distantPast
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        func publish(_ path: String, force: Bool = false) throws {
            guard force || Date().timeIntervalSince(lastProgress) >= progressInterval else { return }
            lastProgress = Date()
            let tree = try catalog.tree(at: root.path)
            progress(ScanProgress(items: state.items, bytes: tree?.bytes ?? 0, path: path, skipped: state.skipped, issues: try catalog.issues(), tree: tree))
        }
        while let path = try catalog.nextDirectory() {
            try Task.checkCancellation()
            try autoreleasepool {
                let directory = URL(fileURLWithPath: path)
                var local = state
                try catalog.transaction {
                    var error: Error?
                    let entries = fm.enumerator(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsSubdirectoryDescendants], errorHandler: { _, failure in error = failure; return false })
                    if entries == nil { error = CocoaError(.fileReadUnknown) }
                    var directBytes: Int64 = 0
                    var directFiles = 0
                    while true {
                        try Task.checkCancellation()
                        let hadEntry = try autoreleasepool { () throws -> Bool in
                            guard let entry = entries?.nextObject() as? URL else { return false }
                            let child = directory.appendingPathComponent(entry.lastPathComponent)
                            let ownCache = child.path == database.deletingLastPathComponent().path || [database.path, database.path + "-wal", database.path + "-shm"].contains(child.path)
                            if DiskScanner.excludesFromStartupScan(child, root: root) || ownCache { local.excluded += 1; entries?.skipDescendants(); return true }
                            let values: URLResourceValues
                            do { values = try child.resourceValues(forKeys: keys) }
                            catch {
                                local.skipped += 1
                                if local.skipped <= 200 { try catalog.execute("INSERT OR REPLACE INTO issues VALUES(?,?)", [child.path, error.localizedDescription]) }
                                return true
                            }
                                if values.isSymbolicLink == true { local.excluded += 1; return true }
                                let isDirectory = values.isDirectory == true
                                guard isDirectory || values.isRegularFile == true else { local.excluded += 1; return true }
                                let node = DiskNode(url: URL(fileURLWithPath: child.path), name: child.lastPathComponent, bytes: isDirectory ? 0 : Int64(values.fileSize ?? 0), modified: values.contentModificationDate ?? .distantPast, isDirectory: isDirectory, children: [], countedFiles: isDirectory ? 0 : 1)
                                try catalog.insert(node); local.items += 1
                                if isDirectory {
                                    let home = fm.homeDirectoryForCurrentUser.path
                                    let priority = child.path == "/Users" || child.path == home || child.path.hasPrefix(home + "/") ? 0 : 1
                                    try catalog.execute("INSERT OR IGNORE INTO pending VALUES(?,?,?)", [child.path, String(child.pathComponents.count), String(priority)])
                                } else { directBytes += node.bytes; directFiles += 1 }
                                let markers: Set<String> = [".git", "package.json", "Package.swift", "pyproject.toml", "Cargo.toml", "pom.xml", "build.gradle", "go.mod"]
                                let generated: Set<String> = ["node_modules", ".build", ".next", ".git", ".venv"]
                                let relative = directory.pathComponents.dropFirst(root.pathComponents.count)
                                if generated.isDisjoint(with: relative), markers.contains(node.name) || child.pathExtension == "xcodeproj" {
                                    try catalog.execute("INSERT OR IGNORE INTO projects VALUES(?)", [path])
                                }
                            return true
                        }
                        if !hadEntry { break }
                    }
                    if let error {
                        local.skipped += 1
                        if local.skipped <= 200 { try catalog.execute("INSERT OR REPLACE INTO issues VALUES(?,?)", [path, error.localizedDescription]) }
                    }
                    try catalog.addTotals(bytes: directBytes, files: directFiles, from: path, rootPath: root.path)
                    try catalog.execute("DELETE FROM pending WHERE path=?", [path])
                    local.updated = Date(); try catalog.save(local)
                }
                state = local
                try publish(path)
            }
        }
        state.complete = true; state.updated = Date(); try catalog.save(state)
        try publish(root.path, force: true)
        let tree = try catalog.tree(at: root.path) ?? .unscanned(root)
        return ScanResult(root: tree, skipped: state.skipped, elapsed: Date().timeIntervalSince(start), issues: try catalog.issues(), excluded: state.excluded)
    }
}
