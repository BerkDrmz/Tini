import SwiftUI
import ImageIO

/// Coordinates in deck widths. The pivot and spindle are fixed points in Turntable.png.
/// Motion supplies its existing cue envelope (12° parked, 30.2°…50.2° tracking).
enum PickupGeometry {
    static let spindle = CGPoint(x: 562.0 / 1419, y: 540.0 / 1108 * 0.78)
    static let pivot = CGPoint(x: 1220.0 / 1419, y: 263.0 / 1108 * 0.78)
    static let recordRadius = 0.302
    static let length = 0.419
    static let anchor = UnitPoint(x: 316.0 / 724, y: 446.0 / 2172)
    static let tipOffset = atan2(70.0, 1688.0)
    static let height = length * 2172 / hypot(70.0, 1688.0)

    // Intersect a circle around the bearing with the groove beneath the stylus.
    // Large custom paper labels move the last playable groove further out.
    static func bearing(cue: Double, labelRatio: Double) -> Double {
        let distance = hypot(pivot.x - spindle.x, spindle.y - pivot.y)
        let center = atan2(pivot.x - spindle.x, spindle.y - pivot.y)
        let progress = min(1, max(0, (cue - 30.2) / 20))
        let inner = VinylRenderer.ratio(labelRatio) + 0.079
        let radius = recordRadius * (0.959 + progress * (inner - 0.959))
        let cosine = (length * length + distance * distance - radius * radius) / (2 * length * distance)
        let tracking = center - acos(min(1, max(-1, cosine)))
        let mix = min(1, max(0, (cue - 12) / 18.2))
        return 0.09 + mix * (tracking - 0.09)
    }
}

/// Source dimensions are upper bounds. Allow headroom for interpolation and
/// the rotated pickup. Resizing within a bucket keeps the same decoded bitmap.
enum DeckPart: String {
    case plinth = "Turntable", arm = "Tonearm"

    func pixels(width: CGFloat, scale: CGFloat) -> Int {
        let limit = self == .plinth ? 1419 : 1086
        let span = self == .plinth ? width : width * PickupGeometry.height
        let target = span * scale * (self == .plinth ? 1.12 : 1.4)
        guard target.isFinite, target > 0 else { return 128 }
        // Near source size, use the master directly, avoiding a second
        // resampling step on fine carbon weave and machined steel.
        if target >= 0.74 * CGFloat(limit) { return limit }
        return min(limit, max(128, Int(ceil(min(target, CGFloat(limit)) / 64)) * 64))
    }
}

/// Only the visible view owns these textures. A closed window no longer
/// leaves a full-size deck and tonearm in process-wide static storage.
private final class DeckPrint: ObservableObject {
    let image: CGImage?
    let shadow: CGImage?

    init(_ part: DeckPart, pixels: Int) {
        image = Self.load(part.rawValue, pixels: pixels)
        shadow = part == .arm ? image.flatMap(Self.shadowMask) : nil
    }

    // Low-frequency penumbra, drawn once at half resolution, always below
    // the arm. Its offset follows the light, independent of the arm's angle.
    private static func shadowMask(_ source: CGImage) -> CGImage? {
        let w = max(1, source.width / 2), h = max(1, source.height / 2)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setShadow(offset: CGSize(width: w, height: 0), blur: CGFloat(h) * 0.012,
                      color: CGColor(gray: 0, alpha: 0.95))
        ctx.draw(source, in: CGRect(x: -w, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private static func load(_ name: String, pixels: Int) -> CGImage? {
        var url = Bundle.main.url(forResource: name, withExtension: "png")
        if url == nil && Bundle.main.bundleIdentifier == nil {
            url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources/\(name).png")
        }
        guard let url, let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}

private struct PrintedPart<Content: View>: View {
    @StateObject private var texture: DeckPrint
    let content: (CGImage, CGImage?) -> Content

    init(_ part: DeckPart, pixels: Int, @ViewBuilder content: @escaping (CGImage, CGImage?) -> Content) {
        _texture = StateObject(wrappedValue: DeckPrint(part, pixels: pixels))
        self.content = content
    }

    var body: some View {
        if let image = texture.image { content(image, texture.shadow) }
    }
}

/// Values are seconds per revolution. The slower presets stay available
/// alongside the three physical speeds printed around the selector.
enum PlatterSpeed: Int, CaseIterable {
    case slow, normal, rpm33, rpm45, rpm78
    var period: Double {
        switch self {
        case .slow: return 6
        case .normal: return 3.6
        case .rpm33: return 1.8
        case .rpm45: return 60.0 / 45
        case .rpm78: return 60.0 / 78
        }
    }
    var title: String { ["Yavaş", "Normal", "33⅓", "45", "78"][rawValue] }
    var degrees: Double { [-117, -63, 0, 64, 115][rawValue] }
    var next: Self { Self(rawValue: rawValue + 1) ?? .slow }
    init(period: Double) {
        self = Self.allCases.min { abs($0.period - period) < abs($1.period - period) } ?? .normal
    }
}

struct TurntableBody: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.w == rhs.w && lhs.playing == rhs.playing && lhs.speed == rhs.speed && lhs.reducedMotion == rhs.reducedMotion }

    let w: CGFloat
    let playing: Bool
    var speed: PlatterSpeed = .rpm33
    var reducedMotion = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        let pixels = DeckPart.plinth.pixels(width: w, scale: scale)
        ZStack {
            RoundedRectangle(cornerRadius: 0.045 * w).fill(.black)
                .frame(width: 0.974 * w, height: 0.752 * w)
                .shadow(color: .black.opacity(0.55), radius: 0.032 * w, y: 0.025 * w)
            PrintedPart(.plinth, pixels: pixels) { body, _ in
                Image(decorative: body, scale: 1).resizable()
            }.id(pixels)

            ArmRest(w: w).position(x: 0.876 * w, y: 0.416 * w)
            MakerPlate(w: w).position(x: 0.678 * w, y: 0.712 * w)
            Image(systemName: "backward.end.fill")
                .font(.system(size: w * 0.023, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .position(x: w * 0.116, y: w * 0.708)
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: w * 0.016, weight: .bold))
                .foregroundStyle(.white.opacity(0.92))
                .position(x: w * 0.82, y: w * 0.695)
            // A live indicator on the selector. The two quiet presets occupy
            // the unmarked half of the dial, with their own readout.
            Capsule().fill(Color(cgColor: VinylRenderer.sportOrange))
                .frame(width: w * 0.0036, height: w * 0.016)
                .offset(y: -w * 0.026)
                .rotationEffect(.degrees(speed.degrees))
                .animation(reducedMotion ? nil : .easeInOut(duration: 0.18), value: speed)
                .position(x: w * 0.893, y: w * 0.661)
            Text(speed.title).font(.system(size: w * 0.014, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(cgColor: VinylRenderer.sportOrange))
                .position(x: w * 0.893, y: w * 0.717)
            // Amber pilot lamp and light leaking into its bezel.
            Circle().fill(RadialGradient(colors: playing
                ? [.white.opacity(0.72), Color(cgColor: VinylRenderer.sportOrange).opacity(0.37), Color(cgColor: VinylRenderer.sportOrange).opacity(0.14), .clear]
                : [.black.opacity(0.9), .black.opacity(0.84), .clear, .clear],
                center: .center, startRadius: 0, endRadius: 0.018 * w))
                .frame(width: 0.042 * w, height: 0.042 * w)
                .position(x: 1117 / 1419 * w, y: 902 / 1108 * 0.78 * w)
        }.frame(width: w, height: 0.78 * w)
    }
}

/// Screen-printed alloy badge, fixed to the carbon plinth.
private struct MakerPlate: View {
    let w: CGFloat
    var body: some View {
        HStack(spacing: w * 0.005) {
            Text("Tını").font(.system(size: w * 0.022, weight: .heavy)).italic()
            Text("R").font(.system(size: w * 0.018, weight: .black)).italic()
                .padding(.horizontal, 0.005 * w)
                .foregroundStyle(Color(white: 0.09))
                .background(Color(cgColor: VinylRenderer.sportOrange))
        }
        .foregroundStyle(Color(white: 0.92)).fixedSize()
        .frame(width: w * 0.112, height: w * 0.034)
        .background(LinearGradient(colors: [Color(white: 0.23), Color(white: 0.055), Color(white: 0.14)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay(Rectangle().strokeBorder(.white.opacity(0.47), lineWidth: w * 0.001))
        .shadow(color: .black.opacity(0.7), radius: w * 0.001, y: w * 0.002)
        .accessibilityHidden(true)
    }
}

/// Small rubber-lined fork under the tube, with a polished retaining clip.
private struct ArmRest: View {
    let w: CGFloat
    var body: some View {
        let chrome = Gradient(colors: [.black, .gray, .white, Color(white: 0.44), .black, Color(white: 0.83)])
        ZStack {
            Circle().fill(AngularGradient(gradient: chrome, center: .center))
                .frame(width: w * 0.038, height: w * 0.038)
            Circle().fill(Color(white: 0.08)).frame(width: w * 0.033, height: w * 0.033)
            RoundedRectangle(cornerRadius: w * 0.004)
                .fill(LinearGradient(gradient: chrome, startPoint: .top, endPoint: .bottom))
                .frame(width: w * 0.052, height: w * 0.016)
            RoundedRectangle(cornerRadius: w * 0.003).fill(Color(white: 0.045))
                .frame(width: w * 0.026, height: w * 0.019)
                .overlay(RoundedRectangle(cornerRadius: w * 0.003).strokeBorder(.white.opacity(0.18), lineWidth: w * 0.001))
        }.rotationEffect(.degrees(12)).shadow(color: .black.opacity(0.85), radius: 0.004 * w, x: 0.003 * w, y: 0.006 * w)
    }
}

struct RecordSpindle: View {
    let w: CGFloat
    var body: some View {
        Circle().fill(AngularGradient(colors: [.gray, .white, Color(white: 0.32), .white, .gray], center: .center))
            .overlay(Circle().strokeBorder(.black.opacity(0.66), lineWidth: w * 0.0008))
            .frame(width: 0.016 * w, height: 0.016 * w)
            .shadow(color: .black.opacity(0.78), radius: 0.0025 * w, x: 0.002 * w, y: 0.003 * w)
    }
}

struct ArmTravel: Equatable {
    enum Curve { case smooth, lift, swing }
    var duration: Double = 0
    var curve: Curve = .smooth

    var timing: CAMediaTimingFunction {
        switch curve {
        case .lift: return CAMediaTimingFunction(name: .easeOut)
        case .smooth: return CAMediaTimingFunction(name: .easeInEaseOut)
        case .swing: return CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
        }
    }
}

struct Tonearm: NSViewRepresentable, Equatable {
    let angle: Double
    let lifted: Bool
    let w: CGFloat
    let labelRatio: Double
    let travel: ArmTravel

    func makeNSView(context: Context) -> ArmView { ArmView() }

    func updateNSView(_ view: ArmView, context: Context) {
        view.update(self, scale: context.environment.displayScale)
    }
}

/// Interpolate rigid hardware in the compositor. No SwiftUI redraws between
/// cue points, even during the long tracking movements.
final class ArmView: NSView {
    private let arm = CALayer()
    private let shade = CALayer()
    private var pixels = 0
    private var last: Tonearm?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for part in [shade, arm] {
            part.anchorPoint = CGPoint(x: PickupGeometry.anchor.x, y: PickupGeometry.anchor.y)
            layer?.addSublayer(part)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmıyor") }

    func update(_ pose: Tonearm, scale: CGFloat) {
        let w = pose.w
        guard w > 0 else { return }
        let target = DeckPart.arm.pixels(width: w, scale: scale)
        guard last != pose || pixels != target else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if pixels != target {
            let print = DeckPrint(.arm, pixels: target)
            arm.contents = print.image
            shade.contents = print.shadow
            pixels = target
        }
        let height = PickupGeometry.height * w
        let pivot = CGPoint(x: PickupGeometry.pivot.x * w, y: PickupGeometry.pivot.y * w)
        let theta = PickupGeometry.bearing(cue: pose.angle, labelRatio: pose.labelRatio) - PickupGeometry.tipOffset
        let rotation = CATransform3DMakeRotation(theta, 0, 0, 1)
        var tilt = CATransform3DIdentity
        if pose.lifted {
            tilt.m34 = -0.32 / height
            tilt = CATransform3DRotate(tilt, 4 * .pi / 180, 1, 0, 0)
        }
        let travel = last?.w == w ? pose.travel : ArmTravel()
        // A new cue may interrupt a return. Start from the displayed position.
        func move(_ layer: CALayer, _ key: String, _ value: NSObject) {
            guard !value.isEqual(layer.value(forKey: key)) else { return }
            let start = (layer.presentation() ?? layer).value(forKey: key)
            layer.setValue(value, forKey: key)
            if travel.duration > 0 {
                let animation = CABasicAnimation(keyPath: key)
                animation.fromValue = start
                animation.toValue = value
                animation.duration = travel.duration
                animation.timingFunction = travel.timing
                layer.add(animation, forKey: key)
            } else { layer.removeAnimation(forKey: key) }
        }
        for part in [arm, shade] {
            part.bounds = CGRect(x: 0, y: 0, width: height / 3, height: height)
            if travel.duration == 0 { part.removeAllAnimations() }
        }
        arm.position = pivot
        move(arm, "transform", NSValue(caTransform3D: CATransform3DConcat(tilt, rotation)))
        move(shade, "transform", NSValue(caTransform3D: rotation))
        move(shade, "opacity", NSNumber(value: pose.lifted ? Float(0.53) : Float(0.84)))
        move(shade, "position", NSValue(point: CGPoint(
            x: pivot.x + (pose.lifted ? 0.010 : 0.004) * w,
            y: pivot.y + (pose.lifted ? 0.016 : 0.006) * w)))
        last = pose
    }
}
