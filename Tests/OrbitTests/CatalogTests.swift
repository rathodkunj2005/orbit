import XCTest
@testable import Orbit

final class CatalogTests: XCTestCase {
    func directory() throws -> URL {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/catalog-tests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    @MainActor func testCompletedScanReopensWithoutRescanning() async throws {
        let base = try directory(); defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("files"); let cache = base.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("data.bin")
        try Data(repeating: 1, count: 4096).write(to: file)
        let first = OrbitStore(startupURL: root, catalogDirectory: cache)
        first.startAutomaticScan()
        for _ in 0..<200 { if !first.scanning { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNil(first.error); XCTAssertEqual(first.root.bytes, 4096)
        try Data(repeating: 1, count: 8192).write(to: file)
        let reopened = OrbitStore(startupURL: root, catalogDirectory: cache)
        reopened.startAutomaticScan()
        XCTAssertTrue(reopened.restoredSnapshot)
        XCTAssertFalse(reopened.scanning)
        XCTAssertEqual(reopened.root.bytes, 4096, "Opening should restore the snapshot, not start over")
        XCTAssertNotNil(reopened.snapshotDate)
    }
    func testInterruptedScanResumesCommittedDirectoriesWithoutDoubleCounting() async throws {
        let base = try directory(); defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("files"); let database = base.appendingPathComponent("cache/scan.sqlite")
        for name in ["a", "b", "c"] {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for index in 0..<10 { try Data(repeating: 1, count: 100).write(to: dir.appendingPathComponent("file-\(index)")) }
        }
        let task = Task {
            try CatalogScanner.scan(root, database: database, resume: false, progressInterval: 0) { update in
                if update.bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await task.value; XCTFail("Should stop after a committed directory") } catch is CancellationError {} catch { throw error }
        let catalog = try DiskCatalog(url: database)
        XCTAssertFalse(try XCTUnwrap(catalog.state()).complete)
        let partial = try XCTUnwrap(catalog.node(at: root.path))
        XCTAssertGreaterThan(partial.bytes, 0)
        XCTAssertLessThan(partial.bytes, 3000)
        XCTAssertNotNil(try catalog.nextDirectory())
        let resumed = try CatalogScanner.scan(root, database: database, resume: true)
        XCTAssertEqual(resumed.root.bytes, 3000)
        XCTAssertEqual(resumed.root.fileCount, 30)
        XCTAssertTrue(try XCTUnwrap(catalog.state()).complete)
        XCTAssertNil(try catalog.nextDirectory())
    }
    func testMapIsBoundedButFileQueriesReachDeepFiles() throws {
        let base = try directory(); defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("files")
        for index in 0..<1000 {
            let file = root.appendingPathComponent("dir-\(index / 100)/nested/file-\(index).bin")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: index + 1).write(to: file)
        }
        let database = base.appendingPathComponent("cache/scan.sqlite")
        _ = try CatalogScanner.scan(root, database: database, resume: false)
        let catalog = try DiskCatalog(url: database)
        let tree = try XCTUnwrap(catalog.tree(at: root.path, budget: 40))
        func count(_ node: DiskNode) -> Int { 1 + node.children.reduce(0) { $0 + count($1) } }
        XCTAssertLessThanOrEqual(count(tree), 40)
        XCTAssertEqual(tree.fileCount, 1000)
        XCTAssertEqual(try catalog.files(under: root.path, search: "file-999").first?.bytes, 1000)
        XCTAssertEqual(try catalog.files(under: root.path, limit: 2000).count, 1000)
    }
    func testCatalogPreservesExactModificationDateForCleanupValidation() throws {
        let base = try directory(); defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("file")
        try Data([1, 2, 3]).write(to: file)
        let original = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let database = base.appendingPathComponent("cache/scan.sqlite")
        _ = try CatalogScanner.scan(root, database: database, resume: false)
        let restored = try XCTUnwrap(DiskCatalog(url: database).node(at: file.path))
        XCTAssertEqual(restored.modified, original)
    }
    func testRemovingTrashedSubtreeUpdatesTotalsWithoutScanning() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let base = try directory(); defer { try? FileManager.default.removeItem(at: base) }
        let database = base.appendingPathComponent("cache/scan.sqlite")
        _ = try CatalogScanner.scan(disk.url, database: database, resume: false)
        let catalog = try DiskCatalog(url: database)
        try catalog.remove(disk.url.appendingPathComponent("project").path, rootPath: disk.url.path)
        XCTAssertEqual(try catalog.node(at: disk.url.path)?.bytes, 250)
        XCTAssertEqual(try catalog.node(at: disk.url.path)?.fileCount, 2)
        XCTAssertTrue(try XCTUnwrap(catalog.state()).complete)
        XCTAssertEqual(try catalog.files(under: disk.url.path).count, 2)
    }
    func testFailedDirectoryTransactionRollsBack() throws {
        let base = try directory(); defer { try? FileManager.default.removeItem(at: base) }
        let database = base.appendingPathComponent("cache/scan.sqlite")
        let catalog = try DiskCatalog(url: database)
        try catalog.reset(root: base)
        let file = DiskNode(url: base.appendingPathComponent("incomplete"), name: "incomplete", bytes: 100, modified: Date(), isDirectory: false, children: [])
        XCTAssertThrowsError(try catalog.transaction {
            try catalog.insert(file)
            throw ScheduleError.message("Interrupted directory")
        })
        XCTAssertNil(try catalog.node(at: file.id))
        XCTAssertNotNil(try catalog.nextDirectory())
    }
    func testExportStreamsEveryFileBeyondVisiblePage() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let base = try directory(); defer { try? FileManager.default.removeItem(at: base) }
        let database = base.appendingPathComponent("cache/scan.sqlite")
        _ = try CatalogScanner.scan(disk.url, database: database, resume: false)
        let report = base.appendingPathComponent("report.csv")
        try DiskCatalog(url: database).exportCSV(under: disk.url.path, to: report)
        let csv = try String(contentsOf: report)
        XCTAssertEqual(csv.components(separatedBy: "\n").filter { !$0.isEmpty }.count, 5)
    }
    func testFolderRefreshDoesNotRevisitOtherFolders() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let base = try directory(); defer { try? FileManager.default.removeItem(at: base) }
        let database = base.appendingPathComponent("cache/scan.sqlite")
        _ = try CatalogScanner.scan(disk.url, database: database, resume: false)
        let catalog = try DiskCatalog(url: database)
        try Data(repeating: 1, count: 300).write(to: disk.url.appendingPathComponent("project/source.swift"))
        try Data(repeating: 1, count: 999).write(to: disk.url.appendingPathComponent("notes/readme.md"))
        try catalog.invalidateFolder(disk.url.appendingPathComponent("project").path, rootPath: disk.url.path)
        _ = try CatalogScanner.scan(disk.url, database: database, resume: true)
        XCTAssertEqual(try catalog.node(at: disk.url.appendingPathComponent("project/source.swift").path)?.bytes, 300)
        XCTAssertEqual(try catalog.node(at: disk.url.appendingPathComponent("notes/readme.md").path)?.bytes, 50)
        XCTAssertEqual(try catalog.node(at: disk.url.path)?.bytes, 1574)
    }
    func testCleanupPlannerReceivesWholeGeneratedFolders() throws {
        let base = try directory(); defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("files")
        let modules = root.appendingPathComponent("project/node_modules/dependency")
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100).write(to: modules.appendingPathComponent("one.js"))
        try Data(repeating: 1, count: 100).write(to: modules.appendingPathComponent("two.js"))
        let database = base.appendingPathComponent("cache/scan.sqlite")
        _ = try CatalogScanner.scan(root, database: database, resume: false)
        let candidates = try DiskCatalog(url: database).cleanupTargets(under: root.path)
        let folder = try XCTUnwrap(candidates.first { $0.name == "node_modules" })
        XCTAssertTrue(folder.isDirectory)
        XCTAssertEqual(folder.bytes, 200)
    }
    @MainActor func testCleanupUpdatesSavedScanAndDoesNotStartAnotherScan() async throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let base = try directory(); defer { try? FileManager.default.removeItem(at: base) }
        let cache = base.appendingPathComponent("cache")
        let database = DiskCatalog.location(for: disk.url, directory: cache)
        _ = try CatalogScanner.scan(disk.url, database: database, resume: false)
        let store = OrbitStore(startupURL: disk.url, catalogDirectory: cache)
        store.startAutomaticScan()
        let file = try XCTUnwrap(store.catalog?.files(under: disk.url.path).first)
        let before = store.root.bytes
        store.selectAdvisorItems([file])
        try store.queueAdvisorItems([file])
        let destination = base.appendingPathComponent("simulated-trash")
        store.trashReviewed { try FileManager.default.moveItem(at: $0, to: destination) }
        for _ in 0..<200 { if !store.cleaning { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNil(store.error)
        XCTAssertFalse(store.scanning)
        XCTAssertTrue(store.queue.isEmpty)
        XCTAssertTrue(store.advisorSelection.isEmpty)
        XCTAssertTrue(store.selected.isEmpty)
        XCTAssertEqual(store.root.bytes, before - file.bytes)
        let reopened = OrbitStore(startupURL: disk.url, catalogDirectory: cache)
        reopened.startAutomaticScan()
        XCTAssertFalse(reopened.scanning)
        XCTAssertEqual(reopened.root.bytes, before - file.bytes)
    }
}
