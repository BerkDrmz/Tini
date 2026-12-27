import Foundation

/// Kaynak yalnızca satır zamanı verdiğinde kelime stillerinin (Büyük Sözler, Mercek, Yıldızlar,
/// Terminal) çalışabilmesi için kelime başlangıçlarını satır zamanından TAHMİN eder.
///
/// Her kelime `estimated: true` taşır. Bu zamanlar gerçek kelime eşlemesi değildir; arayüz
/// bunları "tahmini" diye etiketler ve ses eşitleme gerçek kelime zamanı gibi kullanmaz.
public enum EstimatedWordTiming {
    /// Bir hecenin ortalama söylenme süresi (saniye). Satır süresi kısa ise sıkıştırılır.
    public static let secondsPerSyllable: TimeInterval = 0.24

    public static func lines(_ lines: [TimedLyric], duration: TimeInterval) -> [WordTimedLine] {
        WordLyricTiming.linesOnly(lines, duration: duration).wordLines.map(estimate)
    }

    public static func estimate(_ line: WordTimedLine) -> WordTimedLine {
        let tokens = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return line }
        let window = max(0.2, line.end - line.start)
        let weights = tokens.map(weight)
        let total = weights.reduce(0, +)
        let natural = total * secondsPerSyllable
        // Satır uzunsa (arkasından enstrümantal gelirse) kelimeleri boşluğa yaymayız: doğal hızın
        // en fazla 1,8 katına esneriz; satır kısaysa pencereye sığacak kadar sıkıştırırız.
        let span = min(window * 0.94, max(natural, min(window * 0.8, natural * 1.8)))
        var consumed = 0.0
        var words: [LyricWord] = []
        words.reserveCapacity(tokens.count)
        for (index, token) in tokens.enumerated() {
            let start = line.start + span * consumed / total
            consumed += weights[index]
            // Son kelime bir sonraki satıra kadar etkin kalır (Needle'da satır sonları büyür).
            let end = index == tokens.count - 1 ? line.end : line.start + span * consumed / total
            words.append(LyricWord(text: token, start: start, end: max(start, end), estimated: true))
        }
        return WordTimedLine(text: line.text, start: line.start, end: line.end, words: words)
    }

    /// Kelimenin göreli süresi: hece sayısı (ünlü öbekleri), sonundaki noktalama duraksaması kadar uzar.
    static func weight(_ token: String) -> Double {
        var groups = 0, inVowel = false
        for character in token.lowercased() {
            let vowel = vowels.contains(character)
            if vowel && !inVowel { groups += 1 }
            inVowel = vowel
        }
        var value = Double(max(1, groups))
        if let last = token.last {
            if ",;:–—".contains(last) { value += 0.7 } else if ".!?…".contains(last) { value += 1.0 }
        }
        return value
    }
    private static let vowels: Set<Character> = Set("aeıioöuüyâêîôûàáèéìíòóùúäëïœ")
}
