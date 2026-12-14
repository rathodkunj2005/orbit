import XCTest
@testable import Orbit

final class WorkflowTests: XCTestCase {
    func workspace() throws -> URL {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/test-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func testProjectDetectionAndCleanupEvidence() throws {
        let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("my-project")
        let generated = project.appendingPathComponent("node_modules/dependency")
        try FileManager.default.createDirectory(at: generated, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
        try Data("{}".utf8).write(to: generated.appendingPathComponent("package.json"))
        try Data("code".utf8).write(to: generated.appendingPathComponent("index.js"))
        let database = root.deletingLastPathComponent().appendingPathComponent("\(UUID()).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: database.path + suffix) } }
        _ = try CatalogScanner.scan(root, database: database, resume: false)
        let files = try DiskCatalog(url: database).files(under: root.path)
        let dependency = try XCTUnwrap(files.first { $0.name == "index.js" })
        XCTAssertEqual(dependency.project, project.path)
        XCTAssertEqual(dependency.kind, "Code & config")
        XCTAssertNotNil(dependency.cleanupHint)
        XCTAssertNil(files.first { $0.url.path == project.appendingPathComponent("package.json").path }?.cleanupHint)
    }
    func testDuplicateHashesExcludeEqualSizeDifferentDataAndHardlinks() throws {
        let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
        for (name, content) in [("one", "aaaa"), ("two", "aaaa"), ("three", "bbbb")] {
            try Data(content.utf8).write(to: root.appendingPathComponent(name))
        }
        try FileManager.default.linkItem(at: root.appendingPathComponent("one"), to: root.appendingPathComponent("hardlink"))
        let files = try DiskScanner.scan(root).root.files
        let groups = try DuplicateFinder.find(files)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.count, 2)
        XCTAssertFalse(groups.flatMap { $0 }.contains { $0.name == "three" })
    }
    func testSchedulePersistenceValidationAndExactlyOneRun() throws {
        let rootURL = try workspace(); defer { try? FileManager.default.removeItem(at: rootURL) }
        try Data("keep contents".utf8).write(to: rootURL.appendingPathComponent("one.txt"))
        try Data("old contents".utf8).write(to: rootURL.appendingPathComponent("two.txt"))
        let root = try DiskScanner.scan(rootURL).root
        let files = try ScheduleEngine.snapshot(root.children, root: root)
        let database = rootURL.appendingPathComponent("state/jobs.json")
        let job = CleanupJob(id: UUID(), date: .distantPast, files: files)
        try ScheduleEngine.save([job], to: database)
        XCTAssertEqual(try ScheduleEngine.load(from: database).first?.id, job.id)
        try Data("changed".utf8).write(to: rootURL.appendingPathComponent("two.txt"))
        var moved: [URL] = []
        try ScheduleEngine.runDue(databaseURL: database, trash: { moved.append($0) }, removeAgents: false)
        XCTAssertEqual(moved.map(\.lastPathComponent), ["one.txt"])
        let result = try XCTUnwrap(ScheduleEngine.load(from: database).first?.result)
        XCTAssertTrue(result.contains("Changed since scheduling"))
        try ScheduleEngine.runDue(databaseURL: database, trash: { moved.append($0) }, removeAgents: false)
        XCTAssertEqual(moved.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rootURL.appendingPathComponent("one.txt").path))
    }
    func testFutureScheduleDoesNotRun() throws {
        let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("jobs.json")
        try ScheduleEngine.save([CleanupJob(id: UUID(), date: .distantFuture, files: [])], to: database)
        var calls = 0
        try ScheduleEngine.runDue(databaseURL: database, trash: { _ in calls += 1 }, removeAgents: false)
        XCTAssertEqual(calls, 0)
        XCTAssertNil(try ScheduleEngine.load(from: database).first?.result)
    }
    func testScheduleRejectsSymlinkReplacement() throws {
        let rootURL = try workspace(); defer { try? FileManager.default.removeItem(at: rootURL) }
        let fileURL = rootURL.appendingPathComponent("one")
        try Data("original".utf8).write(to: fileURL)
        let root = try DiskScanner.scan(rootURL).root
        let file = try XCTUnwrap(ScheduleEngine.snapshot(root.children, root: root).first)
        try FileManager.default.moveItem(at: fileURL, to: rootURL.appendingPathComponent("target"))
        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: rootURL.appendingPathComponent("target"))
        XCTAssertThrowsError(try file.validate())
    }
    func testAdvisorMetadataAndWorkerArguments() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let metadata = AdvisorWorker.metadata(disk.root.files)
        XCTAssertFalse(metadata.contains(disk.url.path))
        XCTAssertTrue(metadata.contains("candidateReason"))
        XCTAssertTrue(AdvisorProvider.codex.arguments(output: "/tmp/out").contains("read-only"))
        XCTAssertTrue(AdvisorProvider.codex.arguments(output: "/tmp/out").contains("shell_tool"))
        XCTAssertTrue(AdvisorProvider.claude.arguments(output: "/tmp/out").contains("--safe-mode"))
        XCTAssertTrue(AdvisorProvider.claude.arguments(output: "/tmp/out").contains("--tools"))
    }
    func testAdvisorWorkerWithFakeCLI() throws {
        let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fake-claude")
        try "#!/bin/sh\ncat >/dev/null\nprintf 'Review the installer before deleting it.'\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let text = try AdvisorWorker.run(provider: .claude, metadata: "[]", question: "Explain", executableOverride: script)
        XCTAssertEqual(text, "Review the installer before deleting it.")
    }
    func testAdvisorWorkerReportsCLIError() throws {
        let root = try workspace(); defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fake-claude")
        try "#!/bin/sh\nprintf 'Sign in first' >&2\nexit 9\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        XCTAssertThrowsError(try AdvisorWorker.run(provider: .claude, metadata: "[]", question: "Explain", executableOverride: script)) { XCTAssertTrue($0.localizedDescription.contains("code 9")) }
    }
    @MainActor func testBatchQueueAndGrouping() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let store = OrbitStore()
        store.root = disk.root
        store.selected = Set(store.items.prefix(3).map(\.id)); store.queueSelected()
        XCTAssertEqual(store.queue.count, 3)
        XCTAssertTrue(store.selected.isEmpty)
        store.grouping = "Kind"
        XCTAssertTrue(store.groups.contains { $0.name == "Video" })
        store.filter = "Cleanup candidates"
        XCTAssertTrue(store.items.allSatisfy { $0.cleanupHint != nil })
    }
}
