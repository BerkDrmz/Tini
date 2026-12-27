import AppKit
import SwiftUI
import YankiCore

// MARK: - Cam yüzey

/// Kartın arkasındaki cam. Pencerenin arkasını (kilit ekranı duvar kâğıdını) bulanıklaştırır.
struct GlassSurface: NSViewRepresentable {
    var style: GlassStyle
    var radius: CGFloat

    func makeNSView(context: Context) -> NSView { GlassHost(style: style, radius: radius) }
    func updateNSView(_ view: NSView, context: Context) { (view as? GlassHost)?.apply(style: style, radius: radius) }

    final class GlassHost: NSView {
        private var style: GlassStyle?
        private var radius: CGFloat = 0
        private var content: NSView?
        init(style: GlassStyle, radius: CGFloat) { super.init(frame: .zero); wantsLayer = true; apply(style: style, radius: radius) }
        required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmıyor") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        func apply(style: GlassStyle, radius: CGFloat) {
            if style != self.style {
                self.style = style
                content?.removeFromSuperview()
                let view: NSView
                if style == .liquid, #available(macOS 26.0, *) {
                    let glass = NSGlassEffectView(); glass.style = .clear; view = glass
                } else {
                    let effect = NSVisualEffectView()
                    effect.blendingMode = .behindWindow; effect.state = .active; effect.isEmphasized = false
                    switch style {
                    case .liquid: effect.material = .hudWindow; effect.appearance = NSAppearance(named: .vibrantDark); effect.alphaValue = 0.82
                    case .frosted: effect.material = .fullScreenUI; effect.appearance = NSAppearance(named: .vibrantDark); effect.alphaValue = 0.9
                    case .dark: effect.material = .hudWindow; effect.appearance = NSAppearance(named: .vibrantDark)
                    }
                    effect.wantsLayer = true; effect.layer?.masksToBounds = true
                    view = effect
                }
                view.autoresizingMask = [.width, .height]; view.frame = bounds
                addSubview(view); content = view
            }
            self.radius = radius
            if #available(macOS 26.0, *), let glass = content as? NSGlassEffectView { glass.cornerRadius = radius }
            else if let effect = content as? NSVisualEffectView { effect.layer?.cornerRadius = radius; effect.layer?.cornerCurve = .continuous; effect.maskImage = Self.mask(radius: radius) }
        }
        private static func mask(radius: CGFloat) -> NSImage {
            let edge = radius * 2 + 1
            let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
                NSColor.black.setFill(); NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill(); return true
            }
            image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
            image.resizingMode = .stretch
            return image
        }
    }
}

// MARK: - Yardımcı görünümler

struct ArtworkView: View {
    var image: NSImage?
    var missing = false
    var body: some View {
        GeometryReader { g in
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill().frame(width: g.size.width, height: g.size.height).clipped()
            } else {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.24), Color(white: 0.10)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: missing ? "music.note" : "opticaldisc").font(.system(size: max(10, g.size.width * 0.3), weight: .light)).foregroundStyle(.white.opacity(0.45))
                }
            }
        }
    }
}

/// İlerleme çubuğu: sürüklenebilir, bırakınca gerçek çalıcıya konum komutu gider.
struct ProgressTrack: View {
    @ObservedObject var model: AppModel
    var height: CGFloat
    var hitHeight: CGFloat = 18
    @Binding var scrub: Double?
    var body: some View {
        TimelineView(PlaybackSchedule(interval: 0.5, running: model.playing && scrub == nil)) { timeline in
            GeometryReader { g in
                let duration = max(1, model.track?.duration ?? 1)
                let value = scrub ?? model.position(at: timeline.date)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white.opacity(0.92)).frame(width: max(0, min(1, value / duration)) * g.size.width)
                }.frame(height: scrub == nil ? height : height * 1.8).frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                        guard seekable else { return }
                        scrub = max(0, min(1, drag.location.x / max(1, g.size.width))) * duration
                    }.onEnded { _ in
                        if let target = scrub { model.command(.seek(target)) }
                        scrub = nil
                    })
            }
        }.frame(height: hitHeight).animation(.easeOut(duration: 0.15), value: scrub != nil)
            .accessibilityElement().accessibilityLabel("Şarkıda konum")
            .accessibilityValue(PlaybackTime.format(model.position()))
            .accessibilityAdjustableAction { direction in
                guard seekable else { return }
                let step: Double = direction == .increment ? 10 : -10
                model.command(.seek(model.position() + step))
            }
    }
    private var seekable: Bool { (model.track?.duration ?? 0) > 0 }
}

struct TimeLabels: View {
    @ObservedObject var model: AppModel
    var scrub: Double?
    var size: CGFloat
    var leading = true
    var body: some View {
        TimelineView(PlaybackSchedule(interval: 0.5, running: model.playing && scrub == nil)) { timeline in
            let position = scrub ?? model.position(at: timeline.date), duration = model.track?.duration ?? 0
            Text(leading ? PlaybackTime.format(position) : "-" + PlaybackTime.format(max(0, duration - position)))
                .font(.system(size: size, weight: .medium)).monospacedDigit()
        }
    }
}

struct TransportButton: View {
    let symbol: String
    let size: CGFloat
    let label: String
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).frame(width: size * 1.9, height: size * 1.5)
                .contentShape(Rectangle()).contentTransition(.symbolEffect(.replace))
        }.buttonStyle(PressScale()).opacity(hovering ? 1 : 0.92).onHover { hovering = $0 }.accessibilityLabel(label).help(label)
    }
}
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.86 : 1).opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Oynatma kartı

/// Referanstaki cam kart: solda küçük kapak yuvası, yanında şarkı ve sanatçı, altında
/// geçen süre – çubuk – kalan süre satırı, en altta önceki / oynat-duraklat / sonraki ve ses çıkışı.
struct PlayerCard: View {
    @ObservedObject var model: AppModel
    var scale: CGFloat
    var slot: CGFloat
    var radius: CGFloat
    /// Yuva, sahnede üstüne binen kapak veya mini plak için boş bırakılır.
    var slotContent: AnyView? = nil
    @State private var scrub: Double?
    @ObservedObject private var audioControls = SystemAudioControls.shared

    var body: some View {
        let s = scale
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13 * s) {
                Group { if let slotContent { slotContent } else { Color.clear } }.frame(width: slot, height: slot)
                VStack(alignment: .leading, spacing: 2 * s) {
                    Text(model.track?.title ?? model.emptyStateTitle).font(.system(size: 15 * s, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                    Text(model.track.map { $0.artist.isEmpty ? $0.album : $0.artist } ?? "Bir şarkı çal").font(.system(size: 13 * s)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 4 * s)
            HStack(spacing: 8 * s) {
                TimeLabels(model: model, scrub: scrub, size: 11 * s, leading: true).frame(width: 34 * s, alignment: .leading)
                ProgressTrack(model: model, height: 3.5 * s, hitHeight: 16 * s, scrub: $scrub)
                TimeLabels(model: model, scrub: scrub, size: 11 * s, leading: false).frame(width: 38 * s, alignment: .trailing)
            }.foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 4 * s)
            ZStack {
                HStack(spacing: 25.5 * s) {
                    TransportButton(symbol: "backward.fill", size: 17 * s, label: "Önceki şarkı") { model.command(.previous) }
                    TransportButton(symbol: model.playing ? "pause.fill" : "play.fill", size: 19 * s, label: model.playing ? "Duraklat" : "Oynat") { model.command(.toggle) }
                    TransportButton(symbol: "forward.fill", size: 17 * s, label: "Sonraki şarkı") { model.command(.next) }
                }.disabled(model.track == nil)
                HStack {
                    Spacer()
                    Image(systemName: outputSymbol).font(.system(size: 14 * s, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                        .frame(width: 31 * s, height: 25 * s).help(audioControls.outputName).accessibilityLabel("Ses çıkışı: \(audioControls.outputName)")
                }
            }.frame(height: 25 * s)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 15 * s).padding(.top, 13 * s).padding(.bottom, 12 * s)
        .background { cardBackground }
        .environment(\.colorScheme, .dark)
    }
    private var outputSymbol: String {
        let name = audioControls.outputName.lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpodspro" }
        if name.contains("airpods") { return "airpods" }
        if name.contains("kulak") || name.contains("headphone") || name.contains("buds") { return "headphones" }
        if name.contains("macbook") || name.contains("dahili") || name.contains("built-in") { return "laptopcomputer" }
        return "hifispeaker"
    }
    @ViewBuilder private var cardBackground: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            GlassSurface(style: model.glass, radius: radius).allowsHitTesting(false)
            switch model.glass {
            case .liquid: shape.fill(LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom))
            case .frosted: shape.fill(LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.15)], startPoint: .top, endPoint: .bottom))
            case .dark: shape.fill(Color.black.opacity(0.42))
            }
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.10), .white.opacity(0.16)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
        }
        .compositingGroup().shadow(color: .black.opacity(0.22), radius: 15 * scale, x: 0, y: 9 * scale)
    }
}

// MARK: - Kilit ekranı sahnesi (plak → kapak → sözler)

/// Tek bir plak, tek bir kapak ve tek bir kart vardır; görünümler arasında yalnızca çerçeveleri
/// değişir. Böylece geçişte plak kartın içine küçülürken kapak büyüyerek yerine oturur.
struct PlayerSceneView: View {
    @ObservedObject var model: AppModel
    var showHint = true
    @State private var playerHidden = true

    var body: some View {
        GeometryReader { g in
            let layout = model.lockLayout(in: g.size)
            let s = layout.scale
            // Kelime stilleri tam ekranken kart ve kapak gizlenir; sözler arka plan panelinde çizilir.
            let wordsFull = layout.fullScreenWords
            // Dış çerçeveler yerinde kalır. Geçiş bitince cam, sayaçlar ve dönen plak bırakılır.
            let showPlayer = !wordsFull || !playerHidden
            ZStack(alignment: .topLeading) {
                ZStack {
                    if showPlayer {
                        PlayerCard(model: model, scale: s, slot: layout.slot, radius: layout.cardRadius)
                            .transition(.identity)
                    }
                }
                    .frame(width: layout.card.width, height: layout.card.height)
                    .position(x: layout.card.midX, y: layout.card.midY)
                    .opacity(wordsFull ? 0 : 1).allowsHitTesting(!wordsFull).accessibilityHidden(wordsFull)

                if model.sceneMode == .lyrics {
                    if wordsFull {
                        // Kilit panelleri tamamen saydam piksellere gelen tıklamayı alttaki kilit ekranına bırakır;
                        // göze görünmeyen %1,2'lik doku bu alanı tıklanabilir yapar (önizleme penceresinde gerekmez).
                        Button { model.cycleScene() } label: { LockHitSurface().contentShape(Rectangle()) }
                            .buttonStyle(.plain).focusable(false)
                            .frame(width: layout.words.width, height: layout.words.height)
                            .position(x: layout.words.midX, y: layout.words.midY)
                            .accessibilityLabel("Şarkı sözleri").accessibilityHint("Plağa dön")
                        LyricsFooter(model: model, scale: s)
                            .frame(width: layout.lyrics.width, height: layout.lyrics.height, alignment: .bottomLeading)
                            .position(x: layout.lyrics.midX, y: layout.lyrics.midY)
                            .transition(.opacity)
                    } else {
                        // Sözlere tek tıklama başa (plak / turntable) döner; kaynak bağlantıları ve sayfa düğmeleri önceliklidir.
                        LyricsColumn(model: model, scale: s)
                            .background(LockHitSurface())
                            .contentShape(Rectangle())
                            .onTapGesture { model.cycleScene() }
                            .accessibilityAction(named: "Plağa dön") { model.cycleScene() }
                            .frame(width: layout.lyrics.width, height: layout.lyrics.height)
                            .position(x: layout.lyrics.midX, y: layout.lyrics.midY)
                            .id(model.track?.id)
                            .transition(.opacity.animation(.easeInOut(duration: 0.5).delay(0.25)))
                    }
                }

                ZStack {
                    if showPlayer {
                        Button { model.selectRecord() } label: {
                            RecordVisual(model: model, presentation: model.sceneMode == .record ? model.recordPresentation : .vinyl)
                                .contentShape(RecordControlShape(circular: model.sceneMode != .record || model.recordPresentation == .vinyl))
                        }.buttonStyle(.plain).focusable(false)
                            .frame(width: layout.recordControl.width, height: layout.recordControl.height)
                            .overlay {
                                if model.sceneMode == .record && model.recordPresentation == .turntable && model.lockShowsRecord {
                                    LockDeckButtons(model: model)
                                }
                            }
                            .transition(.identity)
                    }
                }
                    .frame(width: layout.recordControl.width, height: layout.recordControl.height)
                    .accessibilityLabel(model.sceneMode == .record ? model.recordPresentation.title : "Plak")
                    .accessibilityHint(model.sceneMode == .record ? "Albüm kapağını göster" : "\(model.recordPresentation.title) görünümüne dön")
                    .position(x: layout.recordControl.midX, y: layout.recordControl.midY)
                    .opacity((model.sceneMode == .record && !model.lockShowsRecord) || wordsFull ? 0 : 1)
                    .allowsHitTesting((model.sceneMode != .record || model.lockShowsRecord) && !wordsFull)
                    .accessibilityHidden(wordsFull || (model.sceneMode == .record && !model.lockShowsRecord))
                    .zIndex(model.sceneMode == .record ? 1 : 3)

                ZStack {
                    if showPlayer {
                        Button { model.cycleScene() } label: {
                            ArtworkView(image: model.artwork, missing: model.artworkMissing)
                                .clipShape(RoundedRectangle(cornerRadius: layout.coverRadius, style: .continuous))
                                .overlay(CoverSheen(radius: layout.coverRadius))
                                .shadow(color: .black.opacity(model.sceneMode == .record ? 0.2 : 0.35), radius: model.sceneMode == .record ? 4 * s : 28 * s, y: model.sceneMode == .record ? 2 * s : 20 * s)
                                .id(model.track?.id ?? "none").transition(.opacity.animation(.easeInOut(duration: 0.45)))
                        }.buttonStyle(.plain).focusable(false)
                            .transition(.identity)
                    }
                }
                    .frame(width: layout.cover.width, height: layout.cover.height)
                    .position(x: layout.cover.midX, y: layout.cover.midY)
                    .opacity(wordsFull ? 0 : 1)
                    .allowsHitTesting(!wordsFull).accessibilityHidden(wordsFull)
                    .zIndex(model.sceneMode == .record ? 3 : 2)
                    .accessibilityLabel("Albüm kapağı").accessibilityHint(model.sceneMode == .record ? "Kapağı büyüt" : model.sceneMode == .cover ? "Şarkı sözlerini göster" : "Plağa dön")

                if showHint, model.sceneMode != .lyrics, model.track != nil {
                    Text(model.sceneMode == .record ? "Daha fazlası için kapağa tıkla" : "Sözler için yeniden tıkla")
                        .font(.system(size: 13 * s, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                        .position(x: layout.hint.x, y: layout.hint.y).allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .task(id: wordsFull) {
                guard wordsFull else { playerHidden = false; return }
                guard !playerHidden else { return }
                do {
                    try await Task.sleep(for: .seconds(SceneMotion.geometryDuration))
                    try Task.checkCancellation()
                    playerHidden = true
                } catch { /* Geçiş sırasında tekrar açıldı. */ }
            }
            .animation(SceneMotion.geometry, value: model.sceneMode)
            .animation(SceneMotion.geometry, value: model.lyricStyle)
            .animation(SceneMotion.geometry, value: model.lockShowsRecord)
            .animation(model.motionReduced ? nil : .easeOut(duration: 0.2), value: model.recordPresentation)
        }
    }
}

/// Kilit ekranında tıklanması gereken ama boş görünen alanlar için neredeyse saydam yüzey.
/// WindowServer saydamlığı sıfır olan pikselleri tıklamaya kapalı sayar; 3/255 saydamlık gözle seçilmez.
struct LockHitSurface: View {
    var body: some View { Color.black.opacity(0.012).allowsHitTesting(true) }
}

/// Kapağın üzerindeki ince parlama ve iç çizgi (referanstaki kapak cilası).
struct CoverSheen: View {
    var radius: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [.white.opacity(0.07), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.28)))
            shape.fill(RadialGradient(colors: [.white.opacity(0.16), .clear], center: UnitPoint(x: 0.14, y: 0), startRadius: 0, endRadius: radius * 9))
            shape.strokeBorder(.white.opacity(0.14), lineWidth: 1)
        }.blendMode(.screen).allowsHitTesting(false)
    }
}

/// Kilit ekranındaki satır satır söz sütunu: etkin satır beyaz, diğerleri soluk; liste etkin
/// satırı ortada tutacak şekilde 0,9 saniyede kayar; üst ve alt kenarlar solar.
struct LockLinesLyrics: View {
    @ObservedObject var model: AppModel
    var scale: CGFloat
    var alignment: HorizontalAlignment = .leading
    var body: some View {
        TimelineView(PlaybackSchedule(interval: 1.0 / 30, running: model.playing && !model.lyrics.isEmpty)) { timeline in
            let active = LRCParser.activeIndex(in: model.lyrics, at: model.lyricPosition(at: timeline.date)) ?? -1
            GeometryReader { g in
                if !model.plainLyrics.isEmpty && model.lyrics.isEmpty {
                    PlainLyricsColumn(text: model.plainLyrics, scale: scale, alignment: alignment, tint: Color(nsColor: model.lyricTint), onLight: model.lyricBackground == .white)
                        .frame(width: g.size.width, height: g.size.height).id(model.track?.id)
                } else if model.lyrics.isEmpty { emptyState.frame(width: g.size.width, height: g.size.height) }
                else {
                    LinesColumn(lines: model.lyrics, active: active, scale: scale, alignment: alignment, tint: Color(nsColor: model.lyricTint), onLight: model.lyricBackground == .white, height: g.size.height, reducedMotion: model.motionReduced)
                        .frame(width: g.size.width, height: g.size.height, alignment: .top).clipped()
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16), .init(color: .black, location: 0.84), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                }
            }
        }
    }
    @ViewBuilder private var emptyState: some View {
        VStack(alignment: alignment, spacing: 10 * scale) {
            Text(emptyTitle).font(.system(size: 26 * scale, weight: .bold)).foregroundStyle((model.lyricBackground == .white ? Color.black : .white).opacity(0.9))
            Text(emptyDetail).font(.system(size: 14 * scale, weight: .medium)).foregroundStyle((model.lyricBackground == .white ? Color.black : .white).opacity(0.55)).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment == .leading ? .leading : .center)
    }
    private var emptyTitle: String {
        switch model.lyricsService.status {
        case .loading: return "Sözler aranıyor…"
        case .instrumental: return "Enstrümantal"
        case .disabled: return "Söz arama kapalı"
        case .failed, .rateLimited: return "Sözlere ulaşılamadı"
        default: return "Söz bulunamadı"
        }
    }
    private var emptyDetail: String {
        switch model.lyricsService.status {
        case .loading: return "Şarkı adı, sanatçı, albüm ve süre LRCLIB’e soruluyor."
        case .instrumental: return "Kaynak bu kaydı sözsüz olarak işaretliyor."
        case .disabled: return "Tını ayarlarından çevrimiçi aramayı aç veya yerel bir LRC dosyası ekle."
        case .failed: return "İnternet bağlantını kontrol et. Önbellekteki ve yerel sözler çevrimdışı çalışır."
        case .rateLimited: return "Kaynak bir süre beklenmesini istiyor."
        case .unsynced: return "Yalnızca zamanlanmamış metin var; satır eşlemesi yapılamıyor."
        default: return "Bu kayıt için adı, sanatçısı ve süresi uyan zamanlı söz yok."
        }
    }
}

private struct LinesColumn: View {
    let lines: [TimedLyric]
    let active: Int
    let scale: CGFloat
    let alignment: HorizontalAlignment
    let tint: Color
    let onLight: Bool
    let height: CGFloat
    var reducedMotion = false
    @State private var heights: [Int: CGFloat] = [:]
    var body: some View {
        let window = max(0, active - 2)..<min(lines.count, max(0, active) + 3)
        VStack(alignment: alignment, spacing: 0) {
            ForEach(Array(window), id: \.self) { index in
                Text(lines[index].text.isEmpty ? "♪" : lines[index].text)
                    .font(.system(size: 30 * scale, weight: .bold)).tracking(-0.3).lineSpacing(2)
                    .foregroundStyle(index == active ? tint : (onLight ? Color.black : .white).opacity(0.36))
                    .multilineTextAlignment(alignment == .leading ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 19 * scale)
                    .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
                    .background(GeometryReader { p in Color.clear.preference(key: LineHeights.self, value: [index: p.size.height]) })
                    .transaction { $0.animation = nil }
            }
        }
        .onPreferenceChange(LineHeights.self) { heights = $0 }
        .offset(y: offset(window: window))
        .animation(reducedMotion ? nil : .timingCurve(0.32, 0.72, 0, 1, duration: 0.24), value: active)
    }
    /// Etkin satır sağ sütunun ortasında; komşu iki satır üstte ve altta kalır.
    private func offset(window: Range<Int>) -> CGFloat {
        let fallback = 30 * scale * 1.22 + 38 * scale
        var y: CGFloat = 0
        for index in window where index < max(0, active) { y += heights[index] ?? fallback }
        let own = heights[max(0, active)] ?? fallback
        return height * 0.5 - y - own / 2
    }
}
private struct LineHeights: PreferenceKey {
    static let defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) { value.merge(nextValue()) { $1 } }
}

// MARK: - Sahne arka planı ve saat

/// Kapak ve söz görünümlerinde “albüm duvar kâğıdı olur”: bulanık kapak 1,6 saniyede belirir.
/// Alt bölüm, parola ve Touch ID alanı görünür kalsın diye saydamlaşır.
struct AlbumBackdrop: View {
    var image: NSImage?
    var dim: Double = 0.18
    var fadeBottom = true
    var tint = Color(red: 0.12, green: 0.08, blue: 0.16)
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    var body: some View {
        GeometryReader { g in
            ZStack {
                tint
                if let image {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                        .frame(width: g.size.width * 1.12, height: g.size.height * 1.12).position(x: g.size.width / 2, y: g.size.height / 2)
                        .id(ObjectIdentifier(image))
                        .transition(.opacity)
                }
                Color.black.opacity(dim)
            }
            .frame(width: g.size.width, height: g.size.height).clipped()
            .animation(animated && !reducedMotion ? .easeInOut(duration: 0.65) : nil, value: image.map(ObjectIdentifier.init))
            .mask(fadeBottom ? AnyView(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.80), .init(color: .clear, location: 0.93)], startPoint: .top, endPoint: .bottom)) : AnyView(Color.black))
        }.allowsHitTesting(false)
    }
}

/// Arka plan sistem saatini örttüğünde aynı yerde çizilen tarih ve saat.
struct SceneClock: View {
    var scale: CGFloat
    var onLight = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            // Sistem saatinin kilit ekranındaki yeri ve ölçüsü (1710 × 1107 pt ekranda ölçüldü):
            // tarih ortası yüksekliğin %10,8'inde, saat ortası %19'unda; rakam yüksekliği ≈ 112 pt.
            VStack(spacing: -20 * scale) {
                Text(timeline.date, format: .dateTime.day().month(.abbreviated).weekday(.abbreviated))
                    .font(.system(size: 26 * scale, weight: .semibold)).foregroundStyle((onLight ? Color.black : .white).opacity(0.82))
                Text(timeline.date, format: .dateTime.hour().minute())
                    .font(.system(size: 160 * scale, weight: .bold)).fontWidth(.condensed).tracking(4 * scale)
                    .foregroundStyle((onLight ? Color.black : .white).opacity(0.78))
            }.shadow(color: .black.opacity(0.22), radius: 8, y: 2)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
