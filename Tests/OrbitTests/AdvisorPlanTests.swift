import XCTest
@testable import Orbit

final class AdvisorPlanTests: XCTestCase {
    func testPlannerMapsOnlyKnownIDsToNativeActions() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let file = try XCTUnwrap(disk.root.files.first)
        let response = "{\"summary\":\"Review this item\",\"recommendations\":[{\"id\":\"\(file.advisorID)\",\"action\":\"queue\",\"reason\":\"User requested review\"}]}"
        let plan = try AdvisorPlan.parse(response, allowed: disk.root.files)
        XCTAssertEqual(plan.chosenNodes(ids: [file.advisorID], from: disk.root.files), [file])
        XCTAssertTrue(plan.chosenNodes(ids: [], from: disk.root.files).isEmpty)
    }
    func testUnknownIDsAndActionsCannotSelectFiles() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        XCTAssertThrowsError(try AdvisorPlan.parse("{\"summary\":\"bad\",\"recommendations\":[{\"id\":\"invented\",\"action\":\"queue\",\"reason\":\"bad\"}]}", allowed: disk.root.files))
        let file = try XCTUnwrap(disk.root.files.first)
        XCTAssertThrowsError(try AdvisorPlan.parse("{\"summary\":\"bad\",\"recommendations\":[{\"id\":\"\(file.advisorID)\",\"action\":\"execute_shell\",\"reason\":\"bad\"}]}", allowed: disk.root.files))
    }
    func testKeepRecommendationsCannotBeQueued() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let file = try XCTUnwrap(disk.root.files.first)
        let plan = AdvisorPlan(summary: "Keep", recommendations: [AdvisorRecommendation(id: file.advisorID, action: .keep, reason: "Personal work")])
        XCTAssertTrue(plan.chosenNodes(ids: [file.advisorID], from: disk.root.files).isEmpty)
    }
    @MainActor func testChosenAIItemsBecomeBrowserSelectionAndReviewQueue() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let store = OrbitStore(); store.root = disk.root
        let file = try XCTUnwrap(disk.root.files.first)
        store.selectAdvisorItems([file])
        XCTAssertEqual(store.items, [file])
        XCTAssertEqual(store.selected, [file.id])
        try store.queueAdvisorItems([file])
        XCTAssertEqual(store.queue, [file])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.id), "Planning and queueing must not delete")
    }
    @MainActor func testChangedFilesAreRejectedBeforeAIQueueing() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let store = OrbitStore(); store.root = disk.root
        let file = try XCTUnwrap(disk.root.files.first)
        try Data(repeating: 1, count: 9000).write(to: file.url)
        XCTAssertThrowsError(try store.queueAdvisorItems([file]))
        XCTAssertTrue(store.queue.isEmpty)
    }
    @MainActor func testProtectedRootCannotBeQueuedByPlanner() throws {
        let store = OrbitStore()
        XCTAssertThrowsError(try store.queueAdvisorItems([store.root]))
        XCTAssertTrue(store.queue.isEmpty)
    }
}
