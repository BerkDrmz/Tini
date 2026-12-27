import Foundation
import CoreGraphics

/// "Yıldızlar" söz stilinin yerleşimi. Referans (Needle'ın kilit ekranı kaydı ve resmî sitesi):
/// her kelime bir yıldızdır; kelimeler söylendikçe yıldızlar sırayla belirir ve her yeni yıldız
/// bir öncekine, ayrıca kendisine en yakın eski yıldızlardan birine çizgiyle bağlanır (üçgenler).
/// Bir takımyıldız en fazla `maxStars` kelime taşır; sıradaki satır sığmazsa yenisi başlar.
public struct ConstellationStar: Equatable, Sendable {
    public let line: Int
    public let word: Int
    public let text: String
    public let start: TimeInterval
    /// Bir sonraki kelimeye kadar geçen süre. Uzun tutulan kelimeler büyük yazılır.
    public let hold: TimeInterval
    /// Sahnede 0…1 birim koordinat (x genişliğe, y yüksekliğe göre).
    public let point: CGPoint
    /// Aynı takımyıldızdaki daha eski yıldızların sırası.
    public let links: [Int]
    public var emphasis: Int { hold >= 1.1 ? 2 : hold >= 0.62 ? 1 : 0 }
}

public struct ConstellationGroup: Equatable, Sendable {
    public let stars: [ConstellationStar]
    public var start: TimeInterval { stars.first?.start ?? 0 }
}

public enum ConstellationPlanner {
    public static let maxStars = 18

    /// - Parameters:
    ///   - aspect: sahnenin genişlik / yükseklik oranı (aralıklar ekranda eşit görünsün diye).
    ///   - spread: 0…1 dağınıklık (ayarlardaki "Dağınıklık").
    ///   - seed: aynı şarkıda her açılışta aynı şekli üretmek için kararlı tohum.
    public static func plan(lines: [WordTimedLine], aspect: Double, spread: Double, seed: UInt64, maxStars: Int = maxStars) -> [ConstellationGroup] {
        var groups: [[(line: Int, word: Int, text: String, start: TimeInterval, hold: TimeInterval)]] = []
        var current: [(line: Int, word: Int, text: String, start: TimeInterval, hold: TimeInterval)] = []
        var lastEnd: TimeInterval = -.infinity
        for (lineIndex, line) in lines.enumerated() {
            var items: [(line: Int, word: Int, text: String, start: TimeInterval, hold: TimeInterval)] = []
            for (wordIndex, word) in line.words.enumerated() {
                let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text != "♪" else { continue }
                let next = line.words.indices.contains(wordIndex + 1) ? line.words[wordIndex + 1].start : max(word.end, line.end)
                items.append((lineIndex, wordIndex, text, word.start, max(0, next - word.start)))
            }
            guard !items.isEmpty else { continue }
            // Uzun bir sessizlikten sonra ya da satır sığmıyorsa yeni takımyıldız.
            if !current.isEmpty && (current.count + items.count > maxStars || line.start - lastEnd > 8) {
                groups.append(current); current = []
            }
            for item in items {
                if current.count == maxStars { groups.append(current); current = [] }
                current.append(item)
            }
            lastEnd = line.end
        }
        if !current.isEmpty { groups.append(current) }

        let ratio = max(0.5, min(6, aspect.isFinite ? aspect : 2))
        let spreadValue = max(0, min(1, spread.isFinite ? spread : 0.35))
        return groups.enumerated().map { index, items in
            var random = SplitMix64(seed: seed ^ (UInt64(index + 1) &* 0x9E37_79B9_7F4A_7C15))
            return ConstellationGroup(stars: place(items, ratio: ratio, spread: spreadValue, random: &random))
        }
    }

    /// Belirtilen anda gösterilen takımyıldız; ilk kelimeden önce −1.
    public static func groupIndex(in groups: [ConstellationGroup], at time: TimeInterval) -> Int {
        guard let first = groups.first, time >= first.start else { return -1 }
        var low = 0, high = groups.count - 1
        while low < high { let mid = (low + high + 1) / 2; if groups[mid].start <= time { low = mid } else { high = mid - 1 } }
        return low
    }

    /// Bütün geçişler (çizgi 0,3 sn, halka 0,22, artı çizgileri 0,45, etiket 0,18, eski takımyıldızın
    /// sönmesi 0,28) son olaydan en geç bu kadar sonra biter.
    public static let settleDuration: TimeInterval = 0.45
    /// Çizim için kullanılacak zaman: son kelime / takımyıldız başladıktan `settleDuration` sonra donar,
    /// böylece bir sonraki kelimeye kadar aynı kare tekrar çizilmez. İlk kelimeden önce −1.
    public static func frameTime(in groups: [ConstellationGroup], at time: TimeInterval) -> TimeInterval {
        let index = groupIndex(in: groups, at: time)
        guard index >= 0 else { return -1 }
        var last = groups[index].start
        for star in groups[index].stars where star.start <= time { last = max(last, star.start) }
        return time - last > settleDuration ? last + settleDuration : time
    }

    /// Takımyıldızın başından itibaren artık hiç hareket etmeyen yıldız sayısı: kendi çizgisi uzamış
    /// (0,3 sn), etkin değil ve büyük kelimeden küçük etikete geçişi bitmiş (0,15 sn). Bu yıldızlar
    /// yalnızca bu sayı değiştiğinde yeniden çizilen durağan katmana konur.
    public static func settledCount(in group: ConstellationGroup, at time: TimeInterval) -> Int {
        let stars = group.stars
        var visible = 0
        for star in stars where star.start <= time { visible += 1 }
        guard visible > 1 else { return 0 }
        var count = 0
        for i in 0..<(visible - 1) {
            guard time - stars[i].start >= 0.3, time - stars[i + 1].start >= 0.15 else { break }
            count = i + 1
        }
        return count
    }

    /// Kararlı tohum: süreç başına değişen `Hasher` yerine FNV-1a.
    public static func seed(_ parts: [String]) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in parts.joined(separator: "\u{1F}").utf8 { hash ^= UInt64(byte); hash = hash &* 0x0000_0100_0000_01B3 }
        return hash
    }

    private static func place(_ items: [(line: Int, word: Int, text: String, start: TimeInterval, hold: TimeInterval)], ratio: Double, spread: Double, random: inout SplitMix64) -> [ConstellationStar] {
        // Yerleşim, yüksekliği 1 ve genişliği `ratio` olan uzayda yapılır; sonra 0…1'e döner.
        // Dikeyde, geniş bir bantta (kilit ekranı) bandın çoğuna; tam ekranda ise sitedeki gibi
        // ortadaki şeride yayılır.
        let halfWidth = ratio * (0.30 + 0.12 * spread), halfHeight = min(0.30 + 0.08 * spread, ratio * (0.12 + 0.03 * spread))
        let center = CGPoint(x: ratio / 2, y: 0.47)
        // Alan dikeyde sıkıştıkça komşu uzaklıkları da aynı oranda kısalır; uzun, kesişen çizgiler azalır.
        let squeeze = halfHeight / (0.30 + 0.08 * spread)
        let reach = (0.8 + 0.35 * spread) * squeeze
        var points: [CGPoint] = []
        var stars: [ConstellationStar] = []
        for (k, item) in items.enumerated() {
            var best = CGPoint.zero, bestScore = -Double.infinity
            for _ in 0..<18 {
                let candidate = CGPoint(x: center.x + halfWidth * (random.unit() * 2 - 1), y: center.y + halfHeight * (random.unit() * 2 - 1))
                var score: Double
                if points.isEmpty {
                    // İlk yıldız merkeze yakın bir yerde başlar.
                    score = -distance(candidate, center) / max(halfWidth, 0.01)
                } else {
                    let nearest = points.map { distance(candidate, $0) }.min() ?? 1
                    // En boş yere yerleş (Mitchell'in en iyi aday yöntemi); bir öncekinden çok uzaklaşma.
                    score = min(nearest, 0.55 * squeeze)
                    let fromPrevious = distance(candidate, points[k - 1])
                    if fromPrevious > reach { score -= (fromPrevious - reach) * 1.5 }
                    if fromPrevious < 0.12 * squeeze { score -= 0.3 }
                }
                if score > bestScore { bestScore = score; best = candidate }
            }
            points.append(best)
            var links: [Int] = []
            if k > 0 { links.append(k - 1) }
            if k > 1 {
                let nearest = (0..<(k - 1)).min { distance(points[$0], best) < distance(points[$1], best) }
                if let nearest, distance(points[nearest], best) < reach * 1.25 { links.append(nearest) }
            }
            let unit = CGPoint(x: best.x / ratio, y: best.y)
            stars.append(ConstellationStar(line: item.line, word: item.word, text: item.text, start: item.start, hold: item.hold, point: unit, links: links))
        }
        return stars
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }
}

/// Küçük, kararlı rastgele sayı üreteci (aynı tohum → aynı takımyıldız).
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// Yıldızlar'ın kare zamanlaması. Her kare yalnızca bir kelime belirdiğinde değişir ve hareket
/// `ConstellationPlanner.settleDuration` içinde biter; arada aynı kare tekrar hesaplanmasın diye
/// çizelge hareket sürerken saniyede 30 kare, durduğunda bir sonraki kelimeden biraz öncesine kadar uyur.
public enum WordEventClock {
    public static let frame: TimeInterval = 1.0 / 30
    /// Konum kayması ya da kaçırılan bir olay en geç bu kadar sonra yakalanır.
    public static let maxWait: TimeInterval = 1
    /// Olaydan bu kadar önce uyanılır, hareket bittikten bu kadar sonra da çizilmeye devam edilir.
    public static let margin: TimeInterval = 0.05

    /// Çizelgenin olay zamanları: satır ve kelime başlangıçları, artan sırada ve tekrarsız.
    public static func events(in lines: [WordTimedLine]) -> [TimeInterval] {
        var times: [TimeInterval] = []
        times.reserveCapacity(lines.reduce(0) { $0 + $1.words.count + 1 })
        for line in lines {
            if line.start.isFinite { times.append(line.start) }
            for word in line.words where word.start.isFinite { times.append(word.start) }
        }
        times.sort()
        var unique: [TimeInterval] = []
        unique.reserveCapacity(times.count)
        for time in times where unique.last != time { unique.append(time) }
        return unique
    }

    /// Şarkı zamanı `time` iken bir sonraki karenin kaç saniye sonra çizileceği.
    public static func delay(after time: TimeInterval, events: [TimeInterval], settle: TimeInterval = ConstellationPlanner.settleDuration) -> TimeInterval {
        guard time.isFinite, !events.isEmpty else { return maxWait }
        // `time`'dan sonraki ilk olay.
        var low = 0, high = events.count
        while low < high { let mid = (low + high) / 2; if events[mid] <= time { low = mid + 1 } else { high = mid } }
        if low > 0, time - events[low - 1] < settle + margin { return frame }
        guard low < events.count else { return maxWait }
        let wait = events[low] - margin - time
        return wait <= frame ? frame : min(maxWait, wait)
    }
}
