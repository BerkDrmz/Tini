import Foundation

/// Hiçbir kaynakta zamanlı sürümü olmayan şarkılar için satır zamanlarını TAHMİN eder; böylece
/// sözler sayfa sayfa "roman gibi" değil, şarkı boyunca satır satır akar. Ses dinlenmez:
/// giriş ve çıkış payı bırakılır, satırlar hece sayısına göre, kıta araları ara müziğe göre paylaştırılır.
/// Sonuç gerçek kaynak zamanı değildir; uygulama bunu ayarlarda "tahmini" diye belirtir.
public enum PlainLyricsTiming {
    public static func estimate(_ text: String, duration: TimeInterval) -> [TimedLyric] {
        guard duration.isFinite, duration >= 20 else { return [] }
        // Kıtalar boş satırlarla ayrılır; [Nakarat] gibi bölüm başlıkları söylenmez.
        var stanzas: [[String]] = [[]]
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { if !(stanzas.last?.isEmpty ?? true) { stanzas.append([]) }; continue }
            if isHeader(line) { if !(stanzas.last?.isEmpty ?? true) { stanzas.append([]) }; continue }
            stanzas[stanzas.count - 1].append(line)
        }
        stanzas.removeAll { $0.isEmpty }
        let count = stanzas.reduce(0) { $0 + $1.count }
        guard count > 0 else { return [] }

        let intro = min(18, max(6, duration * 0.07))
        let outro = min(25, max(8, duration * 0.08))
        let available = max(duration * 0.5, duration - intro - outro)
        let weights = stanzas.map { $0.map(lineWeight) }
        let sung = weights.joined().reduce(0, +)
        let gaps = Double(stanzas.count - 1)
        // Doğal hız: hece başına 0,26 sn + satır sonu nefesi. Fazla zaman kıta aralarına (ara müzik) gider.
        let gapNatural = 4.0
        var lineScale = available / max(1, sung + gaps * gapNatural)
        var gapLength = gapNatural * lineScale
        if lineScale > 1.5 {
            lineScale = 1.5
            gapLength = gaps > 0 ? (available - sung * lineScale) / gaps : 0
        }
        var output: [TimedLyric] = []
        output.reserveCapacity(count)
        var time = intro
        for (s, stanza) in stanzas.enumerated() {
            for (l, line) in stanza.enumerated() {
                output.append(TimedLyric(time: (time * 100).rounded() / 100, text: line))
                time += weights[s][l] * lineScale
            }
            if s < stanzas.count - 1 { time += gapLength }
        }
        // Son satırdan sonra şarkının sonuna kadar boşluk kalır; satırlar asla süreyi aşmaz.
        return output.filter { $0.time < duration }
    }

    static func lineWeight(_ line: String) -> Double {
        let syllables = line.split(whereSeparator: \.isWhitespace).reduce(0.0) { $0 + EstimatedWordTiming.weight(String($1)) }
        return max(1.6, syllables * 0.26 + 0.7)
    }

    static func isHeader(_ line: String) -> Bool {
        (line.hasPrefix("[") && line.hasSuffix("]")) || (line.hasPrefix("(") && line.hasSuffix(")") && line.count < 24 && line.split(separator: " ").count <= 3
            && ["nakarat", "chorus", "verse", "kıta", "bridge", "intro", "outro", "hook", "pre-chorus", "x2", "x3", "2x"].contains { line.lowercased().contains($0) })
    }
}
