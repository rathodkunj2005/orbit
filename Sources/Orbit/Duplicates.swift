import Foundation
import CryptoKit

enum DuplicateFinder {
    static func find(_ files: [DiskNode]) throws -> [[DiskNode]] {
        let bySize = Dictionary(grouping: files.filter { !$0.isDirectory && $0.bytes > 0 }, by: \.bytes)
        var matches: [[DiskNode]] = []
        for candidates in bySize.values where candidates.count > 1 {
            var byHash: [String: [DiskNode]] = [:]
            var identities = Set<String>()
            for node in candidates {
                try Task.checkCancellation()
                let attrs = try FileManager.default.attributesOfItem(atPath: node.id)
                guard attrs[.type] as? FileAttributeType == .typeRegular else { continue }
                let identity = "\(attrs[.systemNumber] ?? ""):\(attrs[.systemFileNumber] ?? "")"
                guard identities.insert(identity).inserted else { continue }
                let handle = try FileHandle(forReadingFrom: node.url)
                var hash = SHA256()
                do {
                    while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                        try Task.checkCancellation()
                        hash.update(data: data)
                    }
                    try handle.close()
                } catch { try? handle.close(); throw error }
                let after = try FileManager.default.attributesOfItem(atPath: node.id)
                guard after[.modificationDate] as? Date == node.modified,
                      (after[.size] as? NSNumber)?.int64Value == node.bytes,
                      (after[.systemFileNumber] as? NSNumber)?.uint64Value == (attrs[.systemFileNumber] as? NSNumber)?.uint64Value else { continue }
                let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
                byHash[digest, default: []].append(node)
            }
            matches += byHash.values.filter { $0.count > 1 }
        }
        return matches.sorted { $0[0].bytes * Int64($0.count - 1) > $1[0].bytes * Int64($1.count - 1) }
    }
}
