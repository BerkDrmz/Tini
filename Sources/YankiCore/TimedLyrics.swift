import Foundation

public struct TimedLyric: Equatable, Sendable, Codable {
    public let time: TimeInterval
    public let text: String
    public init(time: TimeInterval, text: String) { self.time = time; self.text = text }
}

public enum LRCParser {
    public static func parse(_ contents: String) -> [TimedLyric] {
        guard contents.utf8.count <= 512_000 else { return [] }
        let timestamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?\]"#)
        let offsetPattern = try! NSRegularExpression(pattern: #"\[offset:([+-]?\d+)\]"#, options: .caseInsensitive)
        let full = contents as NSString
        var offset: Double = 0
        if let match = offsetPattern.firstMatch(in: contents, range: NSRange(location: 0, length: full.length)),
           let value = Double(full.substring(with: match.range(at: 1))) { offset = value / 1000 }
        var result: [TimedLyric] = []
        for line in contents.components(separatedBy: .newlines).prefix(10_000) {
            let source = line as NSString
            let matches = timestamp.matches(in: line, range: NSRange(location: 0, length: source.length))
            guard let last = matches.last else { continue }
            let text = source.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            for match in matches {
                let minutes = Double(source.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(source.substring(with: match.range(at: 2))) ?? 0
                guard seconds < 60 else { continue }
                let fraction = match.range(at: 3).location != NSNotFound ? source.substring(with: match.range(at: 3)) : "0"
                let subsecond = (Double(fraction) ?? 0) / pow(10, Double(fraction.count))
                result.append(TimedLyric(time: max(0, minutes * 60 + seconds + subsecond + offset), text: text))
            }
        }
        return result.enumerated().sorted { $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time }.map(\.element)
    }
    public static func activeIndex(in lines: [TimedLyric], at time: TimeInterval) -> Int? {
        guard time.isFinite, !lines.isEmpty else { return nil }
        var lower = 0, upper = lines.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if lines[mid].time <= time { lower = mid + 1 } else { upper = mid }
        }
        return lower == 0 ? nil : lower - 1
    }
}
