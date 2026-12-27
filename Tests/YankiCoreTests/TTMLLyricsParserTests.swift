import XCTest
@testable import YankiCore

final class TTMLLyricsParserTests: XCTestCase {
    private func document(_ body: String, duration: String = "10s") -> String {
        "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body dur=\"\(duration)\"><div>\(body)</div></body></tt>"
    }
    func testExplicitWordTimesAndSpacesArePreserved() throws {
        let xml = document("<p begin=\"1s\" end=\"4s\"><span begin=\"1s\" end=\"2s\">First </span><span begin=\"3s\" end=\"4s\">line</span></p>")
        let result = try TTMLLyricsParser.parse(xml)
        XCTAssertEqual(result.duration, 10)
        XCTAssertEqual(result.lyrics.timingQuality, .actualWords)
        XCTAssertEqual(result.lyrics.lines.map(\.text), ["First line"])
        XCTAssertEqual(result.lyrics.lines.map(\.time), [1])
        XCTAssertEqual(result.lyrics.wordLines[0].words.map(\.start), [1, 3])
        XCTAssertTrue(result.lyrics.wordLines[0].words.allSatisfy { !$0.estimated })
    }
    func testMissingWordTimesUseActualLineOnly() throws {
        let result = try TTMLLyricsParser.parse(document("<p begin=\"00:01.250\" end=\"00:04.500\">A full line</p>"))
        XCTAssertEqual(result.lyrics.timingQuality, .lineOnly)
        XCTAssertEqual(result.lyrics.lines[0].time, 1.25)
        XCTAssertEqual(result.lyrics.wordLines[0].end, 4.5)
        XCTAssertTrue(result.lyrics.wordLines[0].words.isEmpty)
    }
    func testIncompleteWordCoverageNeverGeneratesMissingTimes() throws {
        let result = try TTMLLyricsParser.parse(document("<p begin=\"1s\" end=\"4s\">First <span begin=\"3s\" end=\"4s\">line</span></p>"))
        XCTAssertEqual(result.lyrics.lines[0].text, "First line")
        XCTAssertEqual(result.lyrics.timingQuality, .lineOnly)
        XCTAssertTrue(result.lyrics.wordLines[0].words.isEmpty)
    }
    func testTranslationsAreExcludedAndNestedTimedSpansDoNotDuplicateWords() throws {
        let xml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body dur="10s"><div>
        <p begin="1s" end="4s"><span begin="1s" end="4s"><span begin="1s" end="2s">One </span><span begin="3s" end="4s">two</span></span></p>
        </div><div ttm:role="x-translation"><p begin="1s" end="4s">Translation</p></div></body></tt>
        """
        let result = try TTMLLyricsParser.parse(xml)
        XCTAssertEqual(result.lyrics.lines.map(\.text), ["One two"])
        XCTAssertEqual(result.lyrics.wordLines[0].words.count, 2)
    }
    func testInvalidOrMissingTimesAndEntitiesAreRejected() {
        for body in ["<p>Untimed</p>", "<p begin=\"4s\" end=\"2s\">Reversed</p>", "<p begin=\"1s\" end=\"99s\">Beyond duration</p>", "<p begin=\"1s\" end=\"3s\"><span begin=\"0s\" end=\"2s\">Outside line</span></p>"] {
            XCTAssertThrowsError(try TTMLLyricsParser.parse(document(body)))
        }
        XCTAssertThrowsError(try TTMLLyricsParser.parse("<!DOCTYPE tt [<!ENTITY x 'Text'>]>" + document("<p begin=\"1s\" end=\"2s\">&x;</p>")))
        XCTAssertThrowsError(try TTMLLyricsParser.parse("<notTTML><body dur=\"10s\"><p begin=\"1s\" end=\"2s\">Words</p></body></notTTML>"))
    }
    func testClockAndOffsetFormsHaveNoGuessedValues() {
        XCTAssertEqual(TTMLLyricsParser.time("4:09.452"), 249.452)
        XCTAssertEqual(TTMLLyricsParser.time("00:04:09.452"), 249.452)
        XCTAssertEqual(TTMLLyricsParser.time("1250ms"), 1.25)
        XCTAssertEqual(TTMLLyricsParser.time("1.25s"), 1.25)
        for bad in ["-1s", "nan", "00:61", "20f", "", "1:2:3:4"] { XCTAssertNil(TTMLLyricsParser.time(bad)) }
    }
}
