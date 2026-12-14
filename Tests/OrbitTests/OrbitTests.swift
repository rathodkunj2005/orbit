import XCTest
@testable import Orbit

final class OrbitTests: XCTestCase {
    func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func testScanTotalsHiddenFilesAndSymlinks() throws {
        let url = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let folder = url.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 1024).write(to: folder.appendingPathComponent("one.bin"))
        try Data(repeating: 8, count: 200).write(to: url.appendingPathComponent(".hidden"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("cycle"), withDestinationURL: url)
        let result = try DiskScanner.scan(url)
        XCTAssertEqual(result.root.bytes, 1224)
        XCTAssertEqual(result.root.fileCount, 2)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertFalse(result.root.files.contains { $0.name == "cycle" })
    }
    func testEmptyFolder() throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let result = try DiskScanner.scan(url)
        XCTAssertEqual(result.root.bytes, 0)
        XCTAssertEqual(result.root.fileCount, 0)
    }
    func testMissingRootThrows() {
        XCTAssertThrowsError(try DiskScanner.scan(URL(fileURLWithPath: "/missing-\(UUID())")))
    }
    func testCancellation() async throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let task = Task { () throws -> ScanResult in
            withUnsafeCurrentTask { $0?.cancel() }
            return try DiskScanner.scan(url)
        }
        do { _ = try await task.value; XCTFail("Should cancel") } catch is CancellationError {} catch { XCTFail("\(error)") }
    }
    func testParentSelectionDeduplicatesDescendants() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let parent = try XCTUnwrap(disk.root.children.first { $0.name == "project" })
        let child = parent.children[0]
        XCTAssertEqual(CleanupPolicy.adding(parent, to: [child]), [parent])
        XCTAssertEqual(CleanupPolicy.adding(child, to: [parent]), [parent])
        XCTAssertEqual(CleanupPolicy.adding(child, to: [child]), [child])
    }
    func testCleanupProtectsRootAndOutsidePaths() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let root = disk.root
        XCTAssertFalse(CleanupPolicy.canQueue(root, root: root))
        XCTAssertTrue(CleanupPolicy.canQueue(root.children[0], root: root))
        let outside = DiskNode.unscanned(URL(fileURLWithPath: root.id + "-copy/file"))
        XCTAssertFalse(CleanupPolicy.canQueue(outside, root: root))
    }
    func testProtectedPaths() {
        let root = DiskNode(url: URL(fileURLWithPath: "/"), name: "/", bytes: 0, modified: Date(), isDirectory: true, children: [])
        for path in ["/System/file", "/Applications/Xcode.app", "/Users", "/Volumes", FileManager.default.homeDirectoryForCurrentUser.path, FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/file").path] {
            let node = DiskNode(url: URL(fileURLWithPath: path), name: path, bytes: 0, modified: Date(), isDirectory: true, children: [])
            XCTAssertFalse(CleanupPolicy.canQueue(node, root: root), path)
        }
    }
    @MainActor func testStartupUsesRealDiskWithoutInventedFiles() {
        let store = OrbitStore()
        XCTAssertEqual(store.root.url.path, "/")
        XCTAssertTrue(store.root.children.isEmpty)
        XCTAssertFalse(store.hasResults)
    }
    @MainActor func testFiltersAndNavigation() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let store = OrbitStore()
        store.root = disk.root
        store.filter = "Large files"
        XCTAssertTrue(store.items.allSatisfy { !$0.isDirectory && $0.bytes >= 100_000_000 })
        store.filter = "All items"; store.search = "MOVIE"
        XCTAssertEqual(store.items.count, 1)
        store.search = ""; store.filter = "All items"
        store.navigate(try XCTUnwrap(store.root.children.first { $0.name == "project" }))
        XCTAssertEqual(store.current.name, "project")
        XCTAssertEqual(store.items.count, 2)
    }
    @MainActor func testRealScanUpdatesAppState() async throws {
        let url = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 3, count: 4096).write(to: url.appendingPathComponent("real-test.bin"))
        let store = OrbitStore(startupURL: url)
        store.startAutomaticScan()
        for _ in 0..<100 {
            if !store.scanning { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(store.scanning)
        XCTAssertTrue(store.hasResults)
        XCTAssertEqual(store.root.bytes, 4096)
        for _ in 0..<100 {
            if !store.loadingBrowser { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.items.first?.name, "real-test.bin")
        store.startAutomaticScan()
        XCTAssertFalse(store.scanning, "Opening another window must not restart the scan")
    }
    func testStartupScanAvoidsDuplicateAndRemoteMountTrees() {
        let startup = URL(fileURLWithPath: "/")
        XCTAssertTrue(DiskScanner.excludesFromStartupScan(URL(fileURLWithPath: "/System/Volumes"), root: startup))
        XCTAssertTrue(DiskScanner.excludesFromStartupScan(URL(fileURLWithPath: "/Volumes"), root: startup))
        XCTAssertFalse(DiskScanner.excludesFromStartupScan(URL(fileURLWithPath: "/Users"), root: startup))
        XCTAssertFalse(DiskScanner.excludesFromStartupScan(URL(fileURLWithPath: "/Volumes"), root: URL(fileURLWithPath: "/Volumes")))
    }
    func testIncrementalProgressContainsRealConsistentTrees() throws {
        final class Recorder: @unchecked Sendable {
            let lock = NSLock()
            var updates: [ScanProgress] = []
            func append(_ update: ScanProgress) { lock.lock(); defer { lock.unlock() }; updates.append(update) }
        }
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        for index in 0..<300 {
            try Data(repeating: 1, count: 4).write(to: url.appendingPathComponent("file-\(index).txt"))
        }
        let recorder = Recorder()
        let result = try DiskScanner.scan(url, progressInterval: 0) { recorder.append($0) }
        XCTAssertEqual(result.root.bytes, 1200)
        XCTAssertEqual(result.root.fileCount, 300)
        XCTAssertTrue(recorder.updates.dropLast().contains { ($0.tree?.bytes ?? 0) > 0 })
        for update in recorder.updates {
            guard let tree = update.tree else { continue }
            XCTAssertEqual(tree.bytes, tree.files.reduce(0) { $0 + $1.bytes })
            XCTAssertEqual(tree.fileCount, tree.files.count)
            XCTAssertLessThanOrEqual(tree.bytes, update.bytes)
        }
    }
    func testUnreadableDirectoriesAreReported() throws {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/access-test-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let blocked = url.appendingPathComponent("blocked")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blocked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }
        let result = try DiskScanner.scan(url)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(result.issues.first?.path, blocked.resolvingSymlinksInPath().path)
    }
    @MainActor func testCleanupCannotQueueWhileScanIsChanging() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let store = OrbitStore(); store.root = disk.root
        store.scanning = true; store.add(disk.root.children[0])
        XCTAssertTrue(store.queue.isEmpty)
        store.scanning = false; store.add(disk.root.children[0])
        XCTAssertEqual(store.queue.count, 1)
    }
}
