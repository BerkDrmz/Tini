import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Reads only explicit media times; never generates or stretches lyric timestamps.
public enum TTMLLyricsParser {
    public struct Document: Sendable {
        public let duration: Double
        public let lyrics: ParsedWordLyrics
    }
    public enum ParseError: Error { case invalidXML, invalidTiming, tooLarge }
    public static func parse(_ xml: String) throws -> Document {
        guard xml.utf8.count <= 2_000_000 else { throw ParseError.tooLarge }
        guard !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw ParseError.invalidXML }
        let delegate = Reader()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.shouldProcessNamespaces = true; parser.shouldResolveExternalEntities = false; parser.delegate = delegate
        guard parser.parse(), !delegate.failed, delegate.validRoot, let duration = delegate.duration, duration > 0, duration <= 3600,
              !delegate.output.isEmpty else { throw ParseError.invalidXML }
        guard delegate.output.allSatisfy({ $0.start >= 0 && $0.end >= $0.start && $0.end <= duration + 0.01 }) else { throw ParseError.invalidTiming }
        return Document(duration: duration, lyrics: ParsedWordLyrics(wordLines: delegate.output.enumerated().sorted { $0.element.start == $1.element.start ? $0.offset < $1.offset : $0.element.start < $1.element.start }.map(\.element)))
    }
    public static func time(_ value: String) -> Double? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let result: Double?
        if value.hasSuffix("ms") { result = Double(value.dropLast(2)).map { $0 / 1000 } }
        else if value.hasSuffix("s") { result = Double(value.dropLast()) }
        else {
            let fields = value.split(separator: ":", omittingEmptySubsequences: false)
            guard (2...3).contains(fields.count), let seconds = Double(fields.last!), seconds >= 0, seconds < 60,
                  let minutes = Double(fields[fields.count - 2]), minutes >= 0, minutes.rounded() == minutes else { return nil }
            if fields.count == 3 {
                guard minutes < 60, let hours = Double(fields[0]), hours >= 0, hours.rounded() == hours else { return nil }
                result = hours * 3600 + minutes * 60 + seconds
            } else { result = minutes * 60 + seconds }
        }
        guard let result, result.isFinite, result >= 0 else { return nil }
        return result
    }
    private final class Reader: NSObject, XMLParserDelegate {
        struct Span { let begin: Double?; let end: Double?; var text = ""; var timedChild = false }
        var output: [WordTimedLine] = []
        var duration: Double?
        var failed = false
        var validRoot = false
        private var depth = 0
        private var nodes = 0
        private var skipDepth: Int?
        private var lineDepth: Int?
        private var begin: Double?
        private var end: Double?
        private var text = ""
        private var spans: [Span] = []
        private var words: [LyricWord] = []
        private var wordCount = 0
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
            depth += 1; nodes += 1
            guard depth <= 64, nodes <= 100_000 else { fail(parser); return }
            if skipDepth != nil { return }
            let role = attributes.first { $0.key == "role" || $0.key.hasSuffix(":role") }?.value ?? ""
            if role == "x-translation" || role == "x-roman" || role == "x-bg" { skipDepth = depth; return }
            if depth == 1 {
                guard elementName == "tt", namespaceURI == "http://www.w3.org/ns/ttml" else { fail(parser); return }
                validRoot = true
            }
            if elementName == "tt" {
                if let base = attributes.first(where: { $0.key.hasSuffix(":timeBase") })?.value, base != "media" { fail(parser) }
            }
            if attributes["timeContainer"] == "seq" { fail(parser); return }
            if ["body", "div"].contains(elementName), let offset = attributes["begin"], TTMLLyricsParser.time(offset) != 0 { fail(parser); return }
            if elementName == "body" { duration = attributes["dur"].flatMap(TTMLLyricsParser.time) }
            if elementName == "p" {
                guard lineDepth == nil, output.count < 5000 else { fail(parser); return }
                lineDepth = depth; text = ""; spans = []; words = []
                begin = attributes["begin"].flatMap(TTMLLyricsParser.time)
                end = attributes["end"].flatMap(TTMLLyricsParser.time)
                if end == nil, let begin, let length = attributes["dur"].flatMap(TTMLLyricsParser.time) { end = begin + length }
                guard begin != nil, end != nil else { fail(parser); return }
            } else if elementName == "span", lineDepth != nil {
                let start = attributes["begin"].flatMap(TTMLLyricsParser.time)
                var stop = attributes["end"].flatMap(TTMLLyricsParser.time)
                if stop == nil, let start, let length = attributes["dur"].flatMap(TTMLLyricsParser.time) { stop = start + length }
                if start != nil, stop != nil { for i in spans.indices { spans[i].timedChild = true } }
                spans.append(Span(begin: start, end: stop))
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard lineDepth != nil, skipDepth == nil else { return }
            // Pretty-print indentation is not lyric text. Explicit spaces remain intact.
            if string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && string.contains("\n") { return }
            text += string
            for i in spans.indices { spans[i].text += string }
            if text.utf8.count > 8192 { fail(parser) }
        }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            guard let string = String(data: CDATABlock, encoding: .utf8) else { fail(parser); return }
            self.parser(parser, foundCharacters: string)
        }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            defer { depth -= 1 }
            if let skipDepth {
                if depth == skipDepth { self.skipDepth = nil }
                return
            }
            if elementName == "span", lineDepth != nil, let span = spans.popLast(), !span.timedChild,
               let start = span.begin, let stop = span.end, !span.text.isEmpty {
                guard let begin, let end, start >= begin, stop >= start, stop <= end else { fail(parser); return }
                words.append(LyricWord(text: span.text, start: start, end: stop, estimated: false))
                wordCount += 1
                if wordCount > 30_000 { fail(parser) }
            }
            if elementName == "p", lineDepth == depth {
                guard let begin, let end, end >= begin else { fail(parser); return }
                let lineText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !lineText.isEmpty {
                    // Incomplete word coverage falls back to the actual line timestamp.
                    let complete = words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) == lineText
                    output.append(WordTimedLine(text: lineText, start: begin, end: end, words: complete ? words : []))
                }
                lineDepth = nil; spans = []
            }
        }
        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { failed = true }
        private func fail(_ parser: XMLParser) { failed = true; parser.abortParsing() }
    }
}
