import AppKit
import SwiftUI
import QuartzCore

/// Both textures are prepared once per cover. Only the soft focus masks move on the GPU.
struct CinematicArtworkView: NSViewRepresentable {
    var image: NSImage?
    var blurred: NSImage?
    var playing: Bool
    var reducedMotion: Bool
    /// Tam ekran sözlerde kapak kırpılmadan sığar; yanlar aynı kapağın bulanık hâliyle dolar.
    var fit = false
    func makeNSView(context: Context) -> CinematicArtworkNSView { CinematicArtworkNSView() }
    func updateNSView(_ view: CinematicArtworkNSView, context: Context) {
        view.fit = fit
        view.update(image: image, blurred: blurred, moving: playing && !reducedMotion)
    }
}

final class CinematicArtworkNSView: NSView {
    private let sharp = CALayer()
    private let soft = CALayer()
    private let focus = CALayer()
    /// Sığdırma modunda ekranı dolduran bulanık kapak ve net kapağın kenarlarını yumuşatan maske.
    private let base = CALayer()
    private let cover = CALayer()
    private let feather = CAGradientLayer()
    private var aspect: CGFloat = 1
    var fit = false { didSet { if fit != oldValue { needsLayout = true } } }
    private var bands: [CAGradientLayer] = []
    /// Gezinen bulanık lekelerin yolunun kurulduğu boyut. Yol mutlak konumlardan oluşur; boyut değişince
    /// (ilk yerleşim, kapak oranı, ekran) yeniden kurulmazsa lekeler eski boyutun bir köşesinde kalır.
    private var focusSize: CGSize = .zero
    private var imageKey: ObjectIdentifier?
    private var moving = false
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.045, green: 0.035, blue: 0.06, alpha: 1).cgColor
        layer?.masksToBounds = true
        base.contentsGravity = .resizeAspectFill
        base.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "hidden": NSNull()]
        cover.actions = ["bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(base); layer?.addSublayer(cover)
        for texture in [sharp, soft] {
            texture.contentsGravity = .resizeAspectFill
            texture.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
            cover.addSublayer(texture)
        }
        feather.startPoint = CGPoint(x: 0, y: 0.5); feather.endPoint = CGPoint(x: 1, y: 0.5)
        feather.colors = [NSColor.clear.cgColor, NSColor.white.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]
        feather.locations = [0, 0.14, 0.86, 1]
        feather.actions = ["bounds": NSNull(), "position": NSNull()]
        soft.mask = focus
        for _ in 0..<3 {
            let band = CAGradientLayer()
            band.type = .radial; band.startPoint = CGPoint(x: 0.5, y: 0.5); band.endPoint = CGPoint(x: 1, y: 1)
            band.colors = [NSColor.white.cgColor, NSColor(white: 1, alpha: 0.92).cgColor, NSColor.clear.cgColor]
            band.locations = [0, 0.30, 1]
            focus.addSublayer(band); bands.append(band)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmıyor") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if fit {
            // Kapak ekran yüksekliğine (dar ekranda genişliğine) sığar ve ortalanır; geri kalan bulanık kapaktır.
            var size = CGSize(width: bounds.height * aspect, height: bounds.height)
            if size.width > bounds.width { size = CGSize(width: bounds.width, height: bounds.width / max(0.01, aspect)) }
            base.isHidden = false
            base.frame = bounds.insetBy(dx: -bounds.width * 0.04, dy: -bounds.height * 0.04)
            cover.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
            sharp.frame = cover.bounds
            feather.frame = cover.bounds; cover.mask = size.width < bounds.width - 1 ? feather : nil
        } else {
            base.isHidden = true
            cover.frame = bounds; cover.mask = nil
            sharp.frame = bounds.insetBy(dx: -bounds.width * 0.025, dy: -bounds.height * 0.025)
        }
        soft.frame = sharp.frame; focus.frame = soft.bounds
        if focusSize != soft.bounds.size { focusSize = soft.bounds.size; bands.forEach { $0.removeAnimation(forKey: "focus") } }
        for (i, band) in bands.enumerated() {
            band.bounds = CGRect(x: 0, y: 0, width: soft.bounds.width * (i == 1 ? 1.2 : 0.95), height: soft.bounds.height * 0.85)
            band.position = point(index: i, progress: 0)
        }
        CATransaction.commit()
        animateFocus()
    }
    func update(image: NSImage?, blurred: NSImage?, moving: Bool) {
        let key = image.map(ObjectIdentifier.init)
        if imageKey != key {
            imageKey = key
            let previousSharp = sharp.presentation()?.contents ?? sharp.contents
            let previousSoft = soft.presentation()?.contents ?? soft.contents
            let previousBase = base.presentation()?.contents ?? base.contents
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            sharp.contents = cg
            soft.contents = blurred?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            base.contents = soft.contents
            CATransaction.commit()
            if let cg, cg.height > 0 {
                let newAspect = CGFloat(cg.width) / CGFloat(cg.height)
                if abs(newAspect - aspect) > 0.001 { aspect = newAspect; needsLayout = true }
            }
            if self.moving, moving, previousSharp != nil, image != nil {
                for (texture, previous) in [(sharp, previousSharp), (soft, previousSoft), (base, previousBase)] {
                    let fade = CABasicAnimation(keyPath: "contents")
                    fade.fromValue = previous; fade.toValue = texture.contents; fade.duration = 0.7
                    texture.add(fade, forKey: "cover")
                }
            }
        }
        if self.moving != moving { self.moving = moving; animateFocus() }
    }
    private func point(index: Int, progress: Double) -> CGPoint {
        let angle = progress * 2 * .pi + Double(index) * 2.1
        return CGPoint(x: soft.bounds.width * (0.5 + 0.36 * sin(angle)), y: soft.bounds.height * (0.5 + 0.34 * cos(angle * 2)))
    }
    private func animateFocus() {
        for (i, band) in bands.enumerated() {
            guard moving else {
                let current = band.presentation()?.position ?? band.position
                band.removeAnimation(forKey: "focus")
                CATransaction.begin(); CATransaction.setDisableActions(true); band.position = current; CATransaction.commit()
                continue
            }
            // Boyut belli olmadan kurulan yol bütünüyle (0, 0)'da kalırdı.
            guard soft.bounds.width > 0, soft.bounds.height > 0, band.animation(forKey: "focus") == nil else { continue }
            let animation = CAKeyframeAnimation(keyPath: "position")
            animation.values = (0...96).map { NSValue(point: point(index: i, progress: Double($0) / 96)) }
            animation.duration = 19 + Double(i) * 4; animation.repeatCount = .infinity
            animation.calculationMode = .linear
            // 19–27 sn'lik yavaş gezinme: saniyede 24 kare yeterince akıcı, tam ekran maske daha az çizilir.
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
            band.add(animation, forKey: "focus")
        }
    }
}
