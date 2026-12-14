import AppKit

let destination = CommandLine.arguments[1]
let image = NSImage(size: NSSize(width: 1024, height: 1024))
image.lockFocus()
NSColor(calibratedRed: 0.14, green: 0.13, blue: 0.22, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 32, y: 32, width: 960, height: 960), xRadius: 218, yRadius: 218).fill()
let colors: [NSColor] = [
    NSColor(calibratedRed: 0.54, green: 0.47, blue: 0.96, alpha: 1),
    NSColor(calibratedRed: 0.94, green: 0.57, blue: 0.34, alpha: 1),
    NSColor(calibratedRed: 0.30, green: 0.73, blue: 0.72, alpha: 1),
    NSColor(calibratedRed: 0.85, green: 0.50, blue: 0.72, alpha: 1)
]
for (index, span) in [(0, 152.0), (1, 80.0), (2, 66.0), (3, 50.0)] {
    let starts = [90.0, 246.0, 330.0, 400.0]
    let path = NSBezierPath()
    path.appendArc(withCenter: NSPoint(x: 512, y: 512), radius: 294, startAngle: starts[index], endAngle: starts[index] + span)
    path.lineWidth = 116
    path.lineCapStyle = .butt
    colors[index].setStroke(); path.stroke()
    let outer = NSBezierPath()
    outer.appendArc(withCenter: NSPoint(x: 512, y: 512), radius: 393, startAngle: starts[index], endAngle: starts[index] + span)
    outer.lineWidth = 61
    colors[index].withAlphaComponent(0.55).setStroke(); outer.stroke()
}
NSColor.white.withAlphaComponent(0.92).setFill()
NSBezierPath(ovalIn: NSRect(x: 474, y: 474, width: 76, height: 76)).fill()
image.unlockFocus()
let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: destination))
