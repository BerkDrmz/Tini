import AppKit
import Combine
import SwiftUI
import YankiCore

/// Kelime zamanları ve "Yıldızlar" yerleşimi için önbellek. Görünümler saniyede 30 kez sorduğu
/// için tahmin ve yerleşim yalnızca sözler, şarkı, ekran oranı veya dağınıklık değişince yeniden hesaplanır.
@MainActor final class LyricLayoutCache {
    static let shared = LyricLayoutCache()
    private var wordsKey = ""
    private var words: [WordTimedLine] = []
    private var groupsKey = ""
    private var groups: [ConstellationGroup] = []

    /// Kaynağın gerçek kelime zamanlarını korur; kelimesi olmayan satırları satır zamanından tahmin eder.
    func wordLines(key: String, base: () -> [WordTimedLine]) -> [WordTimedLine] {
        if key != wordsKey {
            words = base().map { $0.words.isEmpty ? EstimatedWordTiming.estimate($0) : $0 }
            wordsKey = key; groupsKey = ""
        }
        return words
    }

    private var eventsKey = ""
    private var events: [TimeInterval] = []
    /// Yıldızlar çizelgesinin olay zamanları (satır + kelime başlangıçları); sözler değişince yeniden hesaplanır.
    func eventTimes(lines: [WordTimedLine], wordsKey: String) -> [TimeInterval] {
        if wordsKey != eventsKey { events = WordEventClock.events(in: lines); eventsKey = wordsKey }
        return events
    }

    func constellation(lines: [WordTimedLine], wordsKey: String, aspect: Double, spread: Double) -> (groups: [ConstellationGroup], key: String) {
        let key = "\(wordsKey)|\(Int((aspect * 20).rounded()))|\(Int((spread * 20).rounded()))"
        if key != groupsKey {
            groups = ConstellationPlanner.plan(lines: lines, aspect: aspect, spread: spread, seed: ConstellationPlanner.seed([wordsKey]))
            groupsKey = key
        }
        return (groups, key)
    }
}

/// Yıldızlar için olay tabanlı zaman çizelgesi: kelimeler hareket ederken saniyede 30 kare, takımyıldız
/// durduğunda bir sonraki kelimeden biraz öncesine kadar (en çok 1 sn) uyur. Şarkı zamanı, çizelge
/// kurulduğu andaki konumdan ileri sayılır; model her yeni konum okumasında çizelgeyi yeniden kurar.
/// Kare içeriği yine gerçek konumdan hesaplanır, çizelge yalnızca ne zaman çizileceğini belirler.
struct LyricEventSchedule: TimelineSchedule {
    let events: [TimeInterval]
    let anchorDate: Date
    let anchorTime: TimeInterval
    let playing: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(schedule: self, upcoming: startDate)
    }

    /// Yenileme periyodundaki küçük farklar (ör. 33,32 ms) bir kare atlatmamalı.
    /// Yalnızca durağan aralıklarda bir sonraki olayı bekle.
    func accepts(_ tick: Date, after date: Date) -> Bool {
        guard playing, tick > date else { return false }
        let position = anchorTime + date.timeIntervalSince(anchorDate)
        let wait = WordEventClock.delay(after: position, events: events)
        return wait <= WordEventClock.frame || tick.timeIntervalSince(date) >= wait
    }

    struct Entries: Sequence, IteratorProtocol {
        let schedule: LyricEventSchedule
        var upcoming: Date
        mutating func next() -> Date? {
            let date = upcoming
            let time = schedule.anchorTime + date.timeIntervalSince(schedule.anchorDate)
            let wait = schedule.playing ? WordEventClock.delay(after: time, events: schedule.events) : WordEventClock.maxWait
            upcoming = date.addingTimeInterval(wait)
            return date
        }
    }
}

/// Kilitte zaten çalışan ritim ışığıyla aynı ekran yenilemesini kullan.
/// Bildirim yalnızca söz katmanını etkiler. AppModel ve kapak yeniden çizilmez.
@MainActor final class StarPulseClock {
    let frames = PassthroughSubject<Date, Never>()
    func tick(at date: Date) { frames.send(date) }
}

struct StarTimeline<Content: View>: View {
    let schedule: LyricEventSchedule
    let clock: StarPulseClock?
    let pulse: Bool
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        if pulse, let clock {
            LinkedStars(schedule: schedule, clock: clock, content: content)
        } else if pulse {
            // Önizlemede ritim ışığı bu SwiftUI çizelgesini kullanıyor.
            TimelineView(.animation(minimumInterval: WordEventClock.frame)) { content($0.date) }
        } else {
            TimelineView(schedule) { content($0.date) }
        }
    }
}

private struct LinkedStars<Content: View>: View {
    let schedule: LyricEventSchedule
    let clock: StarPulseClock
    let content: (Date) -> Content
    @State private var frame = Date.distantPast

    var body: some View {
        // Konum veya şarkı değiştiğinde önceki karenin tarihiyle geriye gitme.
        let date = max(frame, schedule.anchorDate)
        content(date)
            .onReceive(clock.frames) { tick in
                if schedule.accepts(tick, after: date) { frame = tick }
            }
    }
}

/// "Yıldızlar" stilinin çizimi. Hareketin tamamı şarkının konumundan hesaplanır (SwiftUI
/// animasyonu yok): duraklatınca donar, ileri sarınca doğru kareye atlar, CPU'yu az kullanır.
struct ConstellationCanvas: View, Equatable {
    let groups: [ConstellationGroup]
    /// Takımyıldızların kimliği (sözler + ekran oranı + dağınıklık); karşılaştırma için.
    let groupsKey: String
    /// Hareket bittiğinde donan zaman (bkz. `ConstellationPlanner.frameTime`): değişmezse yeniden çizilmez.
    let time: TimeInterval
    let tint: NSColor
    let onLight: Bool
    let reduced: Bool
    var monitor: StarFrameMonitor? = nil
    var audit: VocalTimingAudit? = nil
    var outputLatency = 0.0
    var body: some View {
        // İki katman: yerine oturmuş yıldızlar/çizgiler/etiketler yalnızca yeni bir yıldız yerine
        // oturduğunda çizilir; her karede yalnızca hareket eden birkaç öğe (yeni çizgi, nişangâh,
        // etkin kelime, söne eski takımyıldız) çizilir.
        let index = ConstellationPlanner.groupIndex(in: groups, at: time)
        let settled = index >= 0 ? ConstellationPlanner.settledCount(in: groups[index], at: time) : 0
        ZStack {
            ConstellationLayer(groups: groups, groupsKey: groupsKey, groupIndex: index, part: .settled(settled), time: time, tint: tint, onLight: onLight, reduced: reduced)
                .equatable()
            ConstellationLayer(groups: groups, groupsKey: groupsKey, groupIndex: index, part: .moving(settled), time: time, tint: tint, onLight: onLight, reduced: reduced, monitor: monitor, audit: audit, outputLatency: outputLatency)
                .equatable()
        }
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
    }
    static func == (a: ConstellationCanvas, b: ConstellationCanvas) -> Bool {
        a.time == b.time && a.groupsKey == b.groupsKey && a.onLight == b.onLight && a.reduced == b.reduced && a.monitor === b.monitor && a.audit === b.audit && a.outputLatency == b.outputLatency && a.tint == b.tint
    }
    private var accessibilityText: String {
        let index = ConstellationPlanner.groupIndex(in: groups, at: time)
        guard index >= 0 else { return "Sözler az sonra başlayacak" }
        return groups[index].stars.filter { $0.start <= time }.map(\.text).joined(separator: " ")
    }
}

enum ConstellationPart: Equatable { case settled(Int), moving(Int) }

private struct ConstellationLayer: View, Equatable {
    let groups: [ConstellationGroup]
    let groupsKey: String
    let groupIndex: Int
    let part: ConstellationPart
    let time: TimeInterval
    let tint: NSColor
    let onLight: Bool
    let reduced: Bool
    var monitor: StarFrameMonitor? = nil
    var audit: VocalTimingAudit? = nil
    var outputLatency = 0.0
    @State private var labels = StarLabelCache()

    var body: some View {
        let cache = labels
        // Çizim ana iş parçacığını bekletmeden arka planda yapılır.
        return Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { context, size in
            if (monitor != nil || audit != nil), groupIndex >= 0,
               let star = groups[groupIndex].stars.last(where: { $0.start <= time }) {
                audit?.draw(reference: star.start, position: time, latency: outputLatency, reduced: reduced)
                monitor?.record(position: time, key: groupsKey, moving: !reduced && time < star.start + ConstellationPlanner.settleDuration)
            }
            var painter = ConstellationPainter(groups: groups, time: time, tint: tint, onLight: onLight, reduced: reduced, size: size, part: part, labels: cache, groupIndex: groupIndex)
            painter.draw(&context)
        }
    }
    static func == (a: ConstellationLayer, b: ConstellationLayer) -> Bool {
        guard a.part == b.part, a.groupIndex == b.groupIndex, a.groupsKey == b.groupsKey, a.onLight == b.onLight, a.reduced == b.reduced, a.monitor === b.monitor, a.audit === b.audit, a.outputLatency == b.outputLatency, a.tint == b.tint else { return false }
        // Durağan katman zamandan bağımsızdır; yalnızca yerine oturan yıldız sayısı değişince çizilir.
        if case .settled = a.part { return true }
        return a.time == b.time
    }
}

// Bir katmana ait, en fazla bir takımyıldızın iki yazı boyutunu tutan önbellek.
// Asenkron Canvas farklı kareleri çizerken yalnızca sözlük erişimini kilitle.
final class StarLabelCache {
    struct Key: Hashable {
        let word: String
        let emphasis: Int
        let active: Bool
        let size: CGSize
        let tint: NSColor
        let onLight: Bool
        let scale: CGFloat
        let locale: Locale
        let dark, contrast, bold, rtl: Bool
        let typeSize: DynamicTypeSize

        init(star: ConstellationStar, active: Bool, size: CGSize, tint: NSColor, onLight: Bool, environment: EnvironmentValues) {
            word = star.text
            emphasis = star.emphasis
            self.active = active
            self.size = size
            self.tint = tint
            self.onLight = onLight
            scale = environment.displayScale
            locale = environment.locale
            dark = environment.colorScheme == .dark
            contrast = environment.colorSchemeContrast == .increased
            bold = environment.legibilityWeight == .bold
            rtl = environment.layoutDirection == .rightToLeft
            typeSize = environment.dynamicTypeSize
        }
    }

    struct Label {
        let text: GraphicsContext.ResolvedText
        let effect: GraphicsContext.ResolvedText?
        let measured: CGSize
        let fontSize: CGFloat
    }

    private let lock = NSLock()
    private var entries: [Key: Label] = [:]

    func label(_ key: Key, make: () -> Label) -> Label {
        if let hit = lock.withLock({ entries[key] }) { return hit }
        let value = make()
        lock.withLock {
            if entries.count >= 2 * ConstellationPlanner.maxStars { entries.removeAll(keepingCapacity: true) }
            entries[key] = value
        }
        return value
    }
}

private struct ConstellationPainter {
    let groups: [ConstellationGroup]
    let time: TimeInterval
    let tint: NSColor
    let onLight: Bool
    let reduced: Bool
    let size: CGSize
    let part: ConstellationPart

    let labels: StarLabelCache
    let groupIndex: Int

    // Ölçüler referanstan: 1 birim = sahne genişliğinin %1'i. Halka yarıçapı 2,6 birim,
    // geçmiş kelimeler 1,0 / 1,45 / 2,2 birim, etkin kelime 2,5 / 3,6 / 6,4 birim.
    private var u: CGFloat { max(2, min(size.width / 100, size.height / 34)) }
    private var ring: CGFloat { 2.6 * u }
    private var accent: Color { Color(nsColor: tint) }
    private var accentLight: Color { Color(nsColor: tint.blended(withFraction: 0.45, of: .white) ?? tint) }
    private var ink: Color {
        onLight ? Color(white: 0.08) : Color(nsColor: (tint.blended(withFraction: 0.72, of: .white) ?? .white))
    }

    mutating func draw(_ context: inout GraphicsContext) {
        let index = groupIndex
        guard index >= 0 else { return }
        let group = groups[index]
        switch part {
        case .settled(let count):
            guard count > 0 else { return }
            drawGroup(group, in: &context, range: 0..<count, withActive: false)
        case .moving(let count):
            let sinceStart = time - group.start
            // Yeni takımyıldız başlarken eskisi kısa sürede söner (referans: ≈ 0,1–0,25 sn).
            if index > 0, sinceStart < 0.28, !reduced {
                var faded = context
                faded.opacity *= max(0, 1 - sinceStart / 0.28)
                drawGroup(groups[index - 1], in: &faded, range: 0..<Int.max, withActive: true)
            }
            drawGroup(group, in: &context, range: count..<Int.max, withActive: true)
        }
    }

    private func point(_ star: ConstellationStar) -> CGPoint {
        CGPoint(x: star.point.x * size.width, y: star.point.y * size.height)
    }

    /// `range`: bu katmanda çizilecek yıldızlar (çizgi, ışık, etiket). `withActive`: nişangâh ve büyük kelime.
    private func drawGroup(_ group: ConstellationGroup, in context: inout GraphicsContext, range: Range<Int>, withActive: Bool) {
        var visible = 0
        for star in group.stars where star.start <= time { visible += 1 }
        guard visible > 0 else { return }
        let stars = group.stars
        let indices = range.clamped(to: 0..<visible)
        let ink = self.ink
        let active = visible - 1

        // 1) Çizgiler: önceki yıldızdan yenisine doğru parlak bir uçla uzar.
        // Parıltılar tam ekran bulanıklaştırma filtresiyle değil (her karede ekran boyu ofscreen katman ve
        // bulanıklaştırma demekti), geniş soluk çizgi / küçük ışık dairesi / kaydırılmış kopya ile çizilir.
        var settled = Path()
        var heads: [CGPoint] = []
        for i in indices {
            let star = stars[i]
            let target = point(star)
            let progress = reduced ? 1 : ease(min(1, max(0, (time - star.start) / 0.3)))
            for link in star.links where link < i {
                let from = point(stars[link])
                let tip = CGPoint(x: from.x + (target.x - from.x) * progress, y: from.y + (target.y - from.y) * progress)
                settled.move(to: from); settled.addLine(to: tip)
                if progress < 1 { heads.append(tip) }
            }
        }
        if !settled.isEmpty && !onLight { context.stroke(settled, with: .color(accent.opacity(0.12)), style: StrokeStyle(lineWidth: max(2, 0.34 * u), lineCap: .round)) }
        if !settled.isEmpty { context.stroke(settled, with: .color(ink.opacity(0.62)), style: StrokeStyle(lineWidth: max(0.8, 0.09 * u), lineCap: .round)) }
        for head in heads {
            if !onLight { context.fill(glowDisc(at: head, radius: 0.9 * u), with: .radialGradient(Gradient(colors: [accent.opacity(0.5), accent.opacity(0)]), center: head, startRadius: 0, endRadius: 0.9 * u)) }
            context.fill(Path(ellipseIn: CGRect(x: head.x - 0.22 * u, y: head.y - 0.22 * u, width: 0.44 * u, height: 0.44 * u)), with: .color(.white.opacity(0.95)))
        }

        // 2) Yıldızlar: dört kollu küçük ışıklar, arkalarında küçük bir ışık dairesi.
        for i in indices where i != active {
            let star = stars[i]
            let length = (star.emphasis == 2 ? 0.8 : 0.58) * u, p = point(star)
            if !onLight { context.fill(glowDisc(at: p, radius: length * 1.25), with: .radialGradient(Gradient(colors: [accent.opacity(0.45), accent.opacity(0)]), center: p, startRadius: 0, endRadius: length * 1.25)) }
            context.fill(sparkle(at: p, length: length, waist: length * 0.13), with: .color(ink))
        }

        // 3) Geçmiş kelimeler: yıldızın hemen altında küçük etiket. Az önce sönen kelime,
        //    büyük hâlinden küçük hâline 0,14 sn'de geçer.
        for i in indices where i != active {
            let star = stars[i]
            let handover = i == active - 1 ? min(1, max(0, (time - stars[active].start) / 0.14)) : 1
            var labelLayer = context
            labelLayer.opacity *= reduced ? 1 : handover
            drawSmallLabel(star, in: &labelLayer)
        }
        guard withActive else { return }
        if active > 0, !reduced {
            let handover = (time - stars[active].start) / 0.14
            if handover < 1 {
                var fading = context
                fading.opacity *= 1 - handover
                drawActiveLabel(stars[active - 1], age: 10, in: &fading)
            }
        }

        // 4) Etkin kelime: nişangâh (halka, uzun artı çizgiler, parlak merkez) ve büyük kelime.
        let current = stars[active]
        drawReticle(at: point(current), age: time - current.start, in: &context)
        drawActiveLabel(current, age: time - current.start, in: &context)
    }

    private func drawSmallLabel(_ star: ConstellationStar, in context: inout GraphicsContext) {
        guard context.opacity > 0 else { return }
        let key = StarLabelCache.Key(star: star, active: false, size: size, tint: tint, onLight: onLight, environment: context.environment)
        let label = labels.label(key) {
            let (fontSize, weight, opacity): (CGFloat, Font.Weight, Double) = switch star.emphasis {
            case 2: (2.2 * u, .heavy, 0.95)
            case 1: (1.45 * u, .bold, 0.92)
            default: (1.2 * u, .semibold, 0.88)
            }
            let label = Text(star.text).font(.system(size: fontSize, weight: weight))
            let text = context.resolve(label.foregroundStyle(ink.opacity(opacity)))
            let measured = text.measure(in: CGSize(width: size.width, height: size.height))
            let effect = onLight ? nil : context.resolve(label.foregroundStyle(Color.black.opacity(0.32)))
            return .init(text: text, effect: effect, measured: measured, fontSize: fontSize)
        }
        let measured = label.measured
        let p = point(star)
        var origin = CGPoint(x: p.x - 0.8 * u, y: p.y + 0.7 * u)
        origin.x = min(max(0.5 * u, origin.x), size.width - measured.width - 0.5 * u)
        if origin.y + measured.height > size.height { origin.y = p.y - 0.7 * u - measured.height }
        if let shadow = label.effect {
            // Açık kapaklarda okunurluk için yumuşak gölge yerine hafif aşağı kaydırılmış koyu kopya.
            context.draw(shadow, in: CGRect(origin: CGPoint(x: origin.x, y: origin.y + max(1, 0.1 * u)), size: measured))
        }
        context.draw(label.text, in: CGRect(origin: origin, size: measured))
    }

    private func drawReticle(at p: CGPoint, age: TimeInterval, in context: inout GraphicsContext) {
        let accentLight = self.accentLight
        let grow = reduced ? 1 : overshoot(min(1, max(0, age / 0.22)))
        let radius = ring * (0.35 + 0.65 * grow)
        let appear = reduced ? 1 : min(1, max(0, age / 0.12))
        let settle = reduced ? 1 : ease(min(1, max(0, age / ConstellationPlanner.settleDuration)))
        var layer = context
        layer.opacity *= appear
        // Yumuşak iç ışık
        let glowRect = CGRect(x: p.x - radius * 1.35, y: p.y - radius * 1.35, width: radius * 2.7, height: radius * 2.7)
        layer.fill(Path(ellipseIn: glowRect), with: .radialGradient(Gradient(colors: [accent.opacity(onLight ? 0.10 : 0.22), accent.opacity(0)]), center: p, startRadius: 0, endRadius: radius * 1.35))
        // Uzun artı çizgileri: belirdiği anda uzun, sonra halkanın biraz dışına kısalır.
        let horizontal = radius * (1.4 + 3.2 * (1 - settle)), vertical = radius * (1.4 + 1.7 * (1 - settle))
        let crossOpacity = 0.3 + 0.45 * (1 - settle)
        let crossWidth = max(0.6, 0.07 * u)
        var h = Path(); h.move(to: CGPoint(x: p.x - horizontal, y: p.y)); h.addLine(to: CGPoint(x: p.x + horizontal, y: p.y))
        var v = Path(); v.move(to: CGPoint(x: p.x, y: p.y - vertical)); v.addLine(to: CGPoint(x: p.x, y: p.y + vertical))
        let fade = Gradient(stops: [.init(color: accentLight.opacity(0), location: 0), .init(color: accentLight.opacity(crossOpacity), location: 0.5), .init(color: accentLight.opacity(0), location: 1)])
        layer.stroke(h, with: .linearGradient(fade, startPoint: CGPoint(x: p.x - horizontal, y: p.y), endPoint: CGPoint(x: p.x + horizontal, y: p.y)), lineWidth: crossWidth)
        layer.stroke(v, with: .linearGradient(fade, startPoint: CGPoint(x: p.x, y: p.y - vertical), endPoint: CGPoint(x: p.x, y: p.y + vertical)), lineWidth: crossWidth)
        // Halka ve merkez yıldız
        let circle = Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
        if !onLight { layer.stroke(circle, with: .color(accent.opacity(0.28)), lineWidth: max(2.4, 0.55 * u)) }
        layer.stroke(circle, with: .color(accentLight.opacity(0.92)), lineWidth: max(0.9, 0.12 * u))
        if !onLight { layer.fill(glowDisc(at: p, radius: radius * 0.5), with: .radialGradient(Gradient(colors: [accent.opacity(0.7), accent.opacity(0)]), center: p, startRadius: 0, endRadius: radius * 0.5)) }
        let star = sparkle(at: p, length: radius * 0.62, waist: radius * 0.075)
        layer.fill(star, with: .radialGradient(Gradient(colors: [.white, accentLight]), center: p, startRadius: 0, endRadius: radius * 0.62))
    }

    private func drawActiveLabel(_ star: ConstellationStar, age: TimeInterval, in context: inout GraphicsContext) {
        let key = StarLabelCache.Key(star: star, active: true, size: size, tint: tint, onLight: onLight, environment: context.environment)
        let label = labels.label(key) {
            let base: CGFloat = switch star.emphasis { case 2: 6.4 * u; case 1: 3.6 * u; default: 2.5 * u }
            var fontSize = base
            var text = resolveActive(star.text, size: fontSize, in: context)
            var measured = text.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
            if measured.width > size.width * 0.8 {
                fontSize *= size.width * 0.8 / measured.width
                text = resolveActive(star.text, size: fontSize, in: context)
                measured = text.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
            }
            let effect = onLight ? nil : context.resolve(Text(star.text).font(.system(size: fontSize, weight: .heavy))
                .kerning(-fontSize * 0.012).foregroundStyle(accent))
            return .init(text: text, effect: effect, measured: measured, fontSize: fontSize)
        }
        let measured = label.measured
        let p = point(star)
        var origin = CGPoint(x: p.x - 0.35 * ring - measured.width / 2, y: p.y + 1.2 * ring)
        origin.x = min(max(1.5 * u, origin.x), size.width - measured.width - 1.5 * u)
        if origin.y + measured.height > size.height - 0.3 * u { origin.y = p.y - 1.2 * ring - measured.height }
        let appear = reduced ? 1 : ease(min(1, max(0, age / 0.18)))
        let scale = 0.86 + 0.14 * appear
        var layer = context
        layer.opacity *= appear
        let center = CGPoint(x: origin.x + measured.width / 2, y: origin.y + measured.height / 2)
        layer.translateBy(x: center.x, y: center.y); layer.scaleBy(x: scale, y: scale); layer.translateBy(x: -center.x, y: -center.y)
        if let glow = label.effect {
            var halo = layer
            halo.opacity *= 0.15
            let radius = label.fontSize * 0.07
            for k in 0..<8 {
                let angle = Double(k) * .pi / 4
                halo.draw(glow, in: CGRect(origin: CGPoint(x: origin.x + radius * cos(angle), y: origin.y + radius * sin(angle)), size: measured))
            }
        }
        layer.draw(label.text, in: CGRect(origin: origin, size: measured))
    }
    private func glowDisc(at p: CGPoint, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
    }

    private func resolveActive(_ word: String, size: CGFloat, in context: GraphicsContext) -> GraphicsContext.ResolvedText {
        context.resolve(Text(word).font(.system(size: size, weight: .heavy)).kerning(-size * 0.012)
            .foregroundStyle(LinearGradient(colors: [accentLight, accent], startPoint: .top, endPoint: .bottom)))
    }

    private func sparkle(at p: CGPoint, length: CGFloat, waist: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: p.x, y: p.y - length))
        path.addLine(to: CGPoint(x: p.x + waist, y: p.y - waist))
        path.addLine(to: CGPoint(x: p.x + length, y: p.y))
        path.addLine(to: CGPoint(x: p.x + waist, y: p.y + waist))
        path.addLine(to: CGPoint(x: p.x, y: p.y + length))
        path.addLine(to: CGPoint(x: p.x - waist, y: p.y + waist))
        path.addLine(to: CGPoint(x: p.x - length, y: p.y))
        path.addLine(to: CGPoint(x: p.x - waist, y: p.y - waist))
        path.closeSubpath()
        return path
    }
    private func ease(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
    private func overshoot(_ x: Double) -> Double {
        let c1 = 1.70158, c3 = c1 + 1
        return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
    }
}

/// Sözlerin kaynağı. Zamanların tahmini olduğu bilgisi kullanıcının isteğiyle ekranda değil,
/// Ayarlar → Sözler bölümündeki kaynak satırında gösterilir.
struct LyricsFooter: View {
    @ObservedObject var model: AppModel
    var scale: CGFloat
    var interactive = true
    var body: some View {
        let onLight = model.lyricBackground == .white
        VStack(alignment: .leading, spacing: 4 * scale) {
            LyricsAttribution(service: model.lyricsService, scale: scale, onLight: onLight)
        }
        .shadow(color: .black.opacity(onLight ? 0 : 0.35), radius: 3, y: 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(interactive)
    }
}
