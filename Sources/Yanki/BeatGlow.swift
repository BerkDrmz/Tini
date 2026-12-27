import AppKit
import SwiftUI
import QuartzCore
import YankiCore

enum GlowMotion: Int, CaseIterable {
    case pulse, audio, steady
    var title: String { ["Tahmini Ritim", "Gerçek Ritim", "Sabit"][rawValue] }
    var detail: String {
        switch self {
        case .pulse: return "Ses kaydetmez, mor kayıt işareti çıkmaz. Tempo Deezer kataloğundan (şarkı adı ve sanatçı gönderilir), tür Apple'dan, nakarat ve ara müzik zamanlı sözlerden tahmin edilir. Gerçek vuruş analizi değildir."
        case .audio: return "Çalan uygulamanın baslarını, tizlerini ve yeni vuruşlarını izler. Baslar yansımayı, tizler ışığın parlaklığını değiştirir. macOS erişim göstergesi görünür."
        case .steady: return "Ses erişimi istemez; albüm renklerinde sabit ışık gösterir."
        }
    }
}

enum GlowPlaybackMode: String {
    case hidden, steady, audio, pulse
    init(enabled: Bool, playing: Bool, locked: Bool, motion: GlowMotion, audioRunning: Bool) {
        if !enabled || !playing || !locked { self = .hidden }
        else if motion == .pulse { self = .pulse }
        else { self = motion == .audio && audioRunning ? .audio : .steady }
    }
}

/// Audio-driven light source and soft reflection. No free-running color rotation.
/// Geometry and travel are driven by captured frequency levels; silence fades out.
final class BeatGlowNSView: NSView {
    struct Settings: Equatable {
        var style = GlowStyle.rim
        var thickness = 0.35
        var brightness = 0.6
        var colors: [NSColor] = [.systemPink, .systemOrange]
        var reducedMotion = false
        var cornerRadius: CGFloat = 12
        /// Kamera çentiğinin alanı (görünüm koordinatlarında, üstte). Işık çentiğin içinden geçmez, altından dolaşır.
        var notch: CGRect? = nil
        var outlineRadius: CGFloat { notch == nil ? cornerRadius : GlowOutline.displayRadius(notch: notch) }
    }
    private var settings = Settings()
    private var level: CGFloat = 0
    private var presence: CGFloat = 0
    private var built: (Settings, CGSize)?
    private var bass: CGFloat = 0
    private var detail: CGFloat = 0
    private var phase: CGFloat = 0
    private var impact: CGFloat = 0
    private var flowGradients: [CAGradientLayer] = []
    private var strips: [RimStrip] = []
    private var lastRim: (travel: CGFloat, source: Float, spill: Float)?
    private let root = CALayer()
    private var haloLayers: [CALayer] = []
    private var cornerLayers: [CAGradientLayer] = []
    private var sideLines: [CALayer] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.addSublayer(root); root.opacity = 0
        root.actions = ["bounds": NSNull(), "position": NSNull()]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmıyor") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); rebuildIfNeeded() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); built = nil; rebuildIfNeeded() }

    func configure(_ new: Settings) {
        guard new != settings else { return }
        var geometry = settings
        geometry.brightness = new.brightness
        geometry.reducedMotion = new.reducedMotion
        settings = new
        if geometry == new, built != nil {
            built?.0 = new
            applyLevel()
        } else {
            rebuildIfNeeded()
        }
    }
    /// level: anlık vuruş şiddeti (0…1). presence: müziğin varlığı; sessizlikte 0'a iner.
    func setLevel(_ level: CGFloat, presence: CGFloat, bass: CGFloat = 0, detail: CGFloat = 0, phase: CGFloat = 0, impact: CGFloat = 0) {
        self.level = min(1, max(0, level)); self.presence = min(1, max(0, presence))
        self.bass = bass; self.detail = detail; self.phase = phase; self.impact = impact
        applyLevel()
    }

    // MARK: Katmanlar
    private var unit: CGFloat { max(bounds.width, 1) / 100 }
    private var baseLine: CGFloat { unit * (0.16 + 0.68 * settings.thickness) }

    private func rebuildIfNeeded() {
        guard bounds.width > 4, bounds.height > 4 else { return }
        let signature = (settings, bounds.size)
        if let built, built.0 == signature.0, built.1 == signature.1 { return }
        built = signature
        CATransaction.begin(); CATransaction.setDisableActions(true)
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        root.frame = bounds
        haloLayers = []; cornerLayers = []; sideLines = []
        flowGradients = []; strips = []; lastRim = nil
        switch settings.style {
        case .rim: buildRim()
        case .edges: buildEdges()
        case .corners: buildCorners()
        case .sides: buildSides()
        }
        applyLevel()
        CATransaction.commit()
    }
    // Lift dark cover pigments once when baking the maps. Keep neutral covers neutral.
    private var lightColors: [NSColor] {
        (settings.colors.isEmpty ? [NSColor.white] : settings.colors).map { color in
            let rgb = color.usingColorSpace(.sRGB) ?? .white
            let value = rgb.brightnessComponent
            let saturation = rgb.saturationComponent
            return NSColor(hue: rgb.hueComponent,
                           saturation: min(1, saturation * (1.30 - 0.30 * saturation)),
                           brightness: 0.78 + 0.22 * value, alpha: 1).usingColorSpace(.sRGB) ?? rgb
        }
    }
    private var palette: [CGColor] { lightColors.map { $0.cgColor } }

    /// Konik gradyan, kenar maskesini taşıyan bir kabın içindedir. Renk akışı gradyanın yönünü
    /// (endPoint) her karede değiştirmek yerine iç katmanı döndürür: gradyan bir kez çizilir, her karede
    /// yalnızca birleştirilir (tam ekran yeniden çizim yok). Döndükçe köşeler açılmasın diye kare,
    /// ekran köşegeni kadar büyüktür.
    private func conic(colors: [CGColor], locations: [NSNumber]) -> CALayer {
        let side = hypot(bounds.width, bounds.height) * 1.02
        let container = CALayer()
        container.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        let gradient = CAGradientLayer(); gradient.type = .conic
        gradient.frame = container.bounds
        gradient.colors = colors; gradient.locations = locations
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5); gradient.endPoint = CGPoint(x: 0.5, y: 0)
        gradient.actions = ["transform": NSNull()]
        container.addSublayer(gradient)
        flowGradients.append(gradient)
        return container
    }
    /// Yumuşak kenar maskesi: düşük çözünürlükte bir kez çizilir, sonra yalnızca ölçeklenir.
    private func softRimMask(width: CGFloat, in gradient: CALayer) -> CALayer {
        let scale: CGFloat = 0.25
        let w = max(8, Int(bounds.width * scale)), h = max(8, Int(bounds.height * scale))
        let mask = CALayer()
        mask.frame = CGRect(x: -gradient.frame.minX, y: -gradient.frame.minY, width: bounds.width, height: bounds.height)
        if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            let steps = 14
            // Görünüm koordinatları (y aşağı) → bitmap (y yukarı); çentik varsa kenar çentiğin altından dolaşır.
            var flip = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: 0, ty: CGFloat(h))
            let outline = GlowOutline.path(rect: bounds, cornerRadius: settings.outlineRadius, notch: settings.notch).copy(using: &flip)
            for i in 0..<steps {
                let t = CGFloat(i) / CGFloat(steps - 1)
                let line = width * scale * (1 - t) * 2 + 1
                ctx.setStrokeColor(NSColor(white: 1, alpha: 0.05 + 0.10 * t * t).cgColor)
                ctx.setLineWidth(line)
                if let outline { ctx.addPath(outline); ctx.strokePath() } else { ctx.stroke(CGRect(x: 0, y: 0, width: w, height: h)) }
            }
            mask.contents = ctx.makeImage()
        }
        mask.contentsGravity = .resize; mask.magnificationFilter = .linear
        return mask
    }

    // The same two periods are sampled by all four edges. Travel is in screen
    // points along the perimeter, so corners no longer accelerate like a sweep
    // from the centre of the screen. Only the source rectangles move.
    private struct RimStrip {
        let layer: CALayer
        let start: CGFloat
        let span: CGFloat
        let vertical: Bool
        let reversed: Bool
        let diffuse: Bool

        func move(to phase: CGFloat) {
            let offset = start - phase
            let fraction = (offset - floor(offset)) * 0.5
            let origin = reversed ? 1 - fraction - span : fraction
            let sample = vertical ? CGRect(x: 0, y: origin, width: 1, height: span)
                                  : CGRect(x: origin, y: 0, width: span, height: 1)
            layer.contentsRect = sample
        }
    }

    // The emitter has a pale hot spot; light scattered by the glass retains
    // the album colours. The darker return keeps the trail visible on black.
    private func lightMap(vertical: Bool, reversed: Bool, diffuse: Bool) -> CGImage? {
        let length = 2048
        let w = vertical ? 2 : length, h = vertical ? length : 2
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let colors = lightColors
        var stops: [CGColor] = [], locations: [CGFloat] = []
        func stop(_ x: CGFloat, _ alpha: CGFloat, _ white: CGFloat = 0) {
            let progress = x > 0.68 ? (1 - x) / 0.32 : (x - 0.04) / 0.56
            let f = min(1, max(0, progress)) * CGFloat(colors.count - 1)
            let i = Int(f), j = min(i + 1, colors.count - 1)
            let ink = colors[i].blended(withFraction: f - CGFloat(i), of: colors[j]) ?? colors[i]
            let lit = ink.blended(withFraction: diffuse ? 0 : white, of: .white) ?? ink
            locations.append(x); stops.append(lit.withAlphaComponent(alpha).cgColor)
        }
        stop(0, 0.135)
        stop(0.08, 0.24)
        stop(0.18, 0.49, 0.05)
        stop(0.29, 0.81, 0.10)
        stop(0.39, 0.89, 0.18)
        stop(0.46, 0.96, 0.27)
        stop(0.481, 0.99, 0.47)
        stop(0.49, 1, 0.86)
        stop(0.499, 0.99, 0.53)
        stop(0.515, 0.95, 0.31)
        stop(0.56, 0.85, 0.10)
        stop(0.61, 0.45, 0.04)
        stop(0.68, 0.19)
        stop(0.82, 0.105)
        stop(1, 0.135)
        guard let gradient = CGGradient(colorsSpace: space, colors: stops as CFArray, locations: locations) else { return nil }
        for period in 0...1 {
            let a = CGFloat(period * length / 2), b = a + CGFloat(length / 2)
            let start = vertical ? CGPoint(x: 0, y: CGFloat(h) - a) : CGPoint(x: a, y: 0)
            let end = vertical ? CGPoint(x: 0, y: CGFloat(h) - b) : CGPoint(x: b, y: 0)
            ctx.drawLinearGradient(gradient, start: reversed ? end : start, end: reversed ? start : end, options: [])
        }
        return ctx.makeImage()
    }

    // Bake the narrow source and the broad reflection separately, once per
    // layout. Clip to the inside of the glass, including the camera cut-out.
    private func stripMask(frame: CGRect, outline: CGPath, reach: CGFloat, diffuse: Bool) -> CALayer? {
        let scale: CGFloat = diffuse ? 1 : (window?.backingScaleFactor ?? 2)
        let w = max(1, Int(ceil(frame.width * scale))), h = max(1, Int(ceil(frame.height * scale)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: CGFloat(w) / frame.width, y: -CGFloat(h) / frame.height)
        ctx.translateBy(x: -frame.minX, y: -frame.minY)
        ctx.addPath(outline); ctx.clip()
        ctx.setLineJoin(.round)
        ctx.setBlendMode(.copy)
        let steps = diffuse ? 36 : 10
        for index in stride(from: steps, through: 1, by: -1) {
            let t = CGFloat(index) / CGFloat(steps)
            let r = diffuse ? reach * t * t : max(0.75, baseLine * 0.56) * t
            let opacity = diffuse ? 0.43 * exp(-8 * t * t) + 0.57 * exp(-3.45 * t * t) : 1 - 0.95 * pow(t, 4)
            ctx.setStrokeColor(gray: 1, alpha: opacity)
            ctx.setLineWidth(r * 2)
            ctx.addPath(outline); ctx.strokePath()
        }
        let mask = CALayer()
        mask.frame = CGRect(origin: .zero, size: frame.size)
        mask.contents = Self.compactRimMask(ctx) ?? ctx.makeImage()
        return mask
    }

    // Painting directly in A8 rounds antialiased edges differently. Extract the
    // original RGBA coverage once at layout time. CALayer only samples its alpha.
    static func compactRimMask(_ rgba: CGContext) -> CGImage? {
        guard rgba.bitsPerPixel == 32, rgba.alphaInfo == .premultipliedLast,
              rgba.bitmapInfo.intersection(.byteOrderMask) == .byteOrder32Big,
              let src = rgba.data,
              let alpha = CGContext(data: nil, width: rgba.width, height: rgba.height,
                                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let dst = alpha.data else { return nil }
        let width = rgba.width
        for y in 0..<rgba.height {
            let row = src.advanced(by: y * rgba.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            let output = dst.advanced(by: y * alpha.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width { output[x] = row[4 * x + 3] }
        }
        return alpha.makeImage()
    }

    private func buildRim() {
        let w = bounds.width, h = bounds.height
        let reach = min(h * 0.24, max(8, unit * 2.8 + baseLine * 7))
        let outline = GlowOutline.path(rect: bounds, cornerRadius: settings.outlineRadius, notch: settings.notch)
        for diffuse in [true, false] {
            let width = ceil(diffuse ? reach : max(2, baseLine))
            // Integral tile boundaries prevent a translucent hairline at a
            // fractional Air safe-area inset (33.5 pt on the 15-inch panel).
            let bottom = min(floor(h / 3), max(width, ceil(settings.outlineRadius + 1)))
            let top = min(floor(h / 2), max(bottom, ceil(settings.notch?.maxY ?? 0) + width))
            let side = h - top - bottom
            let frames = [
                CGRect(x: 0, y: 0, width: w, height: top),
                CGRect(x: w - width, y: top, width: width, height: side),
                CGRect(x: 0, y: h - bottom, width: w, height: bottom),
                CGRect(x: 0, y: top, width: width, height: side)
            ]
            // Both maps meet at precisely the same colour at every tile seam.
            let perimeter = 2 * (w + h)
            let distance: [CGFloat] = [-top, w + top, w + h - bottom, 2 * w + h + bottom, perimeter - top]
            for (i, frame) in frames.enumerated() {
                let vertical = i % 2 == 1, reversed = i >= 2
                guard let texture = lightMap(vertical: vertical, reversed: reversed, diffuse: diffuse),
                      let mask = stripMask(frame: frame, outline: outline, reach: reach, diffuse: diffuse) else { continue }
                let light = CALayer()
                light.frame = frame; light.contents = texture; light.mask = mask
                light.name = diffuse ? "rim.spill" : "rim.filament"
                let strip = RimStrip(layer: light, start: distance[i] / perimeter,
                                     span: (distance[i + 1] - distance[i]) / (2 * perimeter),
                                     vertical: vertical, reversed: reversed, diffuse: diffuse)
                root.addSublayer(light)
                strips.append(strip)
            }
        }
    }

    private func illuminateRim(level: CGFloat, brightness: CGFloat) {
        let travel = settings.reducedMotion || !phase.isFinite ? 0 : phase - floor(phase)
        let hit = settings.reducedMotion ? 0 : impact
        let low = settings.reducedMotion ? 0 : bass
        let high = settings.reducedMotion ? 0 : detail
        let source = Float(min(1, brightness * (0.93 + 0.25 * level + 0.17 * high + 0.25 * hit)))
        let spill = Float(min(1, brightness * (0.64 + 0.36 * level + 0.24 * low + 0.22 * hit)))
        let moved = lastRim?.travel != travel
        let sourceChanged = lastRim?.source != source
        let spillChanged = lastRim?.spill != spill
        for strip in strips {
            if moved { strip.move(to: travel) }
            if strip.diffuse ? spillChanged : sourceChanged {
                strip.layer.opacity = strip.diffuse ? spill : source
            }
        }
        lastRim = (travel, source, spill)
    }

    private func buildEdges() {
        var colors = palette; colors.append(colors[0])
        let locations = (0..<colors.count).map { NSNumber(value: Double($0) / Double(colors.count - 1)) }
        let glow = conic(colors: colors, locations: locations)
        glow.mask = softRimMask(width: unit * (1.6 + 3.4 * settings.thickness), in: glow)
        root.addSublayer(glow); haloLayers = [glow]
    }
    private func buildCorners() {
        let colors = palette
        let radius = min(bounds.width, bounds.height) * (0.26 + 0.3 * settings.thickness)
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: bounds.width, y: 0), CGPoint(x: bounds.width, y: bounds.height), CGPoint(x: 0, y: bounds.height)]
        for (i, corner) in corners.enumerated() {
            let color = colors[i % colors.count]
            let layer = CAGradientLayer(); layer.type = .radial
            layer.frame = CGRect(x: corner.x - radius, y: corner.y - radius, width: radius * 2, height: radius * 2)
            layer.startPoint = CGPoint(x: 0.5, y: 0.5); layer.endPoint = CGPoint(x: 1, y: 1)
            layer.colors = [color, color.copy(alpha: 0.45) ?? color, color.copy(alpha: 0) ?? color]
            layer.locations = [0, 0.38, 1]
            root.addSublayer(layer); cornerLayers.append(layer)
        }
    }
    private func buildSides() {
        var colors = palette; if colors.count == 1 { colors.append(colors[0]) }
        for left in [true, false] {
            let haloWidth = unit * (1.6 + 2.8 * settings.thickness)
            let halo = CAGradientLayer()
            halo.frame = CGRect(x: left ? 0 : bounds.width - haloWidth, y: 0, width: haloWidth, height: bounds.height)
            halo.colors = left ? colors : colors.reversed(); halo.startPoint = CGPoint(x: 0.5, y: 0); halo.endPoint = CGPoint(x: 0.5, y: 1)
            let fade = CAGradientLayer(); fade.frame = halo.bounds
            fade.startPoint = CGPoint(x: left ? 0 : 1, y: 0.5); fade.endPoint = CGPoint(x: left ? 1 : 0, y: 0.5)
            fade.colors = [NSColor(white: 1, alpha: 0.55).cgColor, NSColor(white: 1, alpha: 0.16).cgColor, NSColor.clear.cgColor]; fade.locations = [0, 0.35, 1]
            let vertical = CAGradientLayer(); vertical.frame = halo.bounds
            vertical.colors = [NSColor.clear.cgColor, NSColor.white.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]; vertical.locations = [0, 0.14, 0.86, 1]
            fade.mask = vertical; halo.mask = fade
            root.addSublayer(halo); haloLayers.append(halo)

            let line = CAGradientLayer()
            let width = max(2, baseLine * 0.75)
            line.frame = CGRect(x: left ? 0 : bounds.width - width, y: 0, width: width, height: bounds.height)
            line.colors = left ? colors : colors.reversed(); line.startPoint = CGPoint(x: 0.5, y: 0); line.endPoint = CGPoint(x: 0.5, y: 1)
            let ends = CAGradientLayer(); ends.frame = line.bounds
            ends.colors = [NSColor.clear.cgColor, NSColor.white.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]; ends.locations = [0, 0.12, 0.88, 1]
            line.mask = ends
            root.addSublayer(line); sideLines.append(line)
        }
    }

    private func applyLevel() {
        let g = settings.reducedMotion ? min(level, 0.22) : level
        let bright = CGFloat(0.25 + 0.75 * settings.brightness)
        CATransaction.begin()
        // The envelope already supplies attack/release; implicit fades would delay the beat.
        CATransaction.setDisableActions(true)
        root.opacity = Float(min(1, presence))
        switch settings.style {
        case .rim:
            illuminateRim(level: g, brightness: bright)
        case .edges:
            let turn = (settings.reducedMotion ? 0 : phase) * 2 * .pi
            for gradient in flowGradients { gradient.setAffineTransform(CGAffineTransform(rotationAngle: turn)) }
            haloLayers.first?.opacity = Float(min(1, (0.42 + 0.58 * g) * bright))
        case .corners:
            for (i, layer) in cornerLayers.enumerated() {
                let frequency = i % 2 == 0 ? bass : detail
                layer.opacity = Float(min(1, (0.36 + 0.47 * g + frequency * 0.17) * bright))
                let scale = 0.85 + 0.3 * g
                layer.transform = CATransform3DMakeScale(scale, scale, 1)
            }
        case .sides:
            haloLayers.forEach { $0.opacity = Float(min(1, (0.4 + 0.6 * g) * bright)) }
            sideLines.forEach { $0.opacity = Float(bright * (0.6 + g * 0.4)); $0.transform = CATransform3DMakeScale(1 + g * 0.65, 1, 1) }
        }
        CATransaction.commit()
    }

}

/// Spectral flux detects new attacks; sustained loudness cannot continually retrigger a beat.
struct BeatEnvelope {
    private(set) var level: CGFloat = 0
    private(set) var presence: CGFloat = 0
    private(set) var bass: CGFloat = 0
    private(set) var detail: CGFloat = 0
    private(set) var impact: CGFloat = 0
    private(set) var phase: CGFloat = 0
    private(set) var beatCount = 0
    private var previousBands = [Float](repeating: 0, count: 24)
    private var fluxAverage: CGFloat = 0
    private var lastTime: TimeInterval?
    private var lastOnset: TimeInterval = -10
    mutating func update(_ levels: AudioLevels, at time: TimeInterval = CACurrentMediaTime()) {
        let dt = CGFloat(min(0.1, max(0.001, time - (lastTime ?? (time - 1.0 / 30)))))
        lastTime = time
        func bounded(_ value: Float) -> CGFloat { value.isFinite ? CGFloat(min(1, max(0, value))) : 0 }
        let energy = bounded(levels.energy), low = bounded(levels.bass)
        let bands = (0..<24).map { $0 < levels.bands.count ? Float(bounded(levels.bands[$0])) : 0 }
        let flux = CGFloat(zip(bands, previousBands).reduce(Float(0)) { $0 + max(0, $1.0 - $1.1) }) / 24
        previousBands = bands
        let audible = energy > 0.004 || low > 0.006
        impact *= exp(-dt / 0.18)
        if audible, flux > max(0.018, fluxAverage * 1.75), time - lastOnset > 0.14 {
            impact = min(1, 0.35 + flux * 4); lastOnset = time; beatCount += 1
        }
        fluxAverage += (flux - fluxAverage) * (1 - exp(-dt / 0.45))
        bass += (low - bass) * (1 - exp(-dt / 0.09))
        let highs = CGFloat(bands.suffix(10).reduce(0, +)) / 10
        detail += (highs - detail) * (1 - exp(-dt / 0.07))
        let raw = audible ? min(1, energy * 0.40 + low * 0.22 + impact * 0.55) : 0
        level += (raw - level) * (1 - exp(-dt / (raw > level ? 0.025 : 0.20)))
        presence += ((audible ? 1 : 0) - presence) * (1 - exp(-dt / (audible ? 0.06 : 0.45)))
        // Travel follows the captured audio clock and energy; silence never advances it.
        if audible { phase = (phase + dt * (0.045 + energy * 0.09 + low * 0.07 + flux * 0.35)).truncatingRemainder(dividingBy: 1) }
        if presence < 0.004 { presence = 0 }
        if level < 0.002 { level = 0 }
    }
    mutating func steady(playing: Bool) {
        level += (0.25 - level) * 0.2
        presence += ((playing ? 1 : 0) - presence) * 0.08
        impact = 0; bass = 0; detail = 0
        if presence < 0.004 { presence = 0 }
    }
    /// Tahmini ritim: kayıt yok; değerler şarkının konumundan hesaplanır, varlık yumuşakça açılır.
    mutating func estimated(_ sample: RhythmSample, playing: Bool) {
        level = CGFloat(sample.level); bass = CGFloat(sample.bass); detail = CGFloat(sample.detail)
        impact = CGFloat(sample.impact); phase = CGFloat(sample.phase)
        presence += ((playing ? 1 : 0) - presence) * (playing ? 0.12 : 0.06)
        if presence < 0.004 { presence = 0 }
    }
    mutating func pulse(position: Double, identity: String, profile: VisualPulse.Profile = .balanced) {
        level = CGFloat(VisualPulse.level(at: position, tempo: VisualPulse.tempo(for: identity, profile: profile), profile: profile))
        phase = CGFloat((max(0, position) * 0.065).truncatingRemainder(dividingBy: 1))
        bass = level; detail = level * 0.4; impact = level * 0.5
        presence += (1 - presence) * 0.2
    }
}

/// Ayar penceresindeki küçük önizlemeler ve masaüstü panelleri aynı görünümü kullanır.
struct BeatGlowPreview: NSViewRepresentable {
    var settings: BeatGlowNSView.Settings
    var level: CGFloat
    var presence: CGFloat = 1
    var bass: CGFloat = 0
    var detail: CGFloat = 0
    var phase: CGFloat = 0
    var impact: CGFloat = 0
    func makeNSView(context: Context) -> BeatGlowNSView { BeatGlowNSView() }
    func updateNSView(_ view: BeatGlowNSView, context: Context) {
        view.configure(settings); view.setLevel(level, presence: presence, bass: bass, detail: detail, phase: phase, impact: impact)
    }
}

/// Settings-only preview uses the same renderer and envelope as the real lock window.
struct LiveBeatGlowPreview: View {
    @ObservedObject var model: AppModel
    var cornerRadius: CGFloat = 14
    @State private var envelope = BeatEnvelope()
    var body: some View {
        // Colors, geometry and accessibility settings change with the model, not the beat.
        let settings = BeatGlowNSView.Settings(style: model.glowStyle, thickness: model.glowThickness,
                                              brightness: model.glowBrightness, colors: model.glowColors,
                                              reducedMotion: model.motionReduced, cornerRadius: cornerRadius)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: model.glowMotion != .pulse || !model.playing || model.motionReduced)) { _ in
            let audio = model.glowMotion == .audio && model.audio.running
            let pulse = model.glowMotion == .pulse
            let rhythm = pulse ? model.rhythmSample() : nil
            let level = audio ? envelope.level : rhythm.map { CGFloat($0.level) } ?? 0.25
            BeatGlowPreview(settings: settings,
                            level: level, presence: model.playing ? (audio ? envelope.presence : 1) : 0,
                            bass: audio ? envelope.bass : rhythm.map { CGFloat($0.bass) } ?? 0, detail: audio ? envelope.detail : rhythm.map { CGFloat($0.detail) } ?? 0,
                            phase: audio ? envelope.phase : rhythm.map { CGFloat($0.phase) } ?? 0,
                            impact: audio ? envelope.impact : rhythm.map { CGFloat($0.impact) } ?? 0)
        }
        .onReceive(model.audio.$levels) { levels in
            if model.glowMotion == .audio, model.playing { envelope.update(levels) }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
