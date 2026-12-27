import AppKit
import SwiftUI
import QuartzCore
import CoreText

/// A concentric groove reflects a stationary light in the same direction at
/// every turn. Only the printed label and the lead-out spiral need to rotate.
enum VinylRenderer {
    static let sportOrange = CGColor(srgbRed: 0.96, green: 0.66, blue: 0.44, alpha: 1)

    /// Oversample the grooves at small sizes. Buckets keep minor layout changes
    /// from triggering a new pressing on every step of a resize.
    static func surfacePixels(diameter: CGFloat, scale: CGFloat) -> Int {
        let target = diameter * scale * 1.25
        if target <= 320 { return 320 }
        if target <= 512 { return 512 }
        if target <= 704 { return 704 }
        return 880
    }
    static let cacheLimit = 6
    private static let surfaces: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 3
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()
    private static let labels: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = cacheLimit
        cache.totalCostLimit = 6 * 1024 * 1024
        return cache
    }()
    private static func bitmap(_ n: Int) -> CGContext? {
        guard (32...2048).contains(n) else { return nil }
        return CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }
    static func ratio(_ value: Double) -> Double {
        value.isFinite ? min(0.48, max(0.22, value)) : 0.34
    }

    // Each ring samples a different groove wall. Broad cuts, tight modulation,
    // and the unmodulated bands between songs have different reflectance.
    private struct Ring {
        var body = 0.0, gloss = 0.0, edge = 0.0
    }
    private static func rings(_ label: Double, grooves: Bool, pixels: Int) -> [Ring] {
        let bands = [0.126, 0.302, 0.496, 0.657, 0.847]
        var state: UInt32 = 1200
        func noise() -> Double {
            state = state &* 1664525 &+ 1013904223
            return Double(state >> 8) / 16777216 - 0.5
        }
        var profile = [Ring]()
        let dead = label + 0.067
        var a = 0.0, b = 0.0
        for i in 0...4096 {
            let r = Double(i) / 4096
            let t = (r - dead) / (0.976 - dead)
            if i % 7 == 0 { a = noise() }
            if i % 32 == 0 { b = noise() }
            let striation = 0.19 * sin(r * 1640 + 1.3 * sin(r * 136)) + a * 0.60 + b * 0.33 + noise() * 0.16
            var ring = Ring(body: 13, gloss: 0.52)
            if grooves && t > 0 && t < 1 {
                let grain = striation + 0.06 * sin(t * 38)
                ring = Ring(body: 17 + grain * 13, gloss: 0.89 + grain * 0.96)
                for gap in bands where abs(t - gap) < 0.009 {
                    let offset = t - gap
                    if abs(offset) < 0.006 {
                        ring = Ring(body: 6.2, gloss: 0.25)
                    } else if offset > 0 {
                        ring = Ring(body: 22, gloss: 1.18, edge: 0.08)
                    }
                }
            } else if r <= dead {
                ring = Ring(body: 7, gloss: 0.23)
                if abs(r - label - 0.017) < 0.0015 { ring = Ring(body: 16, gloss: 0.54, edge: 0.23) }
                if r < label + 0.009 { ring = Ring(body: 6, gloss: 0.16, edge: 0.20) }
            } else if r > 0.974 {
                // Raised lip and a fine bevel along the outer edge.
                ring = Ring(body: 6, gloss: 0.27)
                if r > 0.981 && r < 0.993 { ring = Ring(body: 16, gloss: 0.44, edge: 0.42) }
                if r > 0.989 && r < 0.992 { ring.edge = 1 }
                if r > 0.996 { ring = Ring(body: 5, gloss: 0.06, edge: 0.16) }
            }
            profile.append(ring)
        }
        // Average subpixel cuts in radial space before sampling the disc. This
        // keeps the lead-in smooth without blurring a whole screen on the GPU.
        let width = max(1, 1700 / pixels)
        return profile.indices.map { i in
            var sample = Ring()
            let low = max(0, i-width), high = min(profile.count-1, i+width)
            let n = Double(high-low+1)
            for j in low...high {
                sample.body += profile[j].body
                sample.gloss += profile[j].gloss
                sample.edge += profile[j].edge
            }
            return Ring(body: sample.body/n, gloss: sample.gloss/n, edge: sample.edge/n)
        }
    }

    static func surface(tint: NSColor? = nil, pixels: Int = 880, labelRatio: Double = 0.34, grooves: Bool = true) -> CGImage? {
        let label = ratio(labelRatio)
        let key = "\(pixels)|\(tint?.description ?? "-")|\(label)|\(grooves)" as NSString
        if let hit = surfaces.object(forKey: key) { return hit }
        guard let ctx = bitmap(pixels), let raw = ctx.data else { return nil }
        let bytes = raw.assumingMemoryBound(to: UInt8.self)
        let color = tint?.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let red = 0.93 + color.redComponent * 2.8
        let green = 0.96 + color.greenComponent * 2.8
        let blue = 1.04 + color.blueComponent * 2.8
        let profile = rings(label, grooves: grooves, pixels: pixels)
        let radius = Double(pixels) * 0.5
        var seed: UInt32 = 331
        @inline(__always) func lobe(_ d: Double) -> Double { 1 / (1 + d * d) }
        @inline(__always) func channel(_ v: Double, _ alpha: Double) -> UInt8 {
            UInt8(min(255, max(0, v)) * alpha)
        }
        for y in 0..<pixels {
            if y % 32 == 0 && Task.isCancelled { return nil }
            let v = (Double(y) + 0.5 - radius) / radius
            for x in 0..<pixels {
                let u = (Double(x) + 0.5 - radius) / radius
                let r = sqrt(u*u + v*v)
                guard r <= 1.002 else { continue }
                let ring = profile[min(4096, Int(r * 4096))]
                let inv = 1 / max(0.1, r)
                // Long softbox and a narrow warm reflection from the opposite wall.
                let d = (0.64 * u - 0.768 * v) * inv + 0.035 * (r - 0.65)
                let q = (0.78 * u + 0.625 * v) * inv
                let keyLight = (42 * lobe(d * 5.5) + 48 * lobe((d - 0.048) * 21) + 18 * lobe((d + 0.12) * 14))
                    * (u < 0 ? 1.05 : 0.68) * (0.56 + r * 0.51)
                let bounce = (20 * lobe(q * 7) + 13 * lobe((q + 0.09) * 17)) * (u > 0 ? 1 : 0.58)
                let rim = ring.edge * (26 + (1 - u * 0.8 - v * 0.6) * 34)
                seed = seed &* 1664525 &+ 1013904223
                let grain = (Double(seed >> 24) / 255 - 0.5) * (3.2 + 0.08 * keyLight)
                let neutral = rim + grain
                let cool = keyLight * ring.gloss
                let warm = bounce * ring.gloss
                let alpha = min(1, max(0, (1 - r) * radius + 0.5))
                let index = (y * pixels + x) * 4
                bytes[index] = channel(ring.body * red + neutral + cool * 0.94 + warm * 1.08, alpha)
                bytes[index+1] = channel(ring.body * green + neutral + cool + warm, alpha)
                bytes[index+2] = channel(ring.body * blue + neutral + cool * 1.07 + warm * 0.87, alpha)
                bytes[index+3] = UInt8(alpha * 255)
            }
        }
        guard let image = ctx.makeImage() else { return nil }
        surfaces.setObject(image, forKey: key, cost: pixels * pixels * 4)
        return image
    }

    static func label(_ art: NSImage?, key: String, ratio value: Double = 0.34, grooves: Bool = true, pixels: Int = 440, sport: Bool = false) -> CGImage? {
        let ratio = ratio(value)
        let id = "\(art == nil ? (sport ? "orange-label" : "blank") : key)|\(pixels)|\(ratio)|\(grooves)" as NSString
        if let image = labels.object(forKey: id) { return image }
        guard let ctx = bitmap(pixels) else { return nil }
        let radius = Double(pixels) / 2
        let r = radius * ratio / (ratio + 0.066)
        let mid = CGPoint(x: radius, y: radius)
        func rect(_ scale: Double) -> CGRect {
            CGRect(x: radius - r*scale, y: radius - r*scale, width: r*scale*2, height: r*scale*2)
        }
        func ring(_ scale: Double, _ white: CGFloat, _ alpha: CGFloat, _ width: Double) {
            ctx.setStrokeColor(gray: white, alpha: alpha)
            ctx.setLineWidth(max(0.6, r*width))
            ctx.strokeEllipse(in: rect(scale))
        }
        if grooves {
            let spiral = CGMutablePath()
            for i in 0...720 {
                let t = Double(i) / 720, angle = t * .pi * 5.5
                let distance = r + (radius - r) * (0.32 + 0.66 * t)
                let point = CGPoint(x: mid.x + distance * cos(angle), y: mid.y + distance * sin(angle))
                if i == 0 { spiral.move(to: point) } else { spiral.addLine(to: point) }
            }
            ctx.setLineWidth(max(0.6, radius * 0.0035))
            ctx.setStrokeColor(gray: 0.64, alpha: 0.24)
            ctx.addPath(spiral); ctx.strokePath()
        }
        ctx.saveGState(); ctx.addEllipse(in: rect(1)); ctx.clip()
        if let cg = art?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let fit = 2 * r / Double(min(cg.width, cg.height))
            let w = Double(cg.width) * fit, h = Double(cg.height) * fit
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: radius-w/2, y: radius-h/2, width: w, height: h))
            ctx.setFillColor(gray: 0.90, alpha: 0.065); ctx.fill(rect(1))
        } else {
            // Original two-ink paper label for recordings without cover art.
            if sport { ctx.setFillColor(sportOrange) }
            else { ctx.setFillColor(red: 0.94, green: 0.83, blue: 0.62, alpha: 1) }
            ctx.fill(rect(1))
            if sport { ctx.setFillColor(gray: 0.075, alpha: 1) }
            else { ctx.setFillColor(red: 0.78, green: 0.245, blue: 0.115, alpha: 1) }
            ctx.fill(CGRect(x: radius-r, y: radius+r*0.15, width: r*2, height: r))
            func printLine(_ text: String, _ size: Double, _ y: Double, _ light: Bool = false) {
                let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, r*size, nil)
                let ink = sport ? sportOrange : CGColor(red: 1, green: 0.91, blue: 0.72, alpha: 1)
                let color = light ? ink : CGColor(gray: 0.12, alpha: 1)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
                let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                ctx.textPosition = CGPoint(x: radius - width/2, y: radius + y*r)
                CTLineDraw(line, ctx)
            }
            printLine("Tını", 0.46, 0.33, true)
            printLine("A     •     STEREO", 0.105, -0.43)
            printLine("33 ⅓   RPM", 0.086, -0.58)
            ring(0.91, 0.12, 0.65, 0.008)
        }
        ctx.restoreGState()
        // Fibres in the printed paper; the centre pressing and spindle hole
        // keep their physical size even when the user resizes the label.
        if let data = ctx.data {
            let p = data.assumingMemoryBound(to: UInt8.self)
            var noise: UInt32 = 45
            for i in stride(from: 0, to: pixels*pixels*4, by: 4) where p[i+3] == 255 {
                noise = noise &* 1664525 &+ 1013904223
                let n = Int(noise >> 28) - 8
                for c in 0...2 { p[i+c] = UInt8(clamping: Int(p[i+c]) + n) }
            }
        }
        ring(0.995, 0, 0.45, 0.013)
        ring(0.969, 1, 0.16, 0.006)
        ring(0.73, 0, 0.19, 0.009)
        ring(0.72, 1, 0.24, 0.007)
        let hole = 0.024 / ratio
        ring(hole * 2.75, 0, 0.16, 0.011)
        ring(hole * 2.6, 1, 0.27, 0.009)
        ring(hole, 1, 0.42, 0.018)
        ctx.setFillColor(gray: 0.035, alpha: 1); ctx.fillEllipse(in: rect(hole))
        ring(hole, 0, 0.65, 0.007)
        guard let image = ctx.makeImage() else { return nil }
        labels.setObject(image, forKey: id, cost: pixels*pixels*4)
        return image
    }
}

/// Döndürme Core Animation tarafında yapılır; uygulama süreci kare başına iş yapmaz.
final class SpinningDiscNSView: NSView {
    private let disc = CALayer()
    private var period: CFTimeInterval = 3.6
    private var spinning = false
    private var allowsMotion = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        disc.contentsGravity = .resizeAspect
        disc.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        layer?.addSublayer(disc)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmıyor") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        disc.bounds = CGRect(origin: .zero, size: bounds.size)
        disc.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        disc.contentsScale = window?.backingScaleFactor ?? 2
        // Pencereden çıkıp dönen katmanlarda animasyon düşer; durumu yeniden kur.
        if window != nil { let wanted = spinning; spinning = false; disc.removeAnimation(forKey: "spin"); disc.speed = 1; disc.timeOffset = 0; disc.beginTime = 0; apply(playing: wanted) }
    }
    func update(image: CGImage?, playing: Bool, period: CFTimeInterval, allowsMotion: Bool) {
        if disc.contents == nil || (disc.contents as! CGImage?) !== image { disc.contents = image }
        if self.period != period {
            let angle = disc.presentation()?.value(forKeyPath: "transform.rotation.z") as? Double ?? 0
            disc.removeAnimation(forKey: "spin"); disc.setValue(angle, forKeyPath: "transform.rotation.z")
            disc.speed = 1; disc.timeOffset = 0; disc.beginTime = 0; spinning = false
        }
        self.period = period; self.allowsMotion = allowsMotion
        apply(playing: playing)
    }
    private func apply(playing: Bool) {
        let shouldSpin = playing && allowsMotion
        if disc.animation(forKey: "spin") == nil, shouldSpin || spinning {
            let animation = CABasicAnimation(keyPath: "transform.rotation.z")
            let angle = disc.value(forKeyPath: "transform.rotation.z") as? Double ?? 0
            animation.fromValue = angle; animation.toValue = angle - Double.pi * 2
            animation.duration = period; animation.repeatCount = .infinity; animation.isRemovedOnCompletion = false
            // Keep the existing refresh preference when the label spins.
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            disc.add(animation, forKey: "spin")
        }
        guard shouldSpin != spinning else { return }
        spinning = shouldSpin
        if shouldSpin {
            let paused = disc.timeOffset
            disc.speed = 1; disc.timeOffset = 0; disc.beginTime = 0
            disc.beginTime = disc.convertTime(CACurrentMediaTime(), from: nil) - paused
        } else {
            let now = disc.convertTime(CACurrentMediaTime(), from: nil)
            disc.speed = 0; disc.timeOffset = now
        }
    }
}

struct SpinningDisc: NSViewRepresentable {
    var image: CGImage?
    var playing: Bool
    var period: Double = 3.6
    var allowsMotion = true
    func makeNSView(context: Context) -> SpinningDiscNSView { SpinningDiscNSView() }
    func updateNSView(_ view: SpinningDiscNSView, context: Context) {
        view.update(image: image, playing: playing, period: period, allowsMotion: allowsMotion)
    }
}

private actor PressingStudio {
    static let shared = PressingStudio()
    func render(_ finish: VinylFinishKey) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return VinylRenderer.surface(tint: finish.tint, pixels: finish.pixels, labelRatio: finish.ratio, grooves: finish.grooves)
    }
}

private struct VinylFinishKey: Equatable {
    let pixels: Int
    let tint: NSColor?
    let ratio: Double
    let grooves: Bool
}

/// Dönen plak + sabit duran ışık yansıması. Yansıma plakla birlikte dönmez; gerçek bir plakta
/// ışık kaynağı sabit olduğu için parlama yerinde kalır.
struct VinylRecord: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.artwork === rhs.artwork && lhs.artworkKey == rhs.artworkKey &&
        lhs.playing == rhs.playing && lhs.reducedMotion == rhs.reducedMotion &&
        lhs.tint == rhs.tint && lhs.period == rhs.period && lhs.shadow == rhs.shadow &&
        lhs.labelRatio == rhs.labelRatio && lhs.grooves == rhs.grooves && lhs.sport == rhs.sport
    }
    var artwork: NSImage?
    var artworkKey: String
    var playing: Bool
    var reducedMotion = false
    var tint: NSColor? = nil
    var period: Double = 3.6
    var shadow = true
    var labelRatio: Double = 0.34
    var grooves = true
    var sport = false
    @State private var pressing: CGImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            let ratio = VinylRenderer.ratio(labelRatio)
            let size = d * (ratio + 0.066)
            let pixels = VinylRenderer.surfacePixels(diameter: d, scale: displayScale)
            let finish = VinylFinishKey(pixels: pixels, tint: tint, ratio: ratio, grooves: grooves)
            ZStack {
                if let surface = pressing {
                    Image(decorative: surface, scale: 1).resizable().interpolation(.high)
                        .frame(width: d, height: d)
                        .shadow(color: .black.opacity(shadow ? 0.42 : 0), radius: d * 0.068, x: 0, y: d * 0.04)
                } else {
                    Circle().fill(Color(white: 0.065))
                }
                SpinningDisc(image: VinylRenderer.label(artwork, key: artworkKey, ratio: ratio, grooves: grooves,
                                                       pixels: pixels == 880 ? 440 : Int(ceil(Double(pixels) * (ratio + 0.066))), sport: sport),
                             playing: playing, period: period, allowsMotion: !reducedMotion)
                    .frame(width: size, height: size)
            }
            .task(id: finish) {
                if let result = await PressingStudio.shared.render(finish), !Task.isCancelled {
                    pressing = result
                }
            }
            .frame(width: d, height: d)
            .frame(width: g.size.width, height: g.size.height)
        }.accessibilityHidden(true)
    }
}
