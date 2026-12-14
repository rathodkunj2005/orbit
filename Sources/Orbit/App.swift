import SwiftUI
import AppKit

@MainActor
final class OrbitStore: ObservableObject {
    @Published var root: DiskNode { didSet { refreshBrowser() } }
    @Published var trail: [DiskNode] = [] { didSet { refreshBrowser() } }
    @Published var selection: DiskNode?
    @Published var queue: [DiskNode] = [] { didSet {
        for node in queue where queueScopes[node.id] == nil { queueScopes[node.id] = root.id }
        queueScopes = queueScopes.filter { key, _ in queue.contains { $0.id == key } }
        persistSelection()
    } }
    private var queueScopes: [String: String] = [:]
    private var sessionURL: URL?
    @Published var queueFailures: [String: String] = [:]
    @Published var rechecking = false
    @Published var volume: VolumeUsage?
    @Published private var browserItems: [DiskNode] = []
    @Published private(set) var loadingBrowser = false
    private var browserTask: Task<Void, Never>?
    private var browserRequest = UUID()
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
    private(set) var catalog: DiskCatalog? { didSet { refreshBrowser() } }
    @Published var snapshotDate: Date?
    @Published var restoredSnapshot = false
    @Published var restoringScan = false
    private var startedAutomatically = false
    @Published var error: String?
    @Published var search = "" { didSet { refreshBrowser() } }
    @Published var filter = "All items" { didSet { refreshBrowser() } }
    @Published var review = false
    @Published var grouping = "Items" { didSet { refreshBrowser() } }
    @Published var selected = Set<String>() { didSet { persistSelection() } }
    @Published var jobs: [CleanupJob] = []
    @Published var showSchedules = false
    @Published var showAdvisor = false
    @Published var reviewAfterAdvisor = false
    @Published var advisorSelection: [DiskNode] = [] { didSet { refreshBrowser(); persistSelection() } }
    @Published var duplicateIDs = Set<String>() { didSet { refreshBrowser() } }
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
        restoreSelection(database: database)
        volume = VolumeUsage.read(at: startupURL)
        if startupURL.path == "/", FileManager.default.fileExists(atPath: database.path) {
            status = "Opening saved scan · Repairing filesystem aliases if needed…"
            restoringScan = true
            let bootID = UUID(); scanID = bootID
            task = Task {
                defer { if scanID == bootID { restoringScan = false } }
                do {
                    let restored = try await Task.detached(priority: .userInitiated) {
                        let saved = try DiskCatalog(url: database)
                        try saved.repairStartupAliases()
                        try saved.compactIfNeeded()
                        return (try saved.state(), try saved.tree(at: "/"), try saved.issues())
                    }.value
                    guard !Task.isCancelled, scanID == bootID else { return }
                    if let state = restored.0, let tree = restored.1 {
                        catalog = try DiskCatalog(url: database); root = tree; hasResults = true
                        restoredSnapshot = true; snapshotDate = state.updated
                        inaccessibleCount = state.skipped; accessIssues = restored.2
                        scannedCount = state.items; scanBytes = tree.bytes
                        status = "Saved scan · \(tree.fileCount.formatted()) files · Logical file sizes"
                        // Leave recovered choices in view; a background scan can resume on demand.
                        if !state.complete {
                            if queue.isEmpty { scan(startupURL, resume: true) }
                            else { status += " · Scan paused during cleanup review" }
                        }
                        return
                    }
                    scan(startupURL)
                } catch {
                    guard !Task.isCancelled, scanID == bootID else { return }
                    self.error = "Cannot restore saved scan: \(error.localizedDescription)"; status = "Saved scan could not open"
                }
            }
            return
        }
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
        if catalog != nil { return browserItems }
        let source = filter == "All items" && search.isEmpty && grouping == "Items" ? current.children : currentFiles
        return source.filter { node in
            (search.isEmpty || node.name.localizedCaseInsensitiveContains(search)) &&
            (filter != "Large files" || node.bytes >= 100_000_000) &&
            (filter != "Older than 90 days" || node.modified < Date().addingTimeInterval(-90 * 86400))
            && (filter != "Cleanup candidates" || node.cleanupHint != nil)
            && (filter != "Duplicates" || duplicateIDs.contains(node.id))
        }.sorted { $0.bytes > $1.bytes }
    }
    func refreshBrowser() {
        browserTask?.cancel()
        guard let database = catalog?.url else { browserItems = []; loadingBrowser = false; return }
        let request = UUID(); browserRequest = request
        let path = current.id, query = search, mode = filter, group = grouping, duplicates = duplicateIDs
        loadingBrowser = true
        browserTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(120))
                let result = try await Task.detached(priority: .userInitiated) {
                    let reader = try DiskCatalog(url: database)
                    if mode == "AI selection" { return [DiskNode]() }
                    if mode == "Duplicates" { return try reader.files(under: path, limit: 10_000).filter { duplicates.contains($0.id) } }
                    if mode == "All items", query.isEmpty, group == "Items" { return try reader.children(of: path) }
                    return try reader.files(under: path, filter: mode, search: query)
                }.value
                guard !Task.isCancelled, browserRequest == request else { return }
                browserItems = result; loadingBrowser = false
            } catch { if !Task.isCancelled, browserRequest == request { loadingBrowser = false; self.error = error.localizedDescription } }
        }
    }
    private func restoreSelection(database: URL) {
        let url = CleanupSession.location(database: database)
        do {
            if let session = try CleanupSession.load(from: url) {
                queueScopes = session.scopes; queue = session.queue
                advisorSelection = session.advisorSelection; selected = session.selected
                if !queue.isEmpty { review = true }
                if !advisorSelection.isEmpty { filter = "AI selection" }
            }
        } catch { self.error = "Cannot restore cleanup choices: \(error.localizedDescription)" }
        sessionURL = url
    }
    private func persistSelection() {
        guard let sessionURL else { return }
        do { try CleanupSession(queue: queue, scopes: queueScopes, advisorSelection: advisorSelection, selected: selected).save(to: sessionURL) }
        catch { self.error = "Cannot save cleanup choices: \(error.localizedDescription)" }
    }
    func protectionReason(_ node: DiskNode) -> String? {
        CleanupPolicy.protectionReason(node, root: .unscanned(URL(fileURLWithPath: queueScopes[node.id] ?? root.id)))
    }
    func recheckQueue() {
        guard !rechecking, !cleaning else { return }
        let nodes = queue; rechecking = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                var refreshed: [String: DiskNode] = [:], failures: [String: String] = [:]
                for node in nodes {
                    do {
                        guard node.url.resolvingSymlinksInPath().standardizedFileURL.path == node.id else { throw ScheduleError.message("Redirected path · remove and select the real folder") }
                        var freshURL = URL(fileURLWithPath: node.id)
                        freshURL.removeAllCachedResourceValues()
                        let values = try freshURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey])
                        guard values.isSymbolicLink != true, values.isDirectory == node.isDirectory,
                              values.isDirectory == true || values.isRegularFile == true else { throw ScheduleError.message("Item was replaced or changed type") }
                        refreshed[node.id] = DiskNode(url: node.url, name: node.name, bytes: node.isDirectory ? node.bytes : Int64(values.fileSize ?? 0), modified: values.contentModificationDate ?? .distantPast, isDirectory: node.isDirectory, children: [], project: node.project, countedFiles: node.countedFiles)
                    } catch { failures[node.id] = error.localizedDescription }
                }
                return (refreshed, failures)
            }.value
            queue = queue.map { result.0[$0.id] ?? $0 }; queueFailures = result.1; rechecking = false
            status = "Selected metadata updated · Review again before moving to Trash"
        }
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
        selected.subtract(queue.map(\.id))
    }
    func loadAdvisorNodes(scope: String) async -> [DiskNode] {
        let chosen = items.filter { selected.contains($0.id) }
        if !chosen.isEmpty { return Array(chosen.prefix(50)) }
        if scope == "Current view / selection" { return Array(items.prefix(50)) }
        guard let database = catalog?.url else { return Array(currentFiles.prefix(50)) }
        let path = current.id, scanRoot = root
        return (try? await Task.detached(priority: .userInitiated) {
            let reader = try DiskCatalog(url: database)
            let largest = try reader.files(under: path, limit: 50)
            if scope == "Largest files" { return largest }
            var chosen: [DiskNode] = []
            for node in try reader.cleanupTargets(under: path, limit: 50) + largest {
                if CleanupPolicy.canQueue(node, root: scanRoot), !chosen.contains(where: { $0.id == node.id || node.id.hasPrefix($0.id + "/") }) { chosen.append(node) }
                if chosen.count == 50 { break }
            }
            return chosen
        }.value) ?? []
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
            var freshURL = URL(fileURLWithPath: node.id)
            freshURL.removeAllCachedResourceValues()
            let values = try freshURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey])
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
            do {
                let database = catalog.url
                try await Task.detached(priority: .utility) { try DiskCatalog(url: database).invalidateFolder(path, rootPath: rootURL.path) }.value
                scan(rootURL, resume: true)
            }
            catch { self.error = error.localizedDescription }
        }
    }
    func scan(_ url: URL, resume: Bool = false) {
        restoringScan = false
        duplicateTask?.cancel(); checkingDuplicates = false; duplicateIDs = []
        task?.cancel()
        let id = UUID(); scanID = id
        let preserve = hasResults && root.id == url.path
        scanning = true; scannedCount = preserve ? scannedCount : 0; scanBytes = preserve ? root.bytes : 0; scanPath = url.path
        inaccessibleCount = 0; accessIssues = []
        if !preserve { root = .unscanned(url); hasResults = false }
        trail = []; selection = nil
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
                root = result.root; trail = []; selection = nil; hasResults = true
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
        let database = catalog?.url, path = current.id
        let fallback = catalog == nil ? currentFiles : []
        checkingDuplicates = true
        duplicateTask = Task {
            let worker = Task.detached {
                let files = try database.map { try DiskCatalog(url: $0).files(under: path, limit: 10_000) } ?? fallback
                return (try DuplicateFinder.find(files), files.count)
            }
            do {
                let (result, count) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                duplicateIDs = Set(result.flatMap { $0.map(\.id) })
                duplicateMatchNames = [:]
                for (index, group) in result.enumerated() {
                    for node in group { duplicateMatchNames[node.id] = "Match \(index + 1) · Keep at least one of these copies" }
                }
                filter = "Duplicates"
                status = "\(result.count) duplicate groups among the largest \(count.formatted()) files · Keep one copy per group"
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            checkingDuplicates = false
        }
    }
    func cancelDuplicates() { duplicateTask?.cancel(); checkingDuplicates = false }
    @Published var cleaning = false
    func trashReviewed(moveToTrash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        guard !queue.isEmpty, !cleaning, !restoringScan else { return }
        cleaning = true; queueFailures = [:]
        let nodes = queue
        let scanRoot = root
        let scopes = queueScopes
        let scanner = task
        task?.cancel(); scanID = UUID(); scanning = false
        Task {
            await scanner?.value
            let result = await Task.detached(priority: .userInitiated) {
                var succeeded = Set<String>()
                var failures: [String: String] = [:]
                for node in nodes {
                    guard node.url.resolvingSymlinksInPath().standardizedFileURL.path == node.url.standardizedFileURL.path,
                          CleanupPolicy.canQueue(node, root: .unscanned(URL(fileURLWithPath: scopes[node.id] ?? scanRoot.id))) else {
                        failures[node.id] = "Protected or redirected path"; continue
                    }
                    do {
                        var freshURL = URL(fileURLWithPath: node.id)
                        freshURL.removeAllCachedResourceValues()
                        let values = try freshURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey])
                        guard values.contentModificationDate == node.modified, values.isDirectory == node.isDirectory,
                              node.isDirectory || Int64(values.fileSize ?? -1) == node.bytes else {
                            failures[node.id] = "Changed since scanning · Update selected metadata, then review again"; continue
                        }
                        try moveToTrash(node.url)
                        succeeded.insert(node.id)
                    } catch { failures[node.id] = error.localizedDescription }
                }
                return (succeeded, failures)
            }.value
            advisorSelection.removeAll { result.0.contains($0.id) }
            selected.subtract(result.0)
            queue.removeAll { result.0.contains($0.id) }
            do {
                if let database = catalog?.url {
                    let updated = try await Task.detached(priority: .utility) {
                        let saved = try DiskCatalog(url: database)
                        for path in result.0 where path.hasPrefix(scanRoot.id == "/" ? "/" : scanRoot.id + "/") { try saved.remove(path, rootPath: scanRoot.id) }
                        return try saved.tree(at: scanRoot.id)
                    }.value
                    if let updated { root = updated }
                }
                cachedPath = ""; cachedFiles = []; trail = []
            } catch { self.error = "Files moved, but the catalog could not update: \(error.localizedDescription)" }
            cleaning = false; queueFailures = result.1; review = !queue.isEmpty
            refreshBrowser(); volume = VolumeUsage.read(at: root.url)
            status = "Moved \(result.0.count) items to Trash · Saved scan updated without a rescan"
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
        if CommandLine.arguments.contains("--repair-catalog") {
            do {
                let saved = try DiskCatalog(url: DiskCatalog.location(for: URL(fileURLWithPath: "/")))
                let removed = try saved.repairStartupAliases()
                print("Removed \(removed) duplicate index entries; compacting saved scan")
                try saved.compactIfNeeded()
                print("Repair complete"); exit(0)
            } catch { fputs("Catalog repair: \(error.localizedDescription)\n", stderr); exit(1) }
        }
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
