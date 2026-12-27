import AppKit
import SwiftUI
import QuartzCore
import YankiCore

/// Masaüstü düzeyinde, pencerelerin arkasında duran tam ekran sahne.
struct DesktopSceneView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        GeometryReader { g in
            let layout = DesktopSceneLayout(screen: g.size)
            ZStack {
                background(size: g.size)
                if model.track == nil { DesktopEmptyState(model: model) }
                else {
                    switch model.desktopStyle {
                    case .turntable: TurntableScene(model: model, layout: layout)
                    case .sleeve: SleeveScene(model: model, layout: layout)
                    case .aura: AuraScene(model: model, layout: layout)
                    case .lyrics: LyricsStage(model: model, embeddedBackground: false)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.6), value: model.desktopStyle)
            .animation(.easeInOut(duration: 0.7), value: model.track?.id)
        }.ignoresSafeArea().environment(\.colorScheme, .dark)
    }
    @ViewBuilder private func background(size: CGSize) -> some View {
        switch model.desktopStyle {
        case .aura:
            ZStack {
                AlbumBackdrop(image: model.backdrop, dim: 0.08, fadeBottom: false, tint: model.color, animated: !model.motionReduced)
                DriftingBlobs(colors: model.palette.isEmpty ? [model.accent] : model.palette, animated: !model.motionReduced && model.playing).opacity(0.26).blendMode(.screen)
            }
        case .lyrics:
            LyricsBackground(model: model)
        default:
            ZStack {
                AlbumBackdrop(image: model.backdrop, dim: 0.38, fadeBottom: false, tint: model.color, animated: !model.motionReduced)
                RadialGradient(colors: [.clear, .black.opacity(0.62)], center: .center, startRadius: size.width * 0.18, endRadius: size.width * 0.72)
            }
        }
    }
}

struct DesktopEmptyState: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "opticaldisc").font(.system(size: 44, weight: .ultraLight))
            Text(model.emptyStateTitle).font(.system(size: 22, weight: .semibold))
            Text("Spotify veya Apple Music’te bir şarkı başlattığında burada belirir.").font(.system(size: 13)).foregroundStyle(.white.opacity(0.55))
        }.foregroundStyle(.white.opacity(0.8))
    }
}

/// Başlık, sanatçı ve ince ilerleme çizgisi (kılıf ve aura sahnelerinde ortak).
struct SceneCaption: View {
    @ObservedObject var model: AppModel
    var width: CGFloat
    var centered: Bool
    var unit: CGFloat
    @State private var scrub: Double?
    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: 0) {
            Text(model.track?.title ?? "").font(.system(size: 1.76 * unit, weight: .bold)).lineLimit(1).foregroundStyle(.white)
            Text(model.track?.artist ?? "").font(.system(size: 1.1 * unit, weight: .regular)).lineLimit(1).foregroundStyle(.white.opacity(0.62)).padding(.top, 0.35 * unit)
            ProgressTrack(model: model, height: max(2, 0.16 * unit), hitHeight: 1.4 * unit, scrub: $scrub).padding(.top, 0.75 * unit)
            HStack {
                TimeLabels(model: model, scrub: scrub, size: 0.64 * unit, leading: true)
                Spacer()
                TimeLabels(model: model, scrub: scrub, size: 0.64 * unit, leading: false)
            }.foregroundStyle(.white.opacity(0.6))
        }.frame(width: width).id(model.track?.id).transition(.opacity)
    }
}

// MARK: Kılıf

struct SleeveScene: View {
    @ObservedObject var model: AppModel
    let layout: DesktopSceneLayout
    var body: some View {
        let jacket = layout.jacket, vinyl = layout.jacketVinyl(out: true)
        ZStack(alignment: .topLeading) {
            VinylRecord(artwork: model.artwork, artworkKey: model.artworkKey, playing: model.playing, reducedMotion: model.motionReduced, tint: model.vinylTint, period: model.vinylPeriod, shadow: true, labelRatio: model.vinylLabelSize, grooves: model.vinylGrooves)
                .frame(width: vinyl.width, height: vinyl.height).position(x: vinyl.midX, y: vinyl.midY)
            ArtworkView(image: model.artwork, missing: model.artworkMissing)
                .overlay(Rectangle().strokeBorder(.white.opacity(0.10), lineWidth: 1))
                .overlay(Rectangle().fill(LinearGradient(colors: [.white.opacity(0.08), .clear], startPoint: .topLeading, endPoint: .center)).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.45), radius: layout.unit * 1.6, x: layout.unit * 0.3, y: layout.unit * 0.9)
                .frame(width: jacket.width, height: jacket.height).position(x: jacket.midX, y: jacket.midY)
                .id(model.track?.id).transition(.opacity)
            SceneCaption(model: model, width: vinyl.maxX - jacket.minX, centered: false, unit: layout.unit)
                .position(x: (jacket.minX + vinyl.maxX) / 2, y: jacket.maxY + 6.1 * layout.unit)
        }
    }
}

// MARK: Aura

struct AuraScene: View {
    @ObservedObject var model: AppModel
    let layout: DesktopSceneLayout
    var body: some View {
        let cover = layout.auraCover, radius = cover.width * 0.053
        ZStack(alignment: .topLeading) {
            ArtworkView(image: model.artwork, missing: model.artworkMissing)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(CoverSheen(radius: radius))
                .shadow(color: (model.palette.first.map { Color(nsColor: $0) } ?? .black).opacity(0.45), radius: layout.unit * 3.2)
                .shadow(color: .black.opacity(0.35), radius: layout.unit * 1.4, y: layout.unit * 0.8)
                .frame(width: cover.width, height: cover.height).position(x: cover.midX, y: cover.midY)
                .id(model.track?.id).transition(.opacity.combined(with: .scale(scale: 0.97)))
            SceneCaption(model: model, width: cover.width * 1.17, centered: true, unit: layout.unit)
                .position(x: cover.midX, y: cover.maxY + 6.4 * layout.unit)
        }
    }
}

/// Albüm renklerinde ağır ağır süzülen ışık lekeleri. Hareket Core Animation'dadır.
struct DriftingBlobs: NSViewRepresentable {
    var colors: [NSColor]
    var animated: Bool
    func makeNSView(context: Context) -> BlobView { BlobView() }
    func updateNSView(_ view: BlobView, context: Context) { view.update(colors: colors, animated: animated) }

    final class BlobView: NSView {
        private var colors: [NSColor] = []
        private var animated = false
        private var size = CGSize.zero
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.masksToBounds = true }
        required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmıyor") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() { super.layout(); rebuild(force: false) }
        func update(colors: [NSColor], animated: Bool) {
            let changed = colors != self.colors || animated != self.animated
            self.colors = colors; self.animated = animated
            rebuild(force: changed)
        }
        private func rebuild(force: Bool) {
            guard bounds.width > 4, force || bounds.size != size, let host = layer else { return }
            size = bounds.size
            CATransaction.begin(); CATransaction.setDisableActions(true)
            host.sublayers?.forEach { $0.removeFromSuperlayer() }
            let anchors: [(CGFloat, CGFloat, CGFloat)] = [(0.22, 0.28, 1.05), (0.82, 0.24, 0.95), (0.72, 0.82, 1.1), (0.18, 0.84, 0.9)]
            for (i, anchor) in anchors.enumerated() where !colors.isEmpty {
                let color = colors[i % colors.count].cgColor
                let radius = bounds.width * anchor.2 * 0.5
                let blob = CAGradientLayer(); blob.type = .radial
                blob.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
                blob.position = CGPoint(x: bounds.width * anchor.0, y: bounds.height * anchor.1)
                blob.startPoint = CGPoint(x: 0.5, y: 0.5); blob.endPoint = CGPoint(x: 1, y: 1)
                blob.colors = [color.copy(alpha: 0.62) ?? color, color.copy(alpha: 0.26) ?? color, color.copy(alpha: 0) ?? color]
                blob.locations = [0, 0.45, 1]
                if animated {
                    let drift = CABasicAnimation(keyPath: "position")
                    let dx = bounds.width * 0.11 * (i % 2 == 0 ? 1 : -1), dy = bounds.height * 0.13 * (i < 2 ? 1 : -1)
                    drift.toValue = NSValue(point: NSPoint(x: blob.position.x + dx, y: blob.position.y + dy))
                    drift.duration = 11 + Double(i) * 3.5; drift.autoreverses = true; drift.repeatCount = .infinity
                    drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); drift.isRemovedOnCompletion = false
                    drift.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
                    blob.add(drift, forKey: "drift")
                }
                host.addSublayer(blob)
            }
            CATransaction.commit()
        }
    }
}

extension NSColor {
    /// Renkli plak: albümün baskın rengi koyulaştırılarak kullanılır.
    var vinylTint: NSColor? {
        let rgb = usingColorSpace(.sRGB) ?? self
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        guard s > 0.2 else { return nil }
        return NSColor(hue: h, saturation: min(0.62, s * 0.8), brightness: 0.46, alpha: 1)
    }
}

// MARK: Pikap

struct TurntableScene: View {
    @ObservedObject var model: AppModel
    let layout: DesktopSceneLayout
    var body: some View {
        let deck = layout.deck, sleeve = layout.tiltedSleeve
        ZStack(alignment: .topLeading) {
            HeldArtworkView(image: model.artwork, missing: model.artworkMissing)
                .overlay(Rectangle().strokeBorder(.white.opacity(0.08), lineWidth: 1))
                .frame(width: sleeve.width, height: sleeve.height)
                .rotationEffect(.degrees(DesktopSceneLayout.sleeveTilt))
                .shadow(color: .black.opacity(0.5), radius: layout.unit * 1.5, x: 0, y: layout.unit * 0.8)
                .position(x: sleeve.midX, y: sleeve.midY)
            TurntableDeck(model: model).frame(width: deck.width, height: deck.height).position(x: deck.midX, y: deck.midY)
        }
    }
}

struct TurntableDeck: View {
    @ObservedObject var model: AppModel
    @StateObject private var tonearm = TonearmMotion()
    /// Tabladaki plağın etiketi. Şarkı değişince eski plak kılıfa dönene kadar kendi kapağını korur.
    @State private var label: (key: String, image: NSImage?, artwork: String, tint: NSColor?)?
    private var playbackKey: TonearmPlaybackKey { TonearmPlaybackKey(trackID: model.track?.id, playing: model.playing, reducedMotion: model.motionReduced) }
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let platter = CGPoint(x: PickupGeometry.spindle.x * w, y: PickupGeometry.spindle.y * w)
            let diameter = 2 * PickupGeometry.recordRadius * w
            ZStack(alignment: .topLeading) {
                TurntableBody(w: w, playing: model.playing, speed: PlatterSpeed(period: model.vinylPeriod),
                              reducedMotion: model.motionReduced).equatable()
                // Plak: şarkı değişince kılıf tarafına (sola) kayıp çıkar, yenisi oradan gelip tablaya iner.
                ZStack {
                    if let key = tonearm.recordKey {
                        let current = key == model.track?.id && model.artwork != nil
                        let held = label?.key == key ? label : nil
                        VinylRecord(artwork: current ? model.artwork : held?.image,
                                    artworkKey: current ? model.artworkKey : (held?.artwork ?? "empty:" + key),
                                    playing: model.playing && tonearm.recordSpinning, reducedMotion: model.motionReduced, tint: current || held == nil ? model.vinylTint : held?.tint, period: model.vinylPeriod,
                                    shadow: false, labelRatio: model.vinylLabelSize, grooves: model.vinylGrooves, sport: true)
                            .equatable()
                            .id(key)
                            .transition(.modifier(active: RecordSlide(offset: -0.58 * w, lift: 1, visible: 0, w: w), identity: RecordSlide(offset: 0, lift: 0, visible: 1, w: w)))
                    }
                }
                .frame(width: diameter, height: diameter).position(platter)
                RecordSpindle(w: w).position(platter)
                    .opacity(tonearm.recordKey == nil ? 0 : 1)
                TimelineView(PlaybackSchedule(interval: 10, running: model.playing)) { timeline in
                    Tonearm(angle: tonearm.angle, lifted: tonearm.lifted, w: w, labelRatio: model.vinylLabelSize, travel: model.motionReduced ? ArmTravel() : tonearm.travel)
                        .equatable()
                        .onChange(of: progress(at: timeline.date), initial: true) { _, progress in
                            tonearm.follow(progress: progress, reducedMotion: model.motionReduced)
                        }
                }
            }
        }
        .task(id: playbackKey) {
            await tonearm.cue(playbackKey, progress: progress(at: Date())) { [model] in model.artwork != nil || model.artworkMissing }
        }
        .onAppear { tonearm.place(model.track?.id); updateLabel() }
        .onChange(of: model.artwork.map(ObjectIdentifier.init)) { _, _ in updateLabel() }
        .onChange(of: tonearm.recordKey) { _, _ in updateLabel() }
        .onDisappear { tonearm.stop() }
    }
    /// Etiket yalnızca tabladaki plak çalan şarkıya aitken güncellenir.
    private func updateLabel() {
        guard let key = tonearm.recordKey, key == model.track?.id else { return }
        if label?.key != key || (model.artwork != nil && label?.image !== model.artwork) {
            label = (key, model.artwork, model.artwork == nil ? "empty:" + key : model.artworkKey, model.vinylTint)
        }
    }
    private func progress(at date: Date) -> Double { model.track.map { $0.duration > 0 ? model.position(at: date) / $0.duration : 0 } ?? 0 }
}

/// Plağın tabladan kalkıp kılıfa kayması: kalkarken hafif büyür ve gölgesi uzar, kılıfa yaklaşırken söner.
private struct RecordSlide: ViewModifier {
    var offset: CGFloat
    var lift: CGFloat
    var visible: Double
    var w: CGFloat
    // Only a soft, low-frequency shadow is shared. The moving grooves and
    // artwork keep their full display resolution.
    private static let penumbra: Image = {
        let stops: [CGFloat] = [0.67, 0.75, 0.84, 0.94, 1]
        let colors = [1.0, 0.92, 0.51, 0.08, 0].map { CGColor(gray: 0, alpha: $0) }
        let center = CGPoint(x: 128, y: 128)
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                                        colors: colors as CFArray, locations: stops),
              let ctx = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Image(nsImage: NSImage()) }
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                               endCenter: center, endRadius: 128, options: .drawsBeforeStartLocation)
        guard let shadow = ctx.makeImage() else { return Image(nsImage: NSImage()) }
        return Image(decorative: shadow, scale: 1)
    }()

    func body(content: Content) -> some View {
        content
            .scaleEffect(1 + 0.05 * lift)
            // The record has a known circular silhouette. A soft penumbra can
            // move with it without blurring the rotating label and grooves.
            .background {
                Self.penumbra.resizable()
                .frame(width: w * 0.79, height: w * 0.79)
                .scaleEffect(0.95 + 0.05 * lift)
                .offset(x: 0.01 * w * lift, y: 0.03 * w * lift)
                .opacity(0.5 * lift)
            }
            .offset(x: offset)
            .opacity(visible)
    }
}
