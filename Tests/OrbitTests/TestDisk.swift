import Foundation
@testable import Orbit

struct TestDisk {
    let url: URL
    let root: DiskNode
    init() throws {
        url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/test-disk-\(UUID())")
        let entries = [("project/movie.mov", 1024), ("project/source.swift", 100), ("downloads/installer.dmg", 200), ("notes/readme.md", 50)]
        for (name, size) in entries {
            let path = url.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: size).write(to: path)
        }
        root = try DiskScanner.scan(url).root
    }
    func remove() { try? FileManager.default.removeItem(at: url) }
}
