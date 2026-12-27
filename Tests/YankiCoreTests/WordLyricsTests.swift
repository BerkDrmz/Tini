import XCTest
@testable import YankiCore

final class WordLyricsTests: XCTestCase {
    func testLineTimingNeverInventsWordStarts() {
        let lyrics = WordLyricTiming.linesOnly([TimedLyric(time: 1, text: "Bir güzel gün"), TimedLyric(time: 5, text: "Bitti")], duration: 8)
        XCTAssertEqual(lyrics.timingQuality, .lineOnly)
        XCTAssertEqual(lyrics.lines[0].text, "Bir güzel gün")
        XCTAssertEqual(lyrics.wordLines[0].end, 5)
        XCTAssertEqual(lyrics.wordLines[1].end, 8)
        XCTAssertTrue(lyrics.wordLines[0].words.isEmpty)
    }
    func testLyricsfileUsesRealWordTimesAndRejectsMalformedData() throws {
        let yaml = """
        version: "1.0"
        metadata:
          title: Şarkı
          artist: Sanatçı
        lines:
          - text: "Bir gün"
            start_ms: 1000
            end_ms: 3000
            words:
              - text: "Bir "
                start_ms: 1000
                end_ms: 1500
              - text: gün
                start_ms: 1500
                end_ms: 3000
        """
        let parsed = try LyricsfileParser.parse(yaml, duration: 10)
        XCTAssertEqual(parsed.timingQuality, .actualWords)
        XCTAssertEqual(parsed.wordLines[0].activeWordIndices(at: 1.6), [1])
        XCTAssertThrowsError(try LyricsfileParser.parse(yaml.replacingOccurrences(of: "start_ms: 1000", with: "start_ms: -1"), duration: 10))
        XCTAssertThrowsError(try LyricsfileParser.parse("version: '1.0'\nversion: '2.0'", duration: 10))
    }
    func testIdentityRejectsWrongRecordingAndVersion() {
        let track = Track(id: "x", title: "Şarkı", artist: "Sanatçı", album: "", duration: 180, position: 0, playing: true, source: .spotify)
        XCTAssertTrue(LyricsIdentityMatcher.matches(track: track, title: "Sarki", artist: "Sanatci", duration: 181))
        XCTAssertFalse(LyricsIdentityMatcher.matches(track: track, title: "Şarkı (Live)", artist: "Sanatçı", duration: 180))
        XCTAssertFalse(LyricsIdentityMatcher.matches(track: track, title: "Şarkı", artist: "Başka", duration: 180))
        XCTAssertFalse(LyricsIdentityMatcher.matches(track: track, title: "Şarkı", artist: "Sanatçı", duration: 185))
    }
    func testDurationToleranceRequiresMatchingAlbumAndIsBounded() {
        let track = Track(id: "t", title: "Sen Başkasın", artist: "Tarkan", album: "Karma", duration: 250.079, position: 0, playing: false, source: .spotify)
        XCTAssertTrue(LyricsIdentityMatcher.matches(track: track, title: "Sen Baskasin", artist: "Tarkan", duration: 256, album: "Karma"))
        XCTAssertFalse(LyricsIdentityMatcher.matches(track: track, title: "Sen Başkasın", artist: "Tarkan", duration: 256))
        XCTAssertFalse(LyricsIdentityMatcher.matches(track: track, title: "Sen Başkasın", artist: "Tarkan", duration: 256, album: "Another Album"))
        XCTAssertFalse(LyricsIdentityMatcher.matches(track: track, title: "Sen Başkasın (Live)", artist: "Tarkan", duration: 256, album: "Karma"))
        XCTAssertFalse(LyricsIdentityMatcher.matches(track: track, title: "Sen Başkasın", artist: "Tarkan", duration: 270, album: "Karma"))
    }
}
