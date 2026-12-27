import Foundation
import QuartzCore

/// İlk kilit ekranındaki hareketli Canvas çağrılarını ölçer. Kare başına dosya veya günlük yazmaz.
/// Bekleme süreleri dağılıma girmez. Bir hareket sırasında geciken çağrılar süreye bakılmadan sayılır.
final class StarFrameMonitor {
    private let lock = NSLock()
    private var last: (at: Double, position: Double, key: String)?
    private var bins = [Int](repeating: 0, count: 201)
    private var draws = 0, intervals = 0, over50 = 0
    private var longest = 0.0

    func record(at now: Double = CACurrentMediaTime(), position: Double, key: String, moving: Bool) {
        lock.withLock {
            draws += 1
            if let last, key == last.key, now > last.at, position > last.position,
               abs((position - last.position) - (now - last.at)) < 0.75 {
                let ms = (now - last.at) * 1000
                bins[min(200, Int(ms.rounded()))] += 1
                intervals += 1
                if ms > 50 { over50 += 1 }
                longest = max(longest, ms)
            }
            last = moving ? (now, position, key) : nil
        }
    }

    func snapshot() -> [String: Int] {
        lock.withLock {
            func percentile(_ p: Int) -> Int {
                var remaining = (intervals * p + 99) / 100
                for (ms, count) in bins.enumerated() {
                    remaining -= count
                    if remaining <= 0 { return ms }
                }
                return 0
            }
            return ["draws": draws, "intervals": intervals, "medianMs": percentile(50),
                    "p95Ms": percentile(95), "maxMs": Int(longest.rounded()), "over50": over50]
        }
    }
}
