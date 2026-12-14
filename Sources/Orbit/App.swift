import SwiftUI
import AppKit

@MainActor
final class OrbitStore: ObservableObject {
    @Published var root: DiskNode
    @Published var trail: [DiskNode] = []
    @Published var selection: DiskNode?
    @Published var queue: [DiskNode] = []
    @Published var hasResults = false
    @Published var scanning = false
    @Published var scannedCount = 0
    @Published var status = "Preparing to scan your Mac…"
    @Published var scanBytes: Int64 = 0
    @Published var scanPath = ""
    @Published var inaccessibleCount = 0
    @Published var accessIssues: [ScanIssue] = []
    @Published var showAccessDetails = false
    private let startupURL: URL
    private let catalogDirectory: URL?
    private(set) var catalog: DiskCatalog?
    @Published var snapshotDate: Date?
    @Published var restoredSnapshot = false
    private var startedAutomatically = false
    @Published var error: String?
    @Published var search = ""
    @Published var filter = "All items"
    @Published var review = false
    @Published var grouping = "Items"
    @Published var selected = Set<String>()
    @Published var jobs: [CleanupJob] = []
    @Published var showSchedules = false
    @Published var showAdvisor = false
    @Published var reviewAfterAdvisor = false
    @Published var advisorSelection: [DiskNode] = []
    @Published var duplicateIDs = Set<String>()
    @Published var duplicateMatchNames: [String: String] = [:]
    @Published var checkingDuplicates = false
    private var duplicateTask: Task<Void, Never>?
    private var cachedPath = ""
    private var cachedFiles: [DiskNode] = []
    private var task: Task<Void, Never>?
    private var scanID = UUID()
    init(startupURL: URL = URL(fileURLWithPath: "/"), catalogDirectory: URL? = nil) {
        self.startupURL = startupURL
        self.catalogDirectory = catalogDirectory
        root = .unscanned(startupURL)
    }
    func startAutomaticScan() {
        guard !startedAutomatically else { return }
        startedAutomatically = true
        let database = DiskCatalog.location(for: startupURL, directory: catalogDirectory)
        do {
            if FileManager.default.fileExists(atPath: database.path) {
                let saved = try DiskCatalog(url: database)
                if let state = try saved.state(), state.rootPath == startupURL.path,
                   let tree = try saved.tree(at: state.rootPath) {
                    catalog = saved; root = tree; hasResults = true
                    restoredSnapshot = true; snapshotDate = state.updated
                    inaccessibleCount = state.skipped; accessIssues = try saved.issues()
                    scannedCount = state.items; scanBytes = tree.bytes
                    if state.complete {
                        status = "Saved scan · \(state.updated.formatted()) · \(tree.fileCount.formatted()) files · Rescan to refresh"
                        return
                    }
                    scan(startupURL, resume: true)
                    return
                }
            }
        } catch { self.error = "Cannot restore the saved scan: \(error.localizedDescription)" }
        scan(startupURL)
    }
    var current: DiskNode { trail.last ?? root }
    var queueBytes: Int64 { queue.reduce(0) { $0 + $1.bytes } }
    var currentFiles: [DiskNode] {
        if let catalog { return (try? catalog.files(under: current.id, limit: 10_000)) ?? [] }
        if cachedPath != current.id { cachedFiles = current.files; cachedPath = current.id }
        return cachedFiles
    }
    var items: [DiskNode] {
        if filter == "AI selection" { return advisorSelection.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) } }
        if let catalog {
            do {
                if filter == "Duplicates" { return try catalog.files(under: current.id, limit: 10_000).filter { duplicateIDs.contains($0.id) } }
                if filter == "All items", search.isEmpty, grouping == "Items" { return try catalog.children(of: current.id) }
                return try catalog.files(under: current.id, filter: filter, search: search)
            } catch { return [] }
        }
        let source = filter == "All items" && search.isEmpty && grouping == "Items" ? current.children : currentFiles
        return source.filter { node in
            (search.isEmpty || node.name.localizedCaseInsensitiveContains(search)) &&
            (filter != "Large files" || node.bytes >= 100_000_000) &&
            (filter != "Older than 90 days" || node.modified < Date().addingTimeInterval(-90 * 86400))
            && (filter != "Cleanup candidates" || node.cleanupHint != nil)
            && (filter != "Duplicates" || duplicateIDs.contains(node.id))
        }.sorted { $0.bytes > $1.bytes }
    }
    var groups: [ItemGroup] {
        let visible = Array(items.prefix(300))
        if filter == "Duplicates" {
            return Dictionary(grouping: visible, by: { duplicateMatchNames[$0.id] ?? "Matching contents" }).map { ItemGroup(name: $0.key, items: $0.value) }.sorted { $0.bytes > $1.bytes }
        }
        if grouping == "Items" { return [ItemGroup(name: "", items: visible)] }
        let grouped = Dictionary(grouping: visible) { node in grouping == "Kind" ? node.kind : (node.project ?? "Outside a detected project") }
        return grouped.map { ItemGroup(name: $0.key, items: $0.value) }.sorted { $0.bytes > $1.bytes }
    }
    func queueSelected() {
        for node in items where selected.contains(node.id) { add(node) }
        selected = []
    }
    func advisorNodes(scope: String) -> [DiskNode] {
        let chosen = items.filter { selected.contains($0.id) }
        if !chosen.isEmpty { return Array(chosen.prefix(50)) }
        guard let catalog else { return Array(currentFiles.sorted { $0.bytes > $1.bytes }.prefix(50)) }
        do {
            if scope == "Largest files" { return try catalog.files(under: current.id, limit: 50) }
            if scope == "Current view / selection" { return Array(items.prefix(50)) }
            let candidates = try catalog.cleanupTargets(under: current.id, limit: 50)
            let largest = try catalog.files(under: current.id, limit: 50)
            var chosen: [DiskNode] = []
            for node in candidates + largest {
                if CleanupPolicy.canQueue(node, root: root), !chosen.contains(where: { $0.id == node.id || node.id.hasPrefix($0.id + "/") }) { chosen.append(node) }
                if chosen.count == 50 { break }
            }
            return chosen
        } catch { return [] }
    }
    func selectAdvisorItems(_ nodes: [DiskNode]) {
        advisorSelection = nodes; selected = Set(nodes.map(\.id))
        search = ""; filter = "AI selection"; trail = []
    }
    func queueAdvisorItems(_ nodes: [DiskNode]) throws {
        var validated: [DiskNode] = []
        for node in nodes {
            guard node.url.resolvingSymlinksInPath().standardizedFileURL.path == node.url.standardizedFileURL.path,
                  CleanupPolicy.canQueue(node, root: root) else { throw ScheduleError.message("\(node.name) is protected or its path has changed.") }
            let values = try node.url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey])
            guard values.contentModificationDate == node.modified, values.isDirectory == node.isDirectory,
                  node.isDirectory || Int64(values.fileSize ?? -1) == node.bytes else { throw ScheduleError.message("\(node.name) changed since the scan. Refresh this folder before queueing it.") }
            validated.append(node)
        }
        for node in validated { queue = CleanupPolicy.adding(node, to: queue) }
    }
    func refreshJobs() {
        do { jobs = try ScheduleEngine.load() } catch { self.error = "Cannot load schedules: \(error.localizedDescription)" }
    }
    func scheduleQueue(on date: Date) {
        let scheduledDate = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 60) * 60)
        guard !scanning, !queue.isEmpty, scheduledDate > Date().addingTimeInterval(60) else { error = "Finish scanning and choose a time at least one minute from now."; return }
        do {
            var expanded: [DiskNode] = []
            for node in queue {
                if node.isDirectory, let catalog { expanded += try catalog.files(under: node.id, limit: 100_001) }
                else { expanded += node.files }
                guard expanded.count <= 100_000 else { throw ScheduleError.message("Schedule fewer than 100,000 files at once.") }
            }
            let files = try ScheduleEngine.snapshot(expanded, root: root)
            guard !files.isEmpty else { throw ScheduleError.message("No files to schedule") }
            try ScheduleEngine.withLock {
            var saved = try ScheduleEngine.load()
            let job = CleanupJob(id: UUID(), date: scheduledDate, files: files)
            saved.append(job)
            try ScheduleEngine.save(saved)
            do { try ScheduleEngine.install(job) }
            catch { saved.removeAll { $0.id == job.id }; try ScheduleEngine.save(saved); throw error }
            jobs = saved; queue = []; review = false; showSchedules = true
            status = "Scheduled \(files.count) files · \(scheduledDate.formatted())"
            }
        } catch { self.error = error.localizedDescription }
    }
    func cancelJob(_ id: UUID) {
        do {
            try ScheduleEngine.withLock {
            var saved = try ScheduleEngine.load(); saved.removeAll { $0.id == id }
            try ScheduleEngine.save(saved); ScheduleEngine.uninstall(id); jobs = saved
            }
        } catch { self.error = error.localizedDescription }
    }
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan Folder"
        if panel.runModal() == .OK, let url = panel.url { scan(url) }
    }
    func refreshCurrentFolder() {
        guard let catalog, current.id != root.id else { scan(root.url); return }
        let path = current.id; let rootURL = root.url; let prior = task
        prior?.cancel(); scanID = UUID(); scanning = false
        Task {
            await prior?.value
            do { try catalog.invalidateFolder(path, rootPath: rootURL.path); scan(rootURL, resume: true) }
            catch { self.error = error.localizedDescription }
        }
    }
    func scan(_ url: URL, resume: Bool = false) {
        duplicateTask?.cancel(); checkingDuplicates = false; duplicateIDs = []
        task?.cancel()
        let id = UUID(); scanID = id
        let preserve = hasResults && root.id == url.path
        scanning = true; scannedCount = preserve ? scannedCount : 0; scanBytes = preserve ? root.bytes : 0; scanPath = url.path
        inaccessibleCount = 0; accessIssues = []
        if !preserve { root = .unscanned(url); hasResults = false; queue = [] }
        trail = []; selected = []; selection = nil
        cachedPath = ""; cachedFiles = []
        status = resume ? "Resuming saved scan…" : preserve ? "Refreshing scan · Previous results remain visible" : "Scanning your Mac…"
        let database = DiskCatalog.location(for: url, directory: catalogDirectory)
        catalog = nil
        task = Task { [self] in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let worker = Task.detached(priority: .utility) {
                try CatalogScanner.scan(url, database: database, resume: resume) { update in
                    Task { @MainActor [weak self] in
                        guard let self, self.scanID == id, self.scanning else { return }
                        self.scannedCount = update.items; self.scanBytes = update.bytes
                        self.scanPath = update.path; self.inaccessibleCount = update.skipped
                        self.accessIssues = update.issues
                        if let tree = update.tree, !tree.children.isEmpty {
                            self.root = tree; self.hasResults = true
                            if self.catalog == nil { self.catalog = try? DiskCatalog(url: database) }
                            self.cachedPath = ""; self.cachedFiles = []
                        }
                        self.status = "Scanning · \(update.items.formatted()) items · \(sizeString(update.bytes)) found · \(update.skipped) inaccessible"
                    }
                }
            }
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard scanID == id, !Task.isCancelled else { return }
                root = result.root; trail = []; selection = nil; selected = []; hasResults = true
                catalog = try DiskCatalog(url: database); snapshotDate = Date(); restoredSnapshot = false
                accessIssues = result.issues; inaccessibleCount = result.skipped
                cachedPath = ""; cachedFiles = []
                status = "\(result.root.fileCount.formatted()) files · \(String(format: "%.1f", result.elapsed))s · \(result.skipped) inaccessible · \(result.excluded) aliases/mounts excluded"
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription; status = "Scan failed. Choose another folder or check access permissions." }
            if scanID == id { scanning = false }
        }
    }
    func cancel() { task?.cancel(); scanID = UUID(); scanning = false; status = hasResults ? "Scan stopped · Showing partial results" : "Scan stopped · No readable results yet" }
    func navigate(_ node: DiskNode) {
        selection = node
        if node.isDirectory {
            let loaded = (try? catalog?.tree(at: node.id)) ?? node
            trail.append(loaded); selection = nil; search = ""
        }
    }
    func add(_ node: DiskNode) {
        guard (!scanning || hasResults), CleanupPolicy.canQueue(node, root: root) else { return }
        queue = CleanupPolicy.adding(node, to: queue)
    }
    func findDuplicates() {
        guard !scanning else { error = "Wait for the scan to finish before comparing file contents."; return }
        let files = currentFiles
        checkingDuplicates = true
        duplicateTask = Task {
            let worker = Task.detached { try DuplicateFinder.find(files) }
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                duplicateIDs = Set(result.flatMap { $0.map(\.id) })
                duplicateMatchNames = [:]
                for (index, group) in result.enumerated() {
                    for node in group { duplicateMatchNames[node.id] = "Match \(index + 1) · Keep at least one of these copies" }
                }
                filter = "Duplicates"
                status = "\(result.count) duplicate groups among the largest \(files.count.formatted()) files · Keep one copy per group"
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            checkingDuplicates = false
        }
    }
    func cancelDuplicates() { duplicateTask?.cancel(); checkingDuplicates = false }
    @Published var cleaning = false
    func trashReviewed(moveToTrash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        guard !queue.isEmpty, !cleaning else { return }
        cleaning = true
        let nodes = queue
        let scanRoot = root
        let scanner = task
        task?.cancel(); scanID = UUID(); scanning = false
        Task {
            await scanner?.value
            let result = await Task.detached(priority: .userInitiated) {
                var succeeded = Set<String>()
                var failures: [String] = []
                for node in nodes {
                    guard node.url.resolvingSymlinksInPath().standardizedFileURL.path == node.url.standardizedFileURL.path,
                          CleanupPolicy.canQueue(node, root: scanRoot) else {
                        failures.append("\(node.name): protected or redirected path"); continue
                    }
                    do {
                        let values = try node.url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey])
                        guard values.contentModificationDate == node.modified, values.isDirectory == node.isDirectory,
                              node.isDirectory || Int64(values.fileSize ?? -1) == node.bytes else {
                            failures.append("\(node.name): changed since scanning; refresh this folder"); continue
                        }
                        try moveToTrash(node.url)
                        succeeded.insert(node.id)
                    } catch { failures.append("\(node.name): \(error.localizedDescription)") }
                }
                return (succeeded, failures)
            }.value
            queue.removeAll { result.0.contains($0.id) }
            do {
                for path in result.0 { try catalog?.remove(path, rootPath: scanRoot.id) }
                if let updated = try catalog?.tree(at: scanRoot.id) { root = updated }
                cachedPath = ""; cachedFiles = []; trail = []
            } catch { self.error = "Files moved, but the catalog could not update: \(error.localizedDescription)" }
            cleaning = false; review = false
            status = "Moved \(result.0.count) items to Trash · Saved scan updated without a rescan"
            if !result.1.isEmpty { error = result.1.joined(separator: "\n") }
        }
    }
    func exportReport() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Orbit-report.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        func csv(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        if let catalog {
            let database = catalog.url; let path = current.id
            status = "Exporting report…"
            Task {
                do {
                    try await Task.detached(priority: .utility) { try DiskCatalog(url: database).exportCSV(under: path, to: url) }.value
                    status = "Report exported to \(url.lastPathComponent)"
                } catch { self.error = error.localizedDescription }
            }
            return
        }
        let rows = ["Path,Logical bytes,Modified"] + current.files.sorted { $0.bytes > $1.bytes }.map {
            "\(csv($0.url.path)),\($0.bytes),\(csv($0.modified.ISO8601Format()))"
        }
        do { try rows.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8); status = "Report exported to \(url.lastPathComponent)" }
        catch { self.error = error.localizedDescription }
    }
}

@main
struct OrbitApp: App {
    @StateObject private var store = OrbitStore()
    init() {
        if CommandLine.arguments.contains("--run-schedules") {
            do { try ScheduleEngine.runDue(); exit(0) }
            catch { fputs("Orbit scheduler: \(error.localizedDescription)\n", stderr); exit(1) }
        }
    }
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(store).frame(minWidth: 1000, minHeight: 700)
        }
        .defaultSize(width: 1320, height: 860)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Scan Folder…", action: store.chooseFolder).keyboardShortcut("o")
                Button("Rescan") { store.scan(store.root.url) }.keyboardShortcut("r").disabled(store.scanning)
                Button("Cancel Scan", action: store.cancel).keyboardShortcut(".").disabled(!store.scanning)
                Button("Export Report…", action: store.exportReport).keyboardShortcut("e", modifiers: [.command, .shift])
            }
            CommandMenu("Explore") {
                Button("Go Back") { if !store.trail.isEmpty { store.trail.removeLast() } }.keyboardShortcut("[", modifiers: .command)
                Button("Review Cleanup") { store.review = true }.keyboardShortcut("k", modifiers: [.command, .shift])
                Button("Scheduled Cleanup") { store.refreshJobs(); store.showSchedules = true }
                Button("AI Cleanup Advisor") { store.showAdvisor = true }
            }
        }
    }
}
