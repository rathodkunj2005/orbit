import XCTest
import SwiftUI
@testable import Orbit

final class MapTests: XCTestCase {
    func point(angle: Double, radius: Double, size: CGSize) -> CGPoint {
        let theta = (angle - 90) * .pi / 180
        let scale = min(size.width, size.height) / 2
        return CGPoint(x: size.width / 2 + cos(theta) * radius * scale,
                       y: size.height / 2 + sin(theta) * radius * scale)
    }
    func testEachVisibleSegmentHasItsOwnHoverTarget() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let segments = MapLayout.segments(for: disk.root)
        XCTAssertGreaterThan(segments.count, 3)
        for size in [CGSize(width: 290, height: 290), CGSize(width: 510, height: 240)] {
            for segment in segments {
                let location = point(angle: (segment.start + segment.end) / 2,
                                     radius: (segment.innerRadius + segment.outerRadius) / 2, size: size)
                XCTAssertTrue(segment.shape.path(in: CGRect(origin: .zero, size: size)).contains(location))
                XCTAssertEqual(MapLayout.segment(at: location, in: size, segments: segments)?.id, segment.id)
            }
        }
    }
    func testMovingAroundOneRingChangesHoveredItem() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let segments = MapLayout.segments(for: disk.root)
        let size = CGSize(width: 300, height: 300)
        let roots = segments.filter { $0.depth == 0 }
        let hoveredIDs = roots.compactMap { segment in
            MapLayout.segment(at: point(angle: (segment.start + segment.end) / 2, radius: 0.48, size: size), in: size, segments: segments)?.id
        }
        XCTAssertEqual(Set(hoveredIDs).count, disk.root.children.count)
    }
    func testNestedRingDoesNotResolveToParent() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let segments = MapLayout.segments(for: disk.root)
        let child = try XCTUnwrap(segments.first { $0.depth == 1 })
        let size = CGSize(width: 300, height: 300)
        let angle = (child.start + child.end) / 2
        let outer = try XCTUnwrap(MapLayout.segment(at: point(angle: angle, radius: 0.68, size: size), in: size, segments: segments))
        let inner = try XCTUnwrap(MapLayout.segment(at: point(angle: angle, radius: 0.48, size: size), in: size, segments: segments))
        XCTAssertEqual(outer.node.id, child.node.id)
        XCTAssertNotEqual(outer.id, inner.id)
    }
    func testHoleWhitespaceAndRingGapsAreNotHoverTargets() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let segments = MapLayout.segments(for: disk.root)
        let size = CGSize(width: 300, height: 300)
        let emptyPoints = [CGPoint(x: 150, y: 150), CGPoint.zero, CGPoint(x: 299, y: 299), point(angle: 45, radius: 0.585, size: size), point(angle: 0, radius: 0.48, size: size), point(angle: 359.99, radius: 0.48, size: size)]
        for location in emptyPoints {
            XCTAssertNil(MapLayout.segment(at: location, in: size, segments: segments), "\(location)")
        }
        XCTAssertNil(MapLayout.segment(at: .zero, in: .zero, segments: segments))
    }
    func testHoverReturnsCorrectFileNamesAndSizesAtKnownPositions() throws {
        let disk = try TestDisk(); defer { disk.remove() }
        let segments = MapLayout.segments(for: disk.root)
        let size = CGSize(width: 340, height: 270)
        for (angle, name, bytes) in [(45.0, "movie.mov", Int64(1024)), (280.0, "source.swift", 100), (315.0, "installer.dmg", 200), (350.0, "readme.md", 50)] {
            let segment = try XCTUnwrap(MapLayout.segment(at: point(angle: angle, radius: 0.68, size: size), in: size, segments: segments))
            XCTAssertEqual(segment.node.name, name)
            XCTAssertEqual(segment.node.bytes, bytes)
            XCTAssertFalse(segment.node.isDirectory)
        }
    }
}
