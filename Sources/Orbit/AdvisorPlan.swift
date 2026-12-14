import Foundation
import CryptoKit

extension DiskNode {
    var advisorID: String { SHA256.hash(data: Data(id.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }
}

enum AdvisorAction: String, Codable { case queue, inspect, keep }
struct AdvisorRecommendation: Codable, Identifiable {
    let id: String
    let action: AdvisorAction
    let reason: String
}
struct AdvisorPlan: Codable {
    let summary: String
    let recommendations: [AdvisorRecommendation]
    static func parse(_ text: String, allowed: [DiskNode]) throws -> AdvisorPlan {
        var json = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```") {
            var lines = json.components(separatedBy: .newlines)
            lines.removeFirst()
            if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
            json = lines.joined(separator: "\n")
        }
        let plan = try JSONDecoder().decode(AdvisorPlan.self, from: Data(json.utf8))
        let known = Set(allowed.map(\.advisorID))
        var seen = Set<String>()
        guard plan.recommendations.count <= 100 else { throw ScheduleError.message("The advisor returned too many recommendations.") }
        for recommendation in plan.recommendations {
            guard known.contains(recommendation.id), seen.insert(recommendation.id).inserted,
                  recommendation.reason.count <= 2000 else { throw ScheduleError.message("The advisor returned an unknown or repeated item. No actions were applied.") }
        }
        return plan
    }
    func chosenNodes(ids: Set<String>, from nodes: [DiskNode]) -> [DiskNode] {
        let queueable = Set(recommendations.filter { $0.action != .keep && ids.contains($0.id) }.map(\.id))
        return nodes.filter { queueable.contains($0.advisorID) }
    }
}
