import SwiftUI

let chartColors: [Color] = [Color(red: 0.43, green: 0.38, blue: 0.87), Color(red: 0.87, green: 0.49, blue: 0.29), Color(red: 0.27, green: 0.64, blue: 0.65), Color(red: 0.75, green: 0.42, blue: 0.62), Color(red: 0.75, green: 0.65, blue: 0.29), Color(red: 0.35, green: 0.55, blue: 0.85), Color(red: 0.48, green: 0.67, blue: 0.44)]

struct RingSlice: Shape {
    var start: Double
    var end: Double
    var inner: CGFloat
    var outer: CGFloat
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        path.addArc(center: center, radius: radius * outer, startAngle: .degrees(start - 90), endAngle: .degrees(end - 90), clockwise: false)
        path.addArc(center: center, radius: radius * inner, startAngle: .degrees(end - 90), endAngle: .degrees(start - 90), clockwise: true)
        path.closeSubpath()
        return path
    }
}

struct MapSegment: Identifiable {
    var id: String
    var node: DiskNode
    var start: Double
    var end: Double
    var depth: Int
    var color: Color
    var innerRadius: Double { 0.39 + Double(depth) * 0.20 }
    var outerRadius: Double { 0.58 + Double(depth) * 0.20 }
    var gap: Double { min(0.35, (end - start) * 0.1) }
    var shape: RingSlice {
        RingSlice(start: start + gap, end: end - gap, inner: innerRadius, outer: outerRadius)
    }
}

enum MapLayout {
    static func segments(for node: DiskNode) -> [MapSegment] {
        var result: [MapSegment] = []
        func append(_ parent: DiskNode, start: Double, span: Double, depth: Int, color: Color?) {
            guard depth < 3, parent.bytes > 0 else { return }
            var angle = start
            for (index, child) in parent.sortedChildren.enumerated() {
                let length = span * Double(child.bytes) / Double(parent.bytes)
                let tint = color ?? chartColors[index % chartColors.count]
                if length > 0.18 {
                    result.append(MapSegment(id: "\(depth)-\(child.id)", node: child, start: angle, end: angle + length, depth: depth, color: tint))
                    append(child, start: angle, span: length, depth: depth + 1, color: tint)
                }
                angle += length
            }
        }
        append(node, start: 0, span: 360, depth: 0, color: nil)
        return result
    }
    static func segment(at point: CGPoint, in size: CGSize, segments: [MapSegment]) -> MapSegment? {
        guard min(size.width, size.height) > 0 else { return nil }
        let rect = CGRect(origin: .zero, size: size)
        return segments.first { $0.shape.path(in: rect).contains(point) }
    }
}

struct MapView: View {
    let node: DiskNode
    var protectionRoot: DiskNode? = nil
    let select: (DiskNode) -> Void
    @State private var pointer: CGPoint?
    var body: some View {
        GeometryReader { geometry in
        let segments = MapLayout.segments(for: node)
        let hovered = pointer.flatMap { MapLayout.segment(at: $0, in: geometry.size, segments: segments) }
        let hover = hovered?.node
        ZStack {
            ForEach(0..<3) { depth in
                Circle().stroke(Color.primary.opacity(0.035), lineWidth: 1).padding(CGFloat(depth) * 47)
            }
            ForEach(segments) { segment in
                segment.shape
                    .fill((protectionRoot.flatMap { CleanupPolicy.protectionReason(segment.node, root: $0) } == nil ? segment.color : Color.red).opacity(hovered == nil || hovered?.id == segment.id ? 1 - Double(segment.depth) * 0.16 : 0.38))
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel("\(segment.node.name), \(sizeString(segment.node.bytes))")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { select(segment.node) }
            }
            VStack(spacing: 6) {
                Image(systemName: hover?.isDirectory == false ? "doc" : "internaldrive").font(.system(size: 17, weight: .light)).foregroundStyle(.secondary)
                Text(sizeString((hover ?? node).bytes)).font(.system(size: 21, weight: .semibold, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
                if let hover, let protectionRoot, CleanupPolicy.protectionReason(hover, root: protectionRoot) != nil {
                    Label("Protected", systemImage: "lock.fill").font(.system(size: 10)).foregroundStyle(.red)
                }
                Text(hover?.name ?? "in this folder").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
            }.frame(width: 100).allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location): pointer = location
            case .ended: pointer = nil
            }
        }
        .onTapGesture(coordinateSpace: .local) { location in
            if let segment = MapLayout.segment(at: location, in: geometry.size, segments: segments) {
                select(segment.node)
            }
        }
        .help(hover.map { "\($0.name) · \(sizeString($0.bytes))\nClick to explore" } ?? "Hover a segment for details. Click to explore.")
        .accessibilityElement(children: .contain)
        }
        .aspectRatio(1, contentMode: .fit)
        .onChange(of: node.id) { pointer = nil }
    }
}
