import AppKit

let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let iconset = destination.appendingPathComponent("Tini.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for side in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = side * scale
        let image = NSImage(size: NSSize(width: px, height: px))
        image.lockFocus()
        let factor = CGFloat(px) / 1024
        NSGraphicsContext.current?.imageInterpolation = .high
        let transform = NSAffineTransform(); transform.scale(by: factor); transform.concat()
        NSColor(srgbRed: 0.95, green: 0.93, blue: 0.87, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 50, y: 50, width: 924, height: 924), xRadius: 210, yRadius: 210).fill()
        NSColor(white: 0.075, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 166, y: 166, width: 692, height: 692)).fill()
        for i in 0..<30 {
            let inset = CGFloat(183 + i * 7)
            NSColor(white: i % 4 == 0 ? 0.22 : 0.15, alpha: 1).setStroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)); ring.lineWidth = 1.8; ring.stroke()
        }
        NSColor(srgbRed: 0.78, green: 0.30, blue: 0.15, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 389, y: 389, width: 246, height: 246)).fill()
        NSColor(srgbRed: 0.95, green: 0.93, blue: 0.87, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 497, y: 497, width: 30, height: 30)).fill()
        image.unlockFocus()
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        let suffix = scale == 2 ? "@2x" : ""
        try bitmap.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent("icon_\(side)x\(side)\(suffix).png"))
    }
}
let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", destination.appendingPathComponent("Tini.icns").path]
try task.run(); task.waitUntilExit()
guard task.terminationStatus == 0 else { fatalError("Icon generation failed") }
try FileManager.default.removeItem(at: iconset)
