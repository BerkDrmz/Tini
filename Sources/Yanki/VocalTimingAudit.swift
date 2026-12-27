import Foundation
import YankiCore

/// Timing only, on the Core Audio host clock. Instances are scoped to one uninterrupted
/// recognition session so late Canvas callbacks cannot leak across tracks or seeks.
final class VocalTimingAudit {
    struct Summary: Equatable {
        let count: Int
        let medianMS: Int
        let meanAbsoluteMS: Int
        let p95MS: Int

        var label: String {
            let direction = medianMS == 0 ? "0 ms" : "\(abs(medianMS)) ms \(medianMS < 0 ? "erken" : "geç")"
            return "\(count) başlangıç · Medyan \(direction) · Ortalama mutlak fark \(meanAbsoluteMS) ms · P95 \(p95MS) ms"
        }
    }

    private let lock = NSLock()
    private var draws: [Double: Double] = [:]
    private var measured = Set<Double>()
    private var samples: [(reference: Double, error: Double)] = []
    private var previous: (position: Double, host: Double)?
    private var latency: Double?

    /// Record the first non-transparent draw after crossing an onset. Joining a scene
    /// mid-word (or returning after a long absence) is not a new onset.
    func draw(reference: Double?, position: Double, latency: Double, reduced: Bool = false, host: Double = ProcessInfo.processInfo.systemUptime) {
        guard position.isFinite, host.isFinite, latency.isFinite, latency >= 0 else { return }
        lock.withLock {
            if let last = previous, host <= last.host { return }
            if self.latency != latency {
                draws.removeAll(keepingCapacity: true)
                previous = nil
                self.latency = latency
            }
            defer { previous = (position, host) }
            guard let reference, reference.isFinite, (position > reference || (reduced && position == reference)), draws[reference] == nil,
                  !measured.contains(reference) else { return }
            if let last = previous, last.position <= reference, host - last.host < 1.1 {
                guard abs((position - last.position) - (host - last.host)) < 0.8 else { return }
            } else if position - reference > 0.06 { return }
            if draws.count >= 128 { draws = draws.filter { host - $0.value < 30 } }
            if draws.count >= 128, let first = draws.keys.min() { draws[first] = nil }
            // Store the visual timestamp in the tap's pre-output coordinate.
            draws[reference] = host - latency
        }
    }

    /// Compare against the captured window's original clock, never the time decoding
    /// finished or an adjustment fitted to these same observations.
    func compare(_ anchors: [VocalAnchor], playbackStart: Double, hostStart: Double) -> Summary? {
        lock.withLock {
            for anchor in anchors {
                let offset = anchor.heard - playbackStart
                guard offset.isFinite, hostStart.isFinite, offset >= 0, offset <= 18.1,
                      let draw = draws.removeValue(forKey: anchor.reference),
                      measured.insert(anchor.reference).inserted else { continue }
                let error = draw - (hostStart + offset)
                guard error.isFinite, abs(error) < 60 else { measured.remove(anchor.reference); continue }
                samples.append((anchor.reference, error))
                if samples.count > 64 { measured.remove(samples.removeFirst().reference) }
            }
            let n = samples.count
            guard n > 0 else { return nil }
            let signed = samples.map(\.error).sorted()
            let absolute = signed.map(abs).sorted()
            let center = (signed[(n - 1) / 2] + signed[n / 2]) / 2
            func ms(_ value: Double) -> Int { Int((value * 1000).rounded()) }
            return Summary(count: n, medianMS: ms(center), meanAbsoluteMS: ms(absolute.reduce(0, +) / Double(n)),
                           p95MS: ms(absolute[(95 * n + 99) / 100 - 1]))
        }
    }
}
