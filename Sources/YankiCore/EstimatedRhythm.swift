import Foundation

/// Ses KAYDETMEDEN ritim ışığı için tahmini hareket. Tempo bir katalogdan (bulunursa) ya da
/// türden gelir; vuruşların konumu ve şarkının bölümleri (nakarat, kıta, ara müzik) zamanlı
/// sözlerden çıkarılır. Gerçek vuruş analizi değildir; aynı konumda her zaman aynı değeri verir,
/// böylece duraklatınca donar ve ileri sarınca doğru yerden devam eder.
public struct RhythmSample: Equatable, Sendable {
    public let level: Double
    public let bass: Double
    public let detail: Double
    public let impact: Double
    public let energy: Double
    public let phase: Double
}

public struct RhythmPlan: Equatable, Sendable {
    public struct Section: Equatable, Sendable {
        public let start: TimeInterval
        public let end: TimeInterval
        public let energy: Double
        /// Bölümün başına kadar biriken renk akışı (süreklilik için).
        let travel: Double
    }
    public let bpm: Double
    /// Vuruş ızgarasının başlangıcı (saniye). Satır başları bu ızgaraya oturtulur.
    public let offset: TimeInterval
    public let profile: VisualPulse.Profile
    public let sections: [Section]
    /// Nakarat başları ve uzun aradan sonra giren satırlar: ışık bu anlarda parlar.
    public let accents: [TimeInterval]

    public var period: TimeInterval { 60 / bpm }

    /// - Parameters:
    ///   - catalogBPM: katalogdan gelen tempo; yoksa türe göre tahmin.
    ///   - lines: zamanlı sözler (varsa). Bölümleri ve vuruş konumunu belirler.
    public static func make(catalogBPM: Double?, profile: VisualPulse.Profile, identity: String, lines: [TimedLyric], duration: TimeInterval) -> RhythmPlan {
        let bpm = normalizedTempo(catalogBPM) ?? VisualPulse.tempo(for: identity, profile: profile)
        let period = 60 / bpm
        let starts = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty && $0.text != "♪" }.map(\.time).filter { $0.isFinite && $0 >= 0 }
        let offset = gridOffset(starts: starts, period: period)
        let (sections, accents) = structure(lines: lines, duration: duration)
        return RhythmPlan(bpm: bpm, offset: offset, profile: profile, sections: sections, accents: accents)
    }

    /// Kataloglar yarım/çift tempo verebilir: ışık için 70…180 aralığına katlanır.
    static func normalizedTempo(_ value: Double?) -> Double? {
        guard var bpm = value, bpm.isFinite, bpm >= 30, bpm <= 300 else { return nil }
        while bpm < 70 { bpm *= 2 }
        while bpm > 180 { bpm /= 2 }
        return bpm
    }

    /// Satır başlarının vuruş içindeki dairesel ortalaması. Tutarlı değilse ilk satır başı.
    static func gridOffset(starts: [TimeInterval], period: TimeInterval) -> TimeInterval {
        guard let first = starts.first, period > 0 else { return 0 }
        var x = 0.0, y = 0.0
        for start in starts {
            let angle = 2 * Double.pi * start.truncatingRemainder(dividingBy: period) / period
            x += cos(angle); y += sin(angle)
        }
        let resultant = hypot(x, y) / Double(starts.count)
        guard starts.count >= 8, resultant >= 0.25 else { return first.truncatingRemainder(dividingBy: period) }
        var angle = atan2(y, x); if angle < 0 { angle += 2 * .pi }
        return angle / (2 * .pi) * period
    }

    static func structure(lines: [TimedLyric], duration: TimeInterval) -> ([Section], [TimeInterval]) {
        let end = duration.isFinite && duration > 0 ? duration : (lines.last.map { $0.time + 30 } ?? 240)
        let sung = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty && $0.text != "♪" && $0.time.isFinite && $0.time < end }
        guard !sung.isEmpty else {
            return (finish([(0, end, 0.62)]), [])
        }
        // Birden çok kez geçen satırlar nakarattır.
        var counts: [String: Int] = [:]
        for line in sung { counts[LyricsIdentityMatcher.normalized(line.text), default: 0] += 1 }
        var spans: [(TimeInterval, TimeInterval, Double)] = []
        var accents: [TimeInterval] = []
        var cursor = 0.0
        var previousChorus = false
        for (index, line) in sung.enumerated() {
            let next = index + 1 < sung.count ? sung[index + 1].time : end
            let lineEnd = min(next, line.time + 8)
            if line.time - cursor > 0.5 {
                // Satırlar arasında boşluk: girişte yavaş yükselen, arada ve sonda sakin ışık.
                spans.append((cursor, line.time, cursor == 0 ? 0.36 : 0.44))
            }
            let chorus = (counts[LyricsIdentityMatcher.normalized(line.text)] ?? 0) >= 2
            spans.append((line.time, lineEnd, chorus ? 0.92 : 0.64))
            if (chorus && !previousChorus) || line.time - cursor > 4 { accents.append(line.time) }
            previousChorus = chorus
            cursor = lineEnd
        }
        if end - cursor > 0.5 { spans.append((cursor, end, 0.34)) }
        // Aynı enerjili komşu parçaları birleştir.
        var merged: [(TimeInterval, TimeInterval, Double)] = []
        for span in spans where span.1 > span.0 {
            if let last = merged.last, abs(last.2 - span.2) < 0.001, abs(last.1 - span.0) < 0.001 { merged[merged.count - 1].1 = span.1 }
            else { merged.append(span) }
        }
        return (finish(merged), accents)
    }

    private static func finish(_ spans: [(TimeInterval, TimeInterval, Double)]) -> [Section] {
        var travel = 0.0
        return spans.map { span in
            defer { travel += (span.1 - span.0) * flowRate(span.2) }
            return Section(start: span.0, end: span.1, energy: span.2, travel: travel)
        }
    }
    static func flowRate(_ energy: Double) -> Double { 0.04 + 0.09 * energy }

    /// Bölüm geçişlerinde enerji 1,2 sn'de yumuşakça değişir.
    public func energy(at time: TimeInterval) -> Double {
        guard let index = sectionIndex(at: time) else { return sections.first?.energy ?? 0.6 }
        let section = sections[index]
        let fade = 1.2
        if index > 0, time - section.start < fade {
            let t = max(0, (time - section.start) / fade)
            let previous = sections[index - 1].energy
            return previous + (section.energy - previous) * (t * t * (3 - 2 * t))
        }
        return section.energy
    }

    private func sectionIndex(at time: TimeInterval) -> Int? {
        guard !sections.isEmpty else { return nil }
        var low = 0, high = sections.count - 1
        while low < high { let mid = (low + high + 1) / 2; if sections[mid].start <= time { low = mid } else { high = mid - 1 } }
        return low
    }

    public func sample(at time: TimeInterval) -> RhythmSample {
        let t = max(0, time.isFinite ? time : 0)
        let energy = energy(at: t)
        let beats = (t - offset) / period
        let beat = beats - floor(beats)
        let index = Int(floor(beats))
        let inBar = ((index % 4) + 4) % 4
        let started = beats >= 0
        // Davul kalıbı türe göre (yalnız görsel tahmin): kick → bas, hi-hat/trampet → tiz.
        let kickWeight: Double
        var bass: Double
        switch profile {
        case .electronic:
            kickWeight = 1; bass = exp(-beat * 6)
        case .rap:
            kickWeight = [1, 0.25, 0.8, 0.35][inBar]
            bass = kickWeight * exp(-beat * 7)
            let half = beats * 2 - floor(beats * 2)
            if inBar == 1 && beat >= 0.5 { bass = max(bass, 0.6 * exp(-half * 8)) }
        case .rock:
            kickWeight = [1, 0.5, 0.9, 0.5][inBar]; bass = kickWeight * exp(-beat * 8)
        case .calm:
            kickWeight = 0.5; bass = 0.35 + 0.35 * (0.5 + 0.5 * cos(beats * .pi))
        case .pop, .balanced:
            kickWeight = [1, 0.55, 0.85, 0.55][inBar]; bass = kickWeight * exp(-beat * 7)
        }
        let eighth = beats * 2 - floor(beats * 2)
        var detail = 0.5 * exp(-eighth * 10)
        if profile != .calm, inBar % 2 == 1 { detail = max(detail, 0.85 * exp(-beat * 9)) }
        if !started { bass = 0; detail = 0 }
        // Vurgular: nakarat başı / uzun aradan dönüş ve her dört ölçünün ilk vuruşu.
        var impact = 0.0
        if let accent = accents.last(where: { $0 <= t }), t - accent < 0.9 { impact = exp(-(t - accent) / 0.22) }
        if started, inBar == 0, (index / 4) % 4 == 0 { impact = max(impact, 0.55 * exp(-beat * 6)) }
        let scaledBass = bass * (0.45 + 0.55 * energy), scaledDetail = detail * energy
        let level = min(1, max(0, energy * (0.26 + 0.6 * bass) + impact * 0.32 + scaledDetail * 0.08))
        return RhythmSample(level: level, bass: scaledBass, detail: scaledDetail, impact: impact, energy: energy, phase: phase(at: t))
    }

    /// Renk akışı: bölüm enerjisine göre ilerler, sürekli ve geri dönmez.
    public func phase(at time: TimeInterval) -> Double {
        guard let index = sectionIndex(at: time) else { return (time * Self.flowRate(0.6)).truncatingRemainder(dividingBy: 1) }
        let section = sections[index]
        let value = section.travel + max(0, time - section.start) * Self.flowRate(section.energy)
        return value - floor(value)
    }
}
