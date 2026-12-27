import Foundation

/// An observation from real audio, in the player's time coordinate.
public struct RecognizedVocalWord: Sendable {
    public var text: String
    public var position: Double
    public var duration: Double
    public var confidence: Double
    public init(text: String, position: Double, duration: Double, confidence: Double) {
        self.text = text; self.position = position; self.duration = duration; self.confidence = confidence
    }
}

public struct VocalAnchor: Sendable {
    public let reference: Double
    public let heard: Double
    public let words: Int
    public var adjustment: Double { reference - heard }
}
public struct VocalMatchReport: Sendable {
    public init() {}
    public var anchors: [VocalAnchor] = []
    /// Unambiguous, high-confidence matches before any proximity-to-correction filtering.
    public var auditAnchors: [VocalAnchor] = []
    public var textMatches = 0
    public var nearbyMatches = 0
    public var confidentMatches = 0
    public var timedMatches = 0
    public var ambiguousMatches = 0
}

/// Matches coherent phrases, never beats or guessed durations. A line-only source
/// can anchor only its first word; real word timing permits anchors within a line.
public struct VocalReference: Sendable {
    private struct Phrase: Sendable { let tokens: [String]; let start: Double }
    private var byFirstWord: [String: [Phrase]] = [:]
    private var phraseStarts: [Double] = []
    public var hasPhrases: Bool { !phraseStarts.isEmpty }
    static let estimateRadius = 28.0
    private let maxOffset: Double

    /// Any accepted anchor must lie inside the audio window plus the matcher's search radius.
    public func canMatch(window: ClosedRange<TimeInterval>) -> Bool {
        let earliest = window.lowerBound - maxOffset
        let latest = window.upperBound + maxOffset
        return phraseStarts.contains { $0 >= earliest && $0 <= latest }
    }
    public init(lines: [WordTimedLine], wordTiming: Bool, estimatedLines: Bool = false) {
        maxOffset = estimatedLines ? Self.estimateRadius : 8
        for (lineIndex, line) in lines.enumerated() {
            var words: [(String, Double)]
            let hasWordTiming = wordTiming && !line.words.isEmpty && line.words.allSatisfy({ !$0.estimated })
            if hasWordTiming {
                words = line.words.flatMap { word in
                    Self.tokens(word.text).map { ($0, word.start) }
                }
            } else { words = Self.tokens(line.text).map { ($0, line.start) } }
            // A short line can still supply an onset if the next line completes
            // a coherent phrase. Never assign a timestamp to an estimated word.
            let needsContinuation = words.count < 3
            if !words.isEmpty, needsContinuation, lines.indices.contains(lineIndex + 1) {
                let next = lines[lineIndex + 1]
                if (0.15...4).contains(next.start - line.start) {
                    words += Self.tokens(next.text).prefix(5 - words.count).map { ($0, next.start) }
                }
            }
            guard words.count >= 3 else { continue }
            let lastStart = hasWordTiming && !needsContinuation ? words.count - 3 : 0
            for index in 0...lastStart {
                let phrase = Array(words[index..<min(words.count, index + 5)])
                guard let first = phrase.first, first.1.isFinite else { continue }
                phraseStarts.append(first.1)
                byFirstWord[first.0, default: []].append(Phrase(tokens: phrase.map(\.0), start: first.1))
            }
        }
    }
    private static func tokens(_ text: String) -> [String] {
        let folded = text.filter { $0 != "’" && $0 != "'" }
        return LyricsIdentityMatcher.normalized(folded).split(separator: " ").map { $0 == "bi" ? "bir" : String($0) }
    }
    private static func oneSpellingEdit(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs), b = Array(rhs)
        guard min(a.count, b.count) >= 5, max(a.count, b.count) <= 30, abs(a.count - b.count) <= 1 else { return false }
        var i = 0, j = 0, edits = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] { i += 1; j += 1; continue }
            edits += 1; if edits > 1 { return false }
            if a.count >= b.count { i += 1 }
            if b.count >= a.count { j += 1 }
        }
        return edits + (a.count - i) + (b.count - j) <= 1
    }
    public func anchors(in observations: [RecognizedVocalWord], near adjustment: Double? = nil) -> [VocalAnchor] {
        match(in: observations, near: adjustment).anchors
    }
    public func match(in observations: [RecognizedVocalWord], near adjustment: Double? = nil) -> VocalMatchReport {
        let words = observations.flatMap { word in Self.tokens(word.text).map { RecognizedVocalWord(text: $0, position: word.position, duration: word.duration, confidence: word.confidence) } }
        var report = VocalMatchReport()
        var unresolved: [[VocalAnchor]] = []
        for index in words.indices {
            let first = words[index]
            guard first.position.isFinite, first.duration > 0 else { continue }
            var candidates: [VocalAnchor] = []
            var exact: VocalAnchor?
            for phrase in byFirstWord[first.text] ?? [] {
                let full = phrase.tokens.count
                var prefix = 1
                while prefix < full, index + prefix < words.count,
                      words[index + prefix].text == phrase.tokens[prefix] { prefix += 1 }
                let spellingVariant = prefix < full && full >= 4 && index + full <= words.count
                    && Self.oneSpellingEdit(words[index + prefix].text, phrase.tokens[prefix])
                    && ((prefix + 1)..<full).allSatisfy { words[index + $0].text == phrase.tokens[$0] }
                // Whisper can truncate the tail at a window boundary. Keep a
                // high-confidence four-word onset, never a guessed mid-line offset.
                let count = spellingVariant ? full : prefix
                guard count == full || count >= 4 else { continue }
                let slice = words[index..<(index + count)]
                report.textMatches += 1
                let anchor = VocalAnchor(reference: phrase.start, heard: first.position, words: count)
                let distant = abs(anchor.adjustment) > 8
                guard abs(anchor.adjustment) <= maxOffset,
                      !distant || (count >= 4 && !spellingVariant && count == full) else { continue }
                report.nearbyMatches += 1
                let threshold = distant || count < full ? 0.75 : (spellingVariant ? 0.65 : 0.55)
                guard slice.allSatisfy({ $0.position.isFinite && $0.confidence.isFinite && $0.confidence >= 0.3 }),
                      slice.reduce(0, { $0 + $1.confidence }) / Double(count) >= threshold else { continue }
                report.confidentMatches += 1
                guard
                      zip(slice, slice.dropFirst()).allSatisfy({ $0.position <= $1.position }),
                      let last = slice.last, last.position - first.position >= 0.55 else { continue }
                report.timedMatches += 1
                if !spellingVariant, count == full, first.confidence >= 0.65,
                   slice.reduce(0, { $0 + $1.confidence }) >= Double(count) * 0.75 {
                    exact = anchor
                }
                if !candidates.contains(where: { abs($0.reference - anchor.reference) < 0.01 }) { candidates.append(anchor) }
            }
            if candidates.count == 1, let exact { report.auditAnchors.append(exact) }
            if let adjustment {
                let nearby = candidates.filter { abs($0.adjustment - adjustment) < 0.8 }
                if nearby.count == 1 { candidates = nearby }
            }
            // Repeated choruses with ambiguous timing must not choose a verse by chance.
            if candidates.count == 1 { report.anchors.append(candidates[0]) }
            else if candidates.count > 1 { unresolved.append(candidates) }
        }
        // A repeated chorus may agree with a distinct, unambiguous neighboring
        // onset. Do not let ambiguous candidates corroborate one another.
        let independent = report.anchors
        for choices in unresolved {
            let supported = choices.filter { choice in
                independent.contains { other in
                    abs(other.heard - choice.heard) >= 2.5 &&
                    abs(other.adjustment - choice.adjustment) <= 0.18
                }
            }
            if supported.count == 1 { report.anchors.append(supported[0]) }
            else { report.ambiguousMatches += 1 }
        }
        return report
    }
}

public struct VocalAlignmentTracker: Sendable {
    public private(set) var adjustment: Double?
    public private(set) var evidenceCount = 0
    private var anchors: [VocalAnchor] = []
    private var earliestOnset = -Double.infinity
    public init() {}
    public mutating func reset() { self = Self() }
    @discardableResult public mutating func ingest(_ incoming: [VocalAnchor], currentPosition: Double, estimatedLines: Bool = false) -> Double? {
        guard currentPosition.isFinite else { return nil }
        anchors.removeAll { currentPosition - $0.heard > 25 || $0.heard > currentPosition + 1 }
        var fresh: [VocalAnchor] = []
        for anchor in incoming where anchor.heard >= earliestOnset && anchor.heard <= currentPosition + 1 && currentPosition - anchor.heard <= 25 {
            guard anchor.adjustment.isFinite, abs(anchor.adjustment) <= (estimatedLines ? VocalReference.estimateRadius : 8),
                  !anchors.contains(where: { abs($0.reference - anchor.reference) < 0.05 && abs($0.heard - anchor.heard) < 1 }) else { continue }
            anchors.append(anchor); fresh.append(anchor)
        }
        guard !fresh.isEmpty else { return nil }
        if anchors.count > 80 { anchors.removeFirst(anchors.count - 80) }

        // A once-valid advance must not keep winning a vote against a new verse.
        // Only independent, recent, mutually consistent phrases can unwind it.
        if let previous = adjustment, previous > 0 {
            let recent = fresh.filter { currentPosition - $0.heard <= 10 }
            if Self.independent(recent), recent.allSatisfy({ abs($0.adjustment) <= 8 }) {
                let center = Self.median(recent.map(\.adjustment))
                if previous - center >= 0.12, recent.allSatisfy({ abs($0.adjustment - center) <= 0.12 }) {
                    // The next full window may overlap the discarded verse.
                    earliestOnset = recent.map(\.heard).min() ?? earliestOnset
                    anchors = recent
                    evidenceCount = recent.count
                    adjustment = (center * 50).rounded() / 50
                    return adjustment
                }
            }
        }

        // Keep a single winning cluster instead of allocating every candidate cluster.
        var cluster: [VocalAnchor] = []
        var center = 0.0, lowest = 0.0, highest = 0.0
        for seed in anchors {
            let group = anchors.filter { abs($0.adjustment - seed.adjustment) <= 0.28 }
            guard group.count >= max(2, cluster.count) else { continue }
            let value = Self.median(group.map(\.adjustment))
            if group.count > cluster.count {
                cluster = group; center = value; lowest = value; highest = value
                if group.count == anchors.count { break }
            } else {
                lowest = min(lowest, value); highest = max(highest, value)
            }
        }
        guard Self.independent(cluster), max(center - lowest, highest - center) <= 0.6,
              fresh.contains(where: { abs($0.adjustment - center) <= 0.28 }) else { return nil }
        let measured = (center * 50).rounded() / 50
        // Overlapping word groups in one phrase can all inherit the same early
        // start. Require three separated onsets before adding a large advance.
        if measured > max(0.30, adjustment ?? 0) || abs(measured) > 8 {
            var last = -Double.infinity, count = 0
            for point in cluster.sorted(by: { $0.heard < $1.heard })
                where abs(point.adjustment - center) <= 0.12 && point.heard - last >= 1.25 {
                count += 1; last = point.heard
            }
            guard count >= 3 else { return nil }
        }
        evidenceCount = cluster.count
        if let previous = adjustment, abs(previous - measured) < 0.6 { adjustment = previous * 0.65 + measured * 0.35 }
        else { adjustment = measured }
        return adjustment
    }
    private static func independent(_ group: [VocalAnchor]) -> Bool {
        guard let first = group.min(by: { $0.heard < $1.heard }),
              let last = group.max(by: { $0.heard < $1.heard }) else { return false }
        return last.heard - first.heard >= 2.5 && abs(last.reference - first.reference) >= 0.1
    }
    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
