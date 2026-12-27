import Foundation

/// Untimed text stays manually navigable; page indices never imply playback timing.
public struct PlainLyricsPages: Equatable {
    public let pages: [[String]]
    public init(_ text: String, linesPerPage: Int = 4) {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let size = max(1, linesPerPage)
        pages = stride(from: 0, to: lines.count, by: size).map { start in Array(lines[start..<min(start + size, lines.count)]) }
    }
    public func clampedIndex(_ index: Int) -> Int { min(max(0, index), max(0, pages.count - 1)) }
    public func lines(at index: Int) -> [String] { pages.isEmpty ? [] : pages[clampedIndex(index)] }
}
