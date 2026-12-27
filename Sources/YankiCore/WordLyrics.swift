import Foundation
import Yams

public enum LyricsTimingQuality: String, Sendable {
    case actualWords, lineOnly, unsynced
    public var label: String {
        switch self {
        case .actualWords: return "Kaynağın kelime zamanları"
        case .lineOnly: return "Satır zamanları"
        case .unsynced: return "Zamanlanmamış metin"
        }
    }
}

public struct LyricWord: Equatable, Sendable {
    public let text: String
    public let start: TimeInterval
    public let end: TimeInterval
    public let estimated: Bool
    public init(text: String, start: TimeInterval, end: TimeInterval, estimated: Bool) {
        self.text = text; self.start = start; self.end = end; self.estimated = estimated
    }
}

public struct WordTimedLine: Equatable, Sendable {
    public let text: String
    public let start: TimeInterval
    public let end: TimeInterval
    public let words: [LyricWord]
    public init(text: String, start: TimeInterval, end: TimeInterval, words: [LyricWord]) {
        self.text = text; self.start = start; self.end = end; self.words = words
    }
    /// May return several words for intentionally overlapping segments.
    public func activeWordIndices(at time: TimeInterval) -> [Int] {
        guard time.isFinite else { return [] }
        return words.indices.filter { time >= words[$0].start && time < words[$0].end }
    }
}

public struct ParsedWordLyrics: Sendable {
    public let lines: [TimedLyric]
    public let wordLines: [WordTimedLine]
    public let timingQuality: LyricsTimingQuality
    public init(wordLines: [WordTimedLine]) {
        self.wordLines = wordLines
        self.lines = wordLines.map { TimedLyric(time: $0.start, text: $0.text) }
        let words = wordLines.flatMap(\.words)
        timingQuality = !words.isEmpty && wordLines.allSatisfy({ !$0.words.isEmpty && $0.words.allSatisfy { !$0.estimated } }) ? .actualWords : .lineOnly
    }
}

public enum WordLyricTiming {
    /// Retain source line timestamps; do not invent word starts.
    public static func linesOnly(_ lines: [TimedLyric], duration: TimeInterval) -> ParsedWordLyrics {
        let ordered = lines.enumerated().filter { $0.element.time.isFinite && $0.element.time >= 0 }.sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }.map(\.element)
        let output = ordered.indices.map { i -> WordTimedLine in
            let start = ordered[i].time
            let next = ordered.dropFirst(i + 1).first(where: { $0.time > start })?.time
            let end = max(start, min(next ?? start + 8, duration.isFinite && duration > start ? duration : start + 8))
            return WordTimedLine(text: ordered[i].text, start: start, end: end, words: [])
        }
        return ParsedWordLyrics(wordLines: output)
    }
}

public enum LyricsIdentityMatcher {
    public static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).replacingOccurrences(of: "ı", with: "i")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
    public static func matchesSong(track: Track, title: String, artist: String) -> Bool {
        let queryTitle = normalized(track.title), queryArtist = normalized(track.artist)
        return !queryTitle.isEmpty && !queryArtist.isEmpty && normalized(title) == queryTitle && normalized(artist) == queryArtist
    }
    /// A conservative match is preferable to displaying another recording's words.
    public static func matches(track: Track, title: String, artist: String, duration: Double, album: String? = nil) -> Bool {
        let queryTitle = normalized(track.title), queryArtist = normalized(track.artist)
        let sameAlbum = !normalized(track.album).isEmpty && album.map(normalized) == normalized(track.album)
        // Providers sometimes include a few seconds of trailing silence. Only relax the
        // duration check when title, artist AND album identify the same recording.
        let tolerance = sameAlbum ? max(2, min(8, track.duration * 0.03)) : 2
        guard !queryTitle.isEmpty, !queryArtist.isEmpty, track.duration.isFinite, track.duration > 0,
              duration.isFinite, duration > 0, abs(track.duration - duration) <= tolerance else { return false }
        return normalized(title) == queryTitle && normalized(artist) == queryArtist
    }
}

/// Lyricsfile 1.0 draft: real YAML decoding, duplicate-key and structural bounds.
public enum LyricsfileParser {
    public enum ParseError: Error { case tooLarge, invalidStructure, duplicateKey, unsupportedVersion, invalidTiming }
    private struct Document: Decodable {
        let version: String
        let metadata: Metadata
        let lines: [Line]?
    }
    private struct Metadata: Decodable { let title: String; let artist: String; let duration_ms: Int?; let instrumental: Bool? }
    private struct Line: Decodable { let text: String; let start_ms: Int; let end_ms: Int?; let words: [Word]? }
    private struct Word: Decodable { let text: String; let start_ms: Int; let end_ms: Int? }

    public static func parse(_ yaml: String, duration: TimeInterval) throws -> ParsedWordLyrics {
        guard yaml.utf8.count <= 512_000 else { throw ParseError.tooLarge }
        guard let root = try Yams.compose(yaml: yaml) else { throw ParseError.invalidStructure }
        var remaining = 100_000
        try validate(root, depth: 0, remaining: &remaining)
        let document = try YAMLDecoder().decode(Document.self, from: yaml)
        guard document.version == "1.0" else { throw ParseError.unsupportedVersion }
        guard document.metadata.instrumental != true else { return ParsedWordLyrics(wordLines: []) }
        let source = (document.lines ?? []).enumerated().sorted {
            $0.element.start_ms == $1.element.start_ms ? $0.offset < $1.offset : $0.element.start_ms < $1.element.start_ms
        }.map(\.element)
        guard source.count <= 5000 else { throw ParseError.tooLarge }
        var wordCount = 0
        var output: [WordTimedLine] = []
        for (index, line) in source.enumerated() {
            guard line.start_ms >= 0, line.text.utf8.count <= 8192 else { throw ParseError.invalidTiming }
            let start = Double(line.start_ms) / 1000
            let next = source.dropFirst(index + 1).first(where: { $0.start_ms > line.start_ms }).map { Double($0.start_ms) / 1000 }
            let fallbackEnd = max(start, min(next ?? start + 8, duration.isFinite && duration > start ? duration : start + 8))
            let end = line.end_ms.map { Double($0) / 1000 } ?? fallbackEnd
            guard end >= start, end <= 86_400 else { throw ParseError.invalidTiming }
            let rawWords = (line.words ?? []).enumerated().sorted {
                $0.element.start_ms == $1.element.start_ms ? $0.offset < $1.offset : $0.element.start_ms < $1.element.start_ms
            }.map(\.element)
            wordCount += rawWords.count
            guard wordCount <= 30_000, rawWords.count <= 1000 else { throw ParseError.tooLarge }
            var words: [LyricWord] = []
            if !rawWords.isEmpty, rawWords.map(\.text).joined() == line.text {
                for (wordIndex, word) in rawWords.enumerated() {
                    let wordStart = Double(word.start_ms) / 1000
                    let wordEnd = word.end_ms.map { Double($0) / 1000 } ?? (wordIndex + 1 < rawWords.count ? Double(rawWords[wordIndex + 1].start_ms) / 1000 : end)
                    guard word.start_ms >= 0, wordStart >= start, wordEnd >= wordStart, wordEnd <= end else { throw ParseError.invalidTiming }
                    words.append(LyricWord(text: word.text, start: wordStart, end: wordEnd, estimated: false))
                }
            } else {
                words = []
            }
            if !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                output.append(WordTimedLine(text: line.text, start: start, end: end, words: words))
            }
        }
        return ParsedWordLyrics(wordLines: output)
    }
    private static func validate(_ node: Node, depth: Int, remaining: inout Int) throws {
        remaining -= 1
        guard remaining >= 0, depth <= 12 else { throw ParseError.tooLarge }
        if let mapping = node.mapping {
            var keys = Set<String>()
            for pair in mapping {
                guard let key = pair.key.string else { throw ParseError.invalidStructure }
                guard keys.insert(key).inserted else { throw ParseError.duplicateKey }
                try validate(pair.value, depth: depth + 1, remaining: &remaining)
            }
        } else if let sequence = node.sequence {
            for element in sequence { try validate(element, depth: depth + 1, remaining: &remaining) }
        }
    }
}
