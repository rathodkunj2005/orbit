import XCTest
@testable import Orbit

final class RepairTests: XCTestCase {
    func catalog() throws -> (URL, DiskCatalog) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-repair-\(UUID())")
        return (directory, try DiskCatalog(url: directory.appendingPathComponent("scan.sqlite")))
    }
    func node(_ path: String, bytes: Int64, directory: Bool = true, files: Int = 1) -> DiskNode {
        DiskNode(url: URL(fileURLWithPath: path), name: URL(fileURLWithPath: path).lastPathComponent, bytes: bytes, modified: .distantPast, isDirectory: directory, children: [], countedFiles: files)
    }
    func testMirrorRepairPreservesCanonicalTotalsAndResumeWorkAndIsIdempotent() throws {
        let (directory, saved) = try catalog(); defer { try? FileManager.default.removeItem(at: directory) }
        try saved.reset(root: URL(fileURLWithPath: "/"))
        for node in [node("/", bytes: 600, files: 3), node("/Users", bytes: 200), node("/Users/person/file", bytes: 200, directory: false), node("/.nofollow", bytes: 400, files: 2), node("/.nofollow/Users/person/file", bytes: 200, directory: false), node("/.nofollow/System/Volumes/Data/Users/person/file", bytes: 200, directory: false)] { try saved.insert(node) }
        try saved.execute("INSERT INTO pending VALUES('/Users/person',1,0)")
        try saved.execute("INSERT INTO pending VALUES('/.nofollow/Users/person',1,1)")
        try saved.execute("INSERT INTO projects VALUES('/.nofollow/Users/person')")
        try saved.execute("INSERT INTO issues VALUES('/.nofollow/Users/person','denied')")
        try saved.save(CatalogState(rootPath: "/", items: 6))
        XCTAssertEqual(try saved.repairStartupAliases(), 3)
        XCTAssertEqual(try saved.node(at: "/")?.bytes, 200)
        XCTAssertEqual(try saved.node(at: "/")?.fileCount, 1)
        XCTAssertEqual(try saved.state()?.items, 3)
        XCTAssertFalse(try XCTUnwrap(saved.state()).complete)
        XCTAssertNotNil(try saved.node(at: "/Users/person/file"))
        XCTAssertNil(try saved.node(at: "/.nofollow"))
        XCTAssertTrue(try saved.issues().isEmpty)
        try saved.execute("DELETE FROM pending WHERE path='/'")
        XCTAssertEqual(try saved.nextDirectory(), "/Users/person")
        XCTAssertEqual(try saved.repairStartupAliases(), 0)
        XCTAssertEqual(try saved.node(at: "/")?.bytes, 200)
        try saved.compactIfNeeded()
        XCTAssertEqual(try saved.node(at: "/")?.bytes, 200)
    }
    func testMirrorsExcludedEvenWhenResumingInsideThem() {
        for root in DiskScanner.mirrorRoots {
            for path in [root, root + "/Users/file"] {
                XCTAssertTrue(DiskScanner.excludesFromStartupScan(URL(fileURLWithPath: path), root: URL(fileURLWithPath: "/")))
                XCTAssertNotNil(CleanupPolicy.protectionReason(node(path, bytes: 10), root: .unscanned(URL(fileURLWithPath: "/"))))
            }
        }
    }
    func testProtectsVMAndCredentialsButAllowsPersonalProjectsNamedLibrary() {
        let root = DiskNode.unscanned(URL(fileURLWithPath: "/"))
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for path in ["/System/Volumes/VM", home + "/.ssh/id_ed25519", home + "/Library/Keychains/login.keychain-db"] {
            XCTAssertFalse(CleanupPolicy.canQueue(node(path, bytes: 1), root: root))
        }
        for path in [home + "/project/Library/source.swift", home + "/.colima", home + "/.ollama", home + "/project"] {
            XCTAssertTrue(CleanupPolicy.canQueue(node(path, bytes: 1), root: root))
        }
    }
    @MainActor func testChoicesSurviveReopenAndFailedMoveRemainsInReview() async throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-session-\(UUID())")
        defer { try? FileManager.default.removeItem(at: cache) }
        let database = DiskCatalog.location(for: disk.url, directory: cache)
        _ = try CatalogScanner.scan(disk.url, database: database, resume: false)
        let store = OrbitStore(startupURL: disk.url, catalogDirectory: cache)
        store.startAutomaticScan()
        let file = try XCTUnwrap(store.catalog?.files(under: disk.url.path).first)
        store.selectAdvisorItems([file]); try store.queueAdvisorItems([file]); store.review = true
        store.trashReviewed { _ in throw ScheduleError.message("Simulated permission failure") }
        for _ in 0..<100 { if !store.cleaning { break }; try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.queue.map(\.id), [file.id]); XCTAssertTrue(store.review)
        XCTAssertNotNil(store.queueFailures[file.id]); XCTAssertEqual(store.selected, [file.id])
        let reopened = OrbitStore(startupURL: disk.url, catalogDirectory: cache); reopened.startAutomaticScan()
        XCTAssertEqual(reopened.queue, [file]); XCTAssertEqual(reopened.selected, [file.id]); XCTAssertTrue(reopened.review)
        XCTAssertEqual(reopened.advisorSelection, [file])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.id))
    }
    @MainActor func testChangingSelectionDoesNotReloadCatalogPresentation() async throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-browser-\(UUID())")
        defer { try? FileManager.default.removeItem(at: cache) }
        _ = try CatalogScanner.scan(disk.url, database: DiskCatalog.location(for: disk.url, directory: cache), resume: false)
        let store = OrbitStore(startupURL: disk.url, catalogDirectory: cache); store.startAutomaticScan()
        for _ in 0..<100 { if !store.loadingBrowser { break }; try await Task.sleep(for: .milliseconds(10)) }
        let before = store.items
        XCTAssertFalse(before.isEmpty)
        store.selected = Set(before.map(\.id))
        XCTAssertFalse(store.loadingBrowser); XCTAssertEqual(store.items, before)
        store.selected = []
        XCTAssertFalse(store.loadingBrowser); XCTAssertEqual(store.items, before)
    }
    @MainActor func testFileChangedAfterQueueIsBlockedAndCanBeRecheckedWithoutScan() async throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let store = OrbitStore(); store.root = disk.root
        let file = try XCTUnwrap(disk.root.files.first)
        try store.queueAdvisorItems([file])
        try Data(repeating: 2, count: 12000).write(to: file.url)
        store.review = true
        store.trashReviewed { _ in XCTFail("Changed item must not reach Trash") }
        for _ in 0..<100 { if !store.cleaning { break }; try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.queue.count, 1); XCTAssertTrue(store.review)
        XCTAssertNotNil(store.queueFailures[file.id])
        store.recheckQueue()
        for _ in 0..<100 { if !store.rechecking { break }; try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.queue.first?.bytes, 12000)
        XCTAssertTrue(store.queueFailures.isEmpty); XCTAssertFalse(store.scanning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.id))
    }
    func testPhysicalVolumeUsageDoesNotUseLogicalMapTotals() {
        let usage = VolumeUsage(capacity: 1000, free: 200)
        XCTAssertEqual(usage.used, 800)
        XCTAssertNotNil(VolumeUsage.read(at: URL(fileURLWithPath: "/")))
    }
}
