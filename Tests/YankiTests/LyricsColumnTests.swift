import XCTest
import YankiCore
@testable import Yanki

@MainActor final class LyricsColumnTests: XCTestCase {
    func testEveryLyricStyleKeepsCoverAndBoundedRightColumn() {
        let defaults = UserDefaults.standard, old = UserDefaults.standard.object(forKey: "lyricKind")
        defer { if let old { defaults.set(old, forKey: "lyricKind") } else { defaults.removeObject(forKey: "lyricKind") } }
        let model = AppModel(pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        model.sceneMode = .lyrics
        for style in LyricStyle.allCases {
            model.lyricStyle = style
            let layout = model.lockLayout(in: CGSize(width: 1710, height: 1107))
            XCTAssertEqual(layout.mode, .lyrics)
            XCTAssertGreaterThan(layout.cover.width, 400)
            XCTAssertLessThan(layout.cover.maxX, layout.lyrics.minX)
            XCTAssertLessThan(layout.lyrics.width, layout.screen.width / 3)
            XCTAssertGreaterThan(layout.card.minY, layout.cover.maxY)
            XCTAssertTrue(layout.isInteractive(CGPoint(x: layout.cover.midX, y: layout.cover.midY)))
            XCTAssertTrue(layout.isInteractive(CGPoint(x: layout.vinyl.midX, y: layout.vinyl.midY)))
        }
    }
    func testExistingPreferencesSwitchToReferenceLayoutOnce() {
        let suite = "TiniColumnTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "tiniMigrationV2")
        defaults.set(4, forKey: "lyricKind")
        defaults.set(0, forKey: "lyricColor")
        defaults.set(3, forKey: "lyricBackground")
        AppPreferences.migrate(defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "lyricKind"), 0)
        XCTAssertEqual(defaults.integer(forKey: "lyricColor"), 1)
        XCTAssertEqual(defaults.integer(forKey: "lyricBackground"), 2)
        defaults.set(2, forKey: "lyricKind")
        AppPreferences.migrate(defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "lyricKind"), 2)
    }

    func testOffscreenPreviewSleepsButWarmsBeforeReentry() {
        let size = CGSize(width: 560, height: 480)
        func shouldDraw(_ y: Double) -> Bool {
            LockPreview.needsScene(frame: CGRect(x: 0, y: y, width: 560, height: 340), viewport: size)
        }
        XCTAssertFalse(shouldDraw(900))
        XCTAssertTrue(shouldDraw(500))
        XCTAssertTrue(shouldDraw(300))
        XCTAssertTrue(shouldDraw(-339))
        XCTAssertFalse(shouldDraw(-420))
        XCTAssertTrue(LockPreview.needsScene(frame: .zero, viewport: nil))
    }

    func testReplacingMiddleLineInvalidatesWordAndEventCaches() {
        let model = AppModel(startPolling: false)
        model.lyrics = [TimedLyric(time: 0, text: "start"), TimedLyric(time: 2, text: "middle"), TimedLyric(time: 8, text: "end")]
        let key = model.wordLinesKey()
        XCTAssertEqual(model.wordLines[1].start, 2)
        model.lyrics[1] = TimedLyric(time: 5, text: "middle")
        XCTAssertNotEqual(key, model.wordLinesKey())
        XCTAssertEqual(model.wordLines[1].start, 5)
    }

    func testStarsDoNotKeepSingingThroughAnInstrumentalOrCutARealHeldWord() {
        let lines = EstimatedWordTiming.lines([TimedLyric(time: 1, text: "Sample"),
                                               TimedLyric(time: 50, text: "Next")], duration: 120)
        XCTAssertTrue(LyricCursor.find(in: lines, at: 3).showsConstellation)
        XCTAssertFalse(LyricCursor.find(in: lines, at: 30).showsConstellation)
        XCTAssertTrue(LyricCursor.find(in: lines, at: 50).showsConstellation)
        XCTAssertFalse(LyricCursor.find(in: lines, at: 65).showsConstellation)
        let held = LyricWord(text: "Sample", start: 1, end: 18, estimated: false)
        let real = [WordTimedLine(text: held.text, start: 1, end: 18, words: [held])]
        XCTAssertTrue(LyricCursor.find(in: real, at: 16).showsConstellation)
    }
}
