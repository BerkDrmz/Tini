import Foundation

/// A deterministic visual rhythm only; never claims to detect audio or track BPM.
public enum VisualPulse {
    public enum Profile: String, Codable, CaseIterable, Sendable {
        case balanced, rap, pop, electronic, rock, calm
        public static func matching(genre: String) -> Profile {
            let words = Set(LyricsIdentityMatcher.normalized(genre).split(separator: " ").map(String.init))
            if !words.isDisjoint(with: ["rap", "hip", "hiphop", "trap", "drill"]) { return .rap }
            if !words.isDisjoint(with: ["electronic", "electronica", "dance", "house", "techno", "trance", "edm", "dubstep"]) { return .electronic }
            if !words.isDisjoint(with: ["rock", "metal", "punk", "alternative", "grunge"]) { return .rock }
            if !words.isDisjoint(with: ["classical", "ambient", "acoustic", "jazz", "blues", "folk", "songwriter", "soul", "halk", "arabesque"]) || genre.lowercased().contains("new age") { return .calm }
            if words.contains("pop") { return .pop }
            return .balanced
        }
        fileprivate var tempoRange: ClosedRange<Int> {
            switch self {
            case .balanced: return 90...118
            case .rap: return 82...100
            case .pop: return 106...124
            case .electronic: return 124...140
            case .rock: return 105...135
            case .calm: return 60...84
            }
        }
    }
    public static func tempo(for identity: String, profile: Profile = .balanced) -> Double {
        let seed = identity.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        let range = profile.tempoRange
        return Double(range.lowerBound + Int(seed % UInt64(range.upperBound - range.lowerBound + 1)))
    }
    public static func level(at position: Double, tempo: Double, profile: Profile = .balanced) -> Double {
        guard position.isFinite, tempo.isFinite, tempo > 0 else { return 0 }
        let beats = min(86_400, max(0, position)) * min(240, tempo) / 60
        let phase = beats.truncatingRemainder(dividingBy: 1)
        let beat = Int(beats.truncatingRemainder(dividingBy: 4))
        let offbeat = phase >= 0.5 ? exp(-(phase - 0.5) * 16) : 0
        let value: Double
        switch profile {
        case .rap: value = 0.08 + [0.92, 0.58, 0.82, 0.62][beat] * exp(-phase * 12) + 0.28 * offbeat
        case .pop: value = 0.12 + [0.85, 0.65, 0.8, 0.65][beat] * exp(-phase * 7) + 0.1 * offbeat
        case .electronic: value = 0.06 + 0.92 * pow(max(0, 1 - phase * 2), 2)
        case .rock: value = 0.08 + (beat.isMultiple(of: 2) ? 0.68 : 0.92) * exp(-phase * 9) + 0.16 * offbeat
        case .calm: value = 0.18 + 0.58 * (0.5 + 0.5 * cos(beats * .pi))
        case .balanced: value = 0.12 + 0.82 * exp(-phase * 8) + 0.18 * offbeat
        }
        return min(1, max(0, value))
    }
}
