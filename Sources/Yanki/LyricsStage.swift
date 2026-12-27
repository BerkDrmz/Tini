import AppKit
import SwiftUI
import YankiCore

/// Every lock lyric style shares a bounded right column beside the album cover.
struct LyricsColumn: View {
    @ObservedObject var model: AppModel
    var scale: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            Group {
                if model.lyricStyle == .lines || model.lyrics.isEmpty {
                    LockLinesLyrics(model: model, scale: scale)
                } else {
                    LyricsStage(model: model, embeddedBackground: false, showsFooter: false)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            LyricsFooter(model: model, scale: scale)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()

    }
}

/// Sözlerin tam ekran sahnesi: Büyük Sözler, Mercek, Yıldızlar ve Terminal.
/// Kaynak kelime zamanı verirse onlar kullanılır; vermezse kelimeler satır zamanından tahmin edilir
/// ve bu, sahnenin altında "tahmini" diye yazılır.
struct LyricsStage: View {
    @ObservedObject var model: AppModel
    var embeddedBackground = true
    /// Kelimelerin çizileceği dikey aralık (ekran yüksekliğinin oranı). Kilit ekranında saat ve parola alanı dışarıda kalır.
    var band: ClosedRange<CGFloat> = 0...1
    /// Sol alttaki kaynak ve tahmin notu. Kilit ekranında bu not tıklanabilsin diye oynatıcı panelinde çizilir.
    var showsFooter = true
    var frameMonitor: StarFrameMonitor? = nil
    var pulseClock: StarPulseClock? = nil
    var body: some View {
        GeometryReader { g in
            ZStack {
                if embeddedBackground {
                    LyricsBackground(model: model, fullScreen: true).frame(width: g.size.width, height: g.size.height).ignoresSafeArea()
                }
                words.frame(width: g.size.width, height: g.size.height * (band.upperBound - band.lowerBound))
                    .position(x: g.size.width / 2, y: g.size.height * (band.lowerBound + band.upperBound) / 2)
                if showsFooter {
                    LyricsFooter(model: model, scale: max(0.8, min(1.4, g.size.width / 1710)), interactive: false)
                        .frame(width: g.size.width * 0.42, alignment: .bottomLeading)
                        .position(x: g.size.width * 0.06 + g.size.width * 0.21, y: g.size.height - 34)
                }
            }.frame(width: g.size.width, height: g.size.height).clipped()
        }.ignoresSafeArea().id(model.track?.id)
    }
    @ViewBuilder private var words: some View {
        ZStack {
            if model.lyrics.isEmpty || model.lyricStyle == .lines {
                LockLinesLyrics(model: model, scale: 1, alignment: .center).padding(.horizontal, 80)
            } else if model.lyricStyle == .stars {
                stars
            } else {
                TimelineView(PlaybackSchedule(interval: 1.0 / 30, running: model.playing && !model.lyrics.isEmpty)) { timeline in
                    wordFrame(at: timeline.date)
                }
            }
        }
    }

    // Yerleşimi, söz kaynağını ve görünüm ayarlarını yalnızca model veya boyut değişince oku.
    // Zamanı önbelleğe alma: konum, çıkış gecikmesi ve kalibrasyon her karede canlı kalır.
    private var stars: some View {
        let audit = model.vocalSync.enabled && model.playing ? model.vocalSync.timingAudit : nil
        let latency = model.outputLatency.seconds
        let lines = model.wordLines
        let key = model.wordLinesKey()
        let tint = model.lyricTint
        let light = model.lyricBackground == .white
        let reduced = model.motionReduced
        let now = Date()
        let schedule = LyricEventSchedule(events: LyricLayoutCache.shared.eventTimes(lines: lines, wordsKey: key),
                                          anchorDate: now, anchorTime: model.lyricPosition(at: now), playing: model.playing)
        return GeometryReader { g in
            let plan = LyricLayoutCache.shared.constellation(lines: lines, wordsKey: key,
                aspect: g.size.width / max(1, g.size.height), spread: model.lyricScatter)
            StarTimeline(schedule: schedule, clock: pulseClock,
                         pulse: model.glowEnabled && model.glowMotion == .pulse && model.playing && !reduced) { date in
                let time = model.lyricPosition(at: date)
                let cursor = LyricCursor.find(in: lines, at: time)
                if cursor.showsConstellation {
                    ConstellationCanvas(groups: plan.groups, groupsKey: plan.key,
                        time: ConstellationPlanner.frameTime(in: plan.groups, at: time),
                        tint: tint, onLight: light, reduced: reduced, monitor: frameMonitor,
                        audit: audit, outputLatency: latency).equatable()
                } else {
                    interlude(cursor)
                }
            }
        }
    }

    @ViewBuilder private func wordFrame(at date: Date) -> some View {
        let time = model.lyricPosition(at: date)
        let lines = model.wordLines
        let cursor = LyricCursor.find(in: lines, at: time)
        if model.lyricStyle == .lens, cursor.line >= 0, !cursor.inBreak,
                  lines[cursor.line].words.first?.estimated == true {
            // A line timestamp is authoritative only for the line, not its individual words.
            GeometryReader { g in
                Text(lines[cursor.line].text)
                    .font(.system(size: min(g.size.height * 0.19, g.size.width * 0.085), weight: .heavy))
                    .foregroundStyle(Color(nsColor: model.lyricTint))
                    .multilineTextAlignment(.center).lineLimit(4).minimumScaleFactor(0.45)
                    .padding(.horizontal, g.size.width * 0.05)
                    .frame(width: g.size.width, height: g.size.height)
            }
        } else if cursor.inBreak || cursor.line < 0 {
            interlude(cursor)
        } else {
            WordStage(lines: lines, cursor: cursor, style: model.lyricStyle, tint: model.lyricTint,
                  onLight: model.lyricBackground == .white, scatter: model.lyricScatter, tilt: model.lyricTilt,
                  pictures: model.lyricPictures, cover: model.lyricCoverInside ? model.artwork : nil, reduced: model.motionReduced)
            .equatable()
        }
    }

    @ViewBuilder private func interlude(_ cursor: LyricCursor) -> some View {
        if cursor.inBreak {
            Image(systemName: "music.note").font(.system(size: 28, weight: .medium))
                .foregroundStyle(Color(nsColor: model.lyricTint).opacity(0.68))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 14) {
                Text("Sözler az sonra başlayacak").font(.system(size: 14, weight: .medium)).opacity(0.6)
                Text(model.lyrics.first?.text ?? "").font(.system(size: 28, weight: .bold)).multilineTextAlignment(.center)
            }.foregroundStyle(Color(nsColor: model.lyricTint)).padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct LyricsBackground: View {
    @ObservedObject var model: AppModel
    var coverDim: Double = 0.22
    /// Tam ekran kelime stillerinde sözler ekranın ortasındadır: soldan sağa koyulaşan sütun gölgesi
    /// yerine kenarlara doğru hafif kararan eşit bir örtü kullanılır.
    var fullScreen = false
    var body: some View {
        switch model.lyricBackground {
        case .black: Color.black
        case .white: Color(white: 0.97)
        case .cover: AlbumBackdrop(image: model.backdrop, dim: coverDim, fadeBottom: false, tint: model.color, animated: !model.motionReduced)
        case .cinematic:
            CinematicArtworkView(image: model.ambientArtwork, blurred: model.backdrop, playing: model.playing, reducedMotion: model.motionReduced, fit: fullScreen)
                .overlay {
                    if fullScreen {
                        RadialGradient(colors: [.black.opacity(0.22), .black.opacity(0.5)], center: .center, startRadius: 0, endRadius: 900)
                    } else {
                        LinearGradient(stops: [.init(color: .black.opacity(0.20), location: 0), .init(color: .black.opacity(0.25), location: 0.38), .init(color: .black.opacity(0.62), location: 0.68), .init(color: .black.opacity(0.70), location: 1)], startPoint: .leading, endPoint: .trailing)
                    }
                }
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.15), .clear, .black.opacity(0.32)], startPoint: .top, endPoint: .bottom)
                }
        case .aura:
            ZStack {
                Color(red: 0.03, green: 0.03, blue: 0.07)
                DriftingBlobs(colors: model.palette.isEmpty ? [model.accent] : model.palette, animated: !model.motionReduced && model.playing).opacity(0.8)
            }
        }
    }
}

struct LyricCursor: Equatable {
    var line: Int
    var word: Int
    var inBreak = false
    var showsConstellation: Bool { line >= 0 && !inBreak }
    /// O anda söylenen satır ve kelime. Şarkı başlamadan önce (−1, −1).
    static func find(in lines: [WordTimedLine], at time: TimeInterval) -> LyricCursor {
        guard !lines.isEmpty, time >= lines[0].start else { return LyricCursor(line: -1, word: -1) }
        var low = 0, high = lines.count - 1
        while low < high { let mid = (low + high + 1) / 2; if lines[mid].start <= time { low = mid } else { high = mid - 1 } }
        let line = lines[low]
        let words = line.words
        // Short breaths can hold the last word. Never hold it across an instrumental.
        let next = low + 1 < lines.count ? lines[low + 1].start : .infinity
        // For LRC, the end is normally the next line's start, even across
        // long instrumental passages. Never shorten an authored word.
        var end = line.end
        if let last = words.last, last.estimated { end = min(end, last.start + 8) }
        if next - end >= 1.4, time >= end + 0.24 {
            return LyricCursor(line: low, word: -1, inBreak: true)
        }
        var index = -1
        for (i, word) in words.enumerated() where word.start <= time { index = i }
        return LyricCursor(line: low, word: index)
    }
}

private struct FlatWord: Equatable { let text: String; let line: Int; let word: Int }

struct WordStage: View, Equatable {
    let lines: [WordTimedLine]
    let cursor: LyricCursor
    let style: LyricStyle
    let tint: NSColor
    let onLight: Bool
    let scatter: Double
    let tilt: Double
    let pictures: Bool
    let cover: NSImage?
    let reduced: Bool

    static func == (a: WordStage, b: WordStage) -> Bool {
        a.cursor == b.cursor && a.style == b.style && a.tint == b.tint && a.onLight == b.onLight && a.scatter == b.scatter
            && a.tilt == b.tilt && a.pictures == b.pictures && a.cover === b.cover && a.reduced == b.reduced && a.lines == b.lines
    }

    var body: some View {
        GeometryReader { g in
            switch style {
            case .lines: EmptyView()
            case .bigWords: bigWords(size: g.size)
            case .lens: lens(size: g.size)
            case .stars: stars(size: g.size)
            case .terminal: terminal(size: g.size)
            }
        }
    }

    // MARK: Ortak
    private var color: Color { Color(nsColor: tint) }
    private var plain: Color { onLight ? .black : .white }
    private func word(_ line: Int, _ index: Int) -> String? {
        guard lines.indices.contains(line), lines[line].words.indices.contains(index) else { return nil }
        return lines[line].words[index].text.trimmingCharacters(in: .whitespaces)
    }
    private var current: String? { word(cursor.line, cursor.word) }
    private var previous: String? {
        if cursor.word > 0 { return word(cursor.line, cursor.word - 1) }
        guard cursor.line > 0, let last = lines[cursor.line - 1].words.indices.last else { return nil }
        return word(cursor.line - 1, last)
    }
    private var next: String? {
        if let same = word(cursor.line, cursor.word + 1) { return same }
        return word(cursor.line + 1, 0)
    }
    private var key: String { "\(cursor.line)-\(cursor.word)" }
    /// Yazı boyutlarının ölçüsü: sahne kapağın yanındaki sütun olsa da tam ekran olsa da kelimeler
    /// ekranda aynı büyüklükte görünsün diye genişlik ile yüksekliğin 1,6 katının büyüğü.
    private func reference(_ size: CGSize) -> CGFloat { max(size.width, size.height * 1.6) }
    /// Kelimeye bağlı, her çalışta aynı kalan −1…1 arası sayı.
    private func jitter(_ salt: Int, line: Int? = nil, word: Int? = nil) -> Double {
        var value = UInt64(truncatingIfNeeded: (line ?? cursor.line) &* 73_856_093 ^ (word ?? cursor.word) &* 19_349_663 ^ salt &* 83_492_791)
        value ^= value >> 33; value = value &* 0xff51afd7ed558ccd; value ^= value >> 33
        return Double(value % 2000) / 1000 - 1
    }
    private var pop: Animation { reduced ? .easeOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.68) }
    /// Uzun kelimeler taşmasın diye yazı boyutu kelime uzunluğuna göre küçülür.
    private func fitted(_ base: CGFloat, text: String, width: CGFloat, factor: CGFloat = 0.6) -> CGFloat {
        let needed = CGFloat(max(1, text.count)) * base * factor
        return needed > width ? base * width / needed : base
    }

    // MARK: Büyük Sözler
    // Oranlar sitedeki örnekten: önceki kelime ana kelimenin %34'ü kadar ve bir yazı boyu yukarıda,
    // sonraki kelime %36'sı kadar ve 0,74 yazı boyu aşağıda. Ana kelime genişliğin en çok %14'ü yazı boyunda.
    @ViewBuilder private func bigWords(size: CGSize) -> some View {
        let h = size.height, reach = size.width * 0.20 * scatter
        let base = min(h * 0.32, reference(size) * 0.14), mid = h * 0.5
        ZStack {
            if let previous {
                Text(previous).font(.system(size: fitted(base * 0.34, text: previous, width: size.width * 0.5), weight: .heavy))
                    .foregroundStyle(color.opacity(0.55))
                    .position(x: size.width / 2 + reach * jitter(1) * 0.5, y: mid - base).id("p" + key).transition(.opacity)
            }
            if let current {
                let font = fitted(base, text: current, width: size.width * 0.78)
                HStack(spacing: font * 0.14) {
                    if current == "♪" { Image(systemName: "music.note").font(.system(size: font * 0.8, weight: .heavy)).foregroundStyle(color) }
                    else { bigWord(current, size: font) }
                    if pictures, let symbol = LyricPictures.symbol(for: current) {
                        Image(systemName: symbol).font(.system(size: font * 0.52, weight: .bold)).foregroundStyle(color)
                    }
                }
                .shadow(color: color.opacity(onLight ? 0 : 0.42), radius: base * 0.1)
                .rotationEffect(.degrees(reduced ? 0 : 9 * tilt * jitter(2)))
                .position(x: size.width / 2 + reach * jitter(3), y: mid + base * 0.12 * scatter * jitter(4))
                .id("c" + key).transition(.scale(scale: reduced ? 1 : 0.82).combined(with: .opacity))
            }
            if let next {
                Text(next).font(.system(size: fitted(base * 0.36, text: next, width: size.width * 0.5), weight: .bold)).italic()
                    .foregroundStyle(plain).shadow(color: .black.opacity(onLight ? 0 : 0.35), radius: 6, y: 2)
                    .position(x: size.width / 2 + reach * jitter(5) * 0.5, y: mid + base * 0.74).id("n" + key).transition(.opacity)
            }
        }.animation(pop, value: cursor)
    }
    @ViewBuilder private func bigWord(_ text: String, size: CGFloat) -> some View {
        let label = Text(text).font(.system(size: size, weight: .heavy)).tracking(-size * 0.02)
        if let cover { label.foregroundStyle(ImagePaint(image: Image(nsImage: cover), scale: max(0.2, size * 3 / max(1, cover.size.width)))) }
        else { label.foregroundStyle(color) }
    }

    // MARK: Mercek
    // Sitedeki örnek: ana kelime sıkı aralıklı kalın yazı (dar değil), önceki kelime %55 boyutta üstte,
    // sonraki kelime renkli etiket içinde eğik ve hafif döndürülmüş.
    @ViewBuilder private func lens(size: CGSize) -> some View {
        let h = size.height, base = min(h * 0.26, reference(size) * 0.09), mid = h * 0.5
        ZStack {
            if let previous {
                Text(previous).font(.system(size: fitted(base * 0.55, text: previous, width: size.width * 0.5), weight: .heavy)).foregroundStyle(color.opacity(0.6))
                    .position(x: size.width / 2, y: mid - base * 1.3).id("p" + key).transition(.opacity)
            }
            if let current {
                let font = fitted(base, text: current, width: size.width * 0.8, factor: 0.56)
                Text(current).font(.system(size: font, weight: .black)).tracking(-font * 0.035)
                    .foregroundStyle(color)
                    .rotationEffect(.degrees(reduced ? 0 : 5 * tilt * jitter(2)))
                    .position(x: size.width / 2 + size.width * 0.1 * scatter * jitter(3), y: mid)
                    .id("c" + key).transition(.asymmetric(insertion: .scale(scale: reduced ? 1 : 1.07), removal: .identity))
            }
            if let next {
                let font = fitted(base * 0.36, text: next, width: size.width * 0.4)
                Text(next).font(.system(size: font, weight: .heavy)).italic().foregroundStyle(onLight ? Color.white : Color.black)
                    .padding(.horizontal, font * 0.16).padding(.vertical, font * 0.02)
                    .background(RoundedRectangle(cornerRadius: font * 0.1).fill(color))
                    .rotationEffect(.degrees(reduced ? 0 : -3 - 4 * tilt * jitter(6)))
                    .position(x: size.width / 2, y: mid + base * 0.95).id("n" + key).transition(.opacity)
            }
        }.animation(reduced ? nil : .easeOut(duration: 0.085), value: cursor)
    }

    // MARK: Yıldızlar
    private func starWords() -> [FlatWord] {
        guard cursor.line >= 0 else { return [] }
        var result: [FlatWord] = []
        let firstLine = max(0, cursor.line - 2)
        for line in firstLine...cursor.line {
            let last = line == cursor.line ? cursor.word : lines[line].words.count - 1
            guard last >= 0 else { continue }
            for index in 0...last { if let text = word(line, index), !text.isEmpty { result.append(FlatWord(text: text, line: line, word: index)) } }
        }
        return Array(result.suffix(16))
    }
    private func starPoint(_ item: FlatWord, size: CGSize) -> CGPoint {
        let spread = 0.55 + 0.9 * scatter
        let x = 0.5 + 0.30 * spread * jitter(11, line: item.line, word: item.word)
        let y = 0.47 + 0.15 * spread * jitter(12, line: item.line, word: item.word)
        return CGPoint(x: size.width * min(0.9, max(0.1, x)), y: size.height * min(0.78, max(0.2, y)))
    }
    @ViewBuilder private func stars(size: CGSize) -> some View {
        let items = starWords(), h = size.height
        ZStack {
            Canvas { context, _ in
                guard items.count > 1 else { return }
                var path = Path(); path.move(to: starPoint(items[0], size: size))
                for item in items.dropFirst() { path.addLine(to: starPoint(item, size: size)) }
                context.stroke(path, with: .color(color.opacity(0.5)), lineWidth: 1)
                for item in items {
                    let p = starPoint(item, size: size)
                    var spark = Path()
                    spark.move(to: CGPoint(x: p.x - 5, y: p.y)); spark.addLine(to: CGPoint(x: p.x + 5, y: p.y))
                    spark.move(to: CGPoint(x: p.x, y: p.y - 5)); spark.addLine(to: CGPoint(x: p.x, y: p.y + 5))
                    context.stroke(spark, with: .color(plain.opacity(0.85)), lineWidth: 1)
                }
            }
            ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                let age = items.count - 1 - offset, p = starPoint(item, size: size)
                if age == 0 {
                    Circle().strokeBorder(color.opacity(0.7), lineWidth: 1.5).frame(width: h * 0.055, height: h * 0.055).position(p)
                    Text(item.text).font(.system(size: fitted(h * 0.085, text: item.text, width: size.width * 0.4), weight: .heavy)).foregroundStyle(color)
                        .shadow(color: color.opacity(0.5), radius: 10)
                        .position(x: min(size.width * 0.88, max(size.width * 0.12, p.x - h * 0.02)), y: p.y + h * 0.085)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                } else {
                    Text(item.text).font(.system(size: age < 3 ? h * 0.034 : h * 0.019, weight: .bold))
                        .foregroundStyle(color.opacity(age < 3 ? 0.9 : 0.6)).position(x: p.x + h * 0.012, y: p.y + h * 0.022)
                }
            }
        }.animation(pop, value: cursor)
    }

    // MARK: Terminal
    @ViewBuilder private func terminal(size: CGSize) -> some View {
        // Sitedeki örnek: etkin satır genişliğin %2,5'i, önceki satırlar %2 ve %1,6.
        let h = size.height, base = min(h * 0.08, max(reference(size) * 0.026, 34))
        VStack(spacing: base * 0.18) {
            if cursor.line >= 2 { terminalLine(lines[cursor.line - 2].text, size: base * 0.64, opacity: 0.4, width: size.width) }
            if cursor.line >= 1 { terminalLine(lines[cursor.line - 1].text, size: base * 0.81, opacity: 0.75, width: size.width) }
            if cursor.line >= 0 {
                let typed = lines[cursor.line].words.prefix(max(0, cursor.word + 1)).map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                let font = fitted(base, text: typed + "  ", width: size.width * 0.86, factor: 0.62)
                HStack(alignment: .center, spacing: font * 0.4) {
                    Text(typed.lowercased(with: Locale(identifier: "tr_TR"))).font(.system(size: font, weight: .bold, design: .monospaced)).foregroundStyle(color)
                        .shadow(color: color.opacity(onLight ? 0 : 0.55), radius: 12)
                    TerminalCaret(width: font * 0.42, height: font * 0.78, blink: !reduced)
                }.padding(.top, base * 0.12)
            }
        }
        .frame(width: size.width).position(x: size.width / 2, y: h * 0.42)
        .animation(.easeOut(duration: 0.12), value: cursor)
    }
    private func terminalLine(_ text: String, size: CGFloat, opacity: Double, width: CGFloat) -> some View {
        let joined = text.split(separator: " ").joined(separator: ".").lowercased(with: Locale(identifier: "tr_TR"))
        return Text(joined).font(.system(size: fitted(size, text: joined, width: width * 0.86, factor: 0.62), weight: .semibold, design: .monospaced))
            .foregroundStyle((onLight ? Color.black : Color(red: 0.72, green: 0.78, blue: 0.9)).opacity(opacity)).lineLimit(1)
    }
}

private struct TerminalCaret: View {
    var width: CGFloat, height: CGFloat, blink: Bool
    @State private var on = true
    var body: some View {
        Rectangle().fill(Color(red: 1, green: 0.35, blue: 0.32)).frame(width: width, height: height).opacity(on ? 1 : 0.15)
            .onAppear { if blink { withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { on = false } } }
    }
}

/// Bazı kelimelerin yanında beliren küçük simgeler. Yalnızca listedeki kelimeler eşleşir.
enum LyricPictures {
    private static let table: [String: String] = [
        "light": "lightbulb.fill", "lights": "lightbulb.fill", "ışık": "lightbulb.fill", "ışıklar": "lightbulb.fill",
        "song": "music.note", "music": "music.note", "şarkı": "music.note", "müzik": "music.note", "melodi": "music.note",
        "love": "heart.fill", "heart": "heart.fill", "aşk": "heart.fill", "kalp": "heart.fill", "sevgi": "heart.fill", "aşkım": "heart.fill", "kalbim": "heart.fill",
        "star": "star.fill", "stars": "star.fill", "yıldız": "star.fill", "yıldızlar": "star.fill",
        "night": "moon.fill", "moon": "moon.fill", "gece": "moon.fill", "ay": "moon.fill", "geceler": "moon.fill",
        "sun": "sun.max.fill", "güneş": "sun.max.fill", "gün": "sun.max.fill", "day": "sun.max.fill",
        "fire": "flame.fill", "ateş": "flame.fill", "yangın": "flame.fill", "burn": "flame.fill",
        "rain": "cloud.rain.fill", "yağmur": "cloud.rain.fill", "snow": "snowflake", "kar": "snowflake",
        "time": "clock.fill", "zaman": "clock.fill", "saat": "clock.fill",
        "eye": "eye.fill", "eyes": "eye.fill", "göz": "eye.fill", "gözler": "eye.fill", "gözlerin": "eye.fill",
        "world": "globe.europe.africa.fill", "dünya": "globe.europe.africa.fill",
        "home": "house.fill", "ev": "house.fill", "road": "road.lanes", "yol": "road.lanes", "yollar": "road.lanes",
        "money": "banknote.fill", "para": "banknote.fill", "phone": "phone.fill", "telefon": "phone.fill",
        "sea": "water.waves", "ocean": "water.waves", "deniz": "water.waves", "wind": "wind", "rüzgar": "wind", "rüzgâr": "wind",
        "king": "crown.fill", "queen": "crown.fill", "kral": "crown.fill", "kraliçe": "crown.fill",
        "car": "car.fill", "araba": "car.fill", "dance": "figure.dance", "dans": "figure.dance",
        "sleep": "bed.double.fill", "uyku": "bed.double.fill", "dream": "sparkles", "rüya": "sparkles", "hayal": "sparkles",
        "tear": "drop.fill", "tears": "drop.fill", "gözyaşı": "drop.fill", "cry": "drop.fill",
        "bird": "bird.fill", "kuş": "bird.fill", "key": "key.fill", "anahtar": "key.fill",
        "door": "door.left.hand.closed", "kapı": "door.left.hand.closed", "target": "scope", "hedef": "scope",
        "sky": "cloud.fill", "gökyüzü": "cloud.fill", "bulut": "cloud.fill", "flower": "camera.macro", "çiçek": "camera.macro", "gül": "camera.macro"
    ]
    static func symbol(for word: String) -> String? {
        let cleaned = word.lowercased(with: Locale(identifier: "tr_TR")).trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces).union(.symbols))
        return table[cleaned]
    }
}
