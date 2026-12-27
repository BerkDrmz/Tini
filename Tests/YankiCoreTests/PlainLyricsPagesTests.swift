import XCTest
@testable import YankiCore

final class PlainLyricsPagesTests: XCTestCase {
    func testPagesPreserveEveryLineIncludingRepeatedChorusAndFinalLine() {
        let text = "Intro\n\nFirst line\r\nChorus\nChorus\nVerse\nFinal line"
        let pages = PlainLyricsPages(text)
        XCTAssertEqual(pages.pages.count, 2)
        XCTAssertEqual(pages.pages.flatMap { $0 }, ["Intro", "First line", "Chorus", "Chorus", "Verse", "Final line"])
        XCTAssertEqual(pages.lines(at: 1), ["Verse", "Final line"])
        XCTAssertTrue(pages.pages.allSatisfy { $0.count <= 4 })
    }
    func testPageNavigationClampsAtEndsAndHandlesEmptyText() {
        let pages = PlainLyricsPages("One\nTwo\nThree", linesPerPage: 2)
        XCTAssertEqual(pages.lines(at: -1), ["One", "Two"])
        XCTAssertEqual(pages.lines(at: 99), ["Three"])
        XCTAssertTrue(PlainLyricsPages("\n \n").lines(at: 9).isEmpty)
        XCTAssertEqual(PlainLyricsPages("One\nTwo", linesPerPage: 0).pages.count, 2)
    }
}
