import XCTest
import AppKit
@testable import YankiCore

final class YankiCoreTests: XCTestCase {
    func testLRCTimestampsOffsetsAndMultipleTags() {
        let lines = LRCParser.parse("[offset:-500]\n[00:01.25][00:03.500]Bir şarkı\n[00:00.50]Başlangıç\n[00:70.00]Geçersiz")
        XCTAssertEqual(lines.map(\.text), ["Başlangıç", "Bir şarkı", "Bir şarkı"])
        XCTAssertEqual(lines.map(\.time), [0, 0.75, 3])
        XCTAssertEqual(LRCParser.activeIndex(in: lines, at: 2.9), 1)
        XCTAssertEqual(LRCParser.activeIndex(in: lines, at: 3), 2)
        XCTAssertNil(LRCParser.activeIndex(in: lines, at: -1))
    }
    func testLyricsRejectUntimedOversizedAndInvalidPositions() {
        XCTAssertTrue(LRCParser.parse("[ar:Sanatçı]\nZaman damgası yok").isEmpty)
        XCTAssertTrue(LRCParser.parse(String(repeating: "a", count: 512_001)).isEmpty)
        XCTAssertNil(LRCParser.activeIndex(in: [TimedLyric(time: 0, text: "Söz")], at: .nan))
    }
    func testFloatingRecordDoesNotInterceptTransparentCorners() {
        let layout = FloatingPlayerLayout(size: CGSize(width: 450, height: 430))
        XCTAssertTrue(layout.contains(CGPoint(x: layout.art.midX, y: layout.art.midY), circularArt: true))
        let corner = CGPoint(x: layout.art.minX + 1, y: layout.art.minY + 1)
        XCTAssertFalse(layout.contains(corner, circularArt: true))
        XCTAssertTrue(layout.contains(corner, circularArt: false))
        XCTAssertTrue(layout.contains(CGPoint(x: layout.card.midX, y: layout.card.midY), circularArt: true))
        XCTAssertFalse(layout.contains(CGPoint(x: 2, y: 2), circularArt: false))
    }
    func testFloatingPlayerFitsSmallScreensWithoutArtCardOverlap() {
        for size in [CGSize(width: 450, height: 430), CGSize(width: 450, height: 276), CGSize(width: 330, height: 340)] {
            let layout = FloatingPlayerLayout(size: size)
            XCTAssertLessThan(layout.art.maxY, layout.card.minY)
            XCTAssertLessThanOrEqual(layout.card.maxY, size.height)
            XCTAssertLessThanOrEqual(layout.card.maxX, size.width)
        }
    }
    func testAppleEventMetadataPreservesUnicodeNewlinesAndRealNumbers() throws {
        let code = "return {\"playing\", \"Bir\" & linefeed & \"İki\", \"Üç: Dört\", \"Albüm\", 123.5, 12.25, \"https://example.com/art.jpg\", \"track-1\"}"
        var error: NSDictionary?
        let descriptor = try XCTUnwrap(NSAppleScript(source: code)?.executeAndReturnError(&error))
        XCTAssertNil(error)
        let track = try XCTUnwrap(MusicSnapshotDecoder.decode(descriptor, source: .spotify))
        XCTAssertEqual(track.title, "Bir\nİki"); XCTAssertEqual(track.artist, "Üç: Dört")
        XCTAssertEqual(track.duration, 123.5); XCTAssertEqual(track.position, 12.25)
        XCTAssertEqual(track.id, "spotify:track-1"); XCTAssertTrue(track.playing)
    }
    func testMalformedAndStoppedAppleEventsHaveNoTrack() {
        XCTAssertNil(MusicSnapshotDecoder.decode(NSAppleEventDescriptor.list(), source: .music))
        XCTAssertNil(MusicSnapshotDecoder.decode(NSAppleEventDescriptor(string: "not a track"), source: .spotify))
    }
    func testSilenceHasNoEnergyOrLight() throws {
        let levels = try XCTUnwrap(SpectrumAnalyzer().process(Array(repeating: 0, count: 2048), sampleRate: 48_000))
        XCTAssertEqual(levels.energy, 0); XCTAssertEqual(levels.bass, 0)
        XCTAssertTrue(levels.bands.allSatisfy { $0 == 0 })
    }
    func testFFTIdentifiesBassAndMidToneInDifferentBands() throws {
        func strongest(_ frequency: Double) throws -> Int {
            let samples = (0..<2048).map { Float(sin(2 * .pi * frequency * Double($0) / 48_000) * 0.5) }
            let levels = try XCTUnwrap(SpectrumAnalyzer().process(samples, sampleRate: 48_000))
            XCTAssertGreaterThan(levels.energy, 0.5)
            XCTAssertTrue(levels.bands.allSatisfy { $0.isFinite && (0...1).contains($0) })
            return try XCTUnwrap(levels.bands.enumerated().max(by: { $0.element < $1.element })?.offset)
        }
        XCTAssertTrue((2...5).contains(try strongest(100)))
        XCTAssertTrue((11...14).contains(try strongest(1000)))
    }
    func testAudioBuffersAccumulateAndLightsDecay() throws {
        let analyzer = SpectrumAnalyzer()
        XCTAssertNil(analyzer.process(Array(repeating: 0.5, count: 1024), sampleRate: 48_000))
        XCTAssertNotNil(analyzer.process(Array(repeating: 0.5, count: 1024), sampleRate: 48_000))
        let tone = (0..<2048).map { Float(sin(2 * .pi * 1000 * Double($0) / 48_000)) }
        _ = analyzer.process(tone, sampleRate: 48_000)
        var result = AudioLevels.silence
        for _ in 0..<30 { result = try XCTUnwrap(analyzer.process(Array(repeating: 0, count: 2048), sampleRate: 48_000)) }
        XCTAssertLessThan(result.bands.max() ?? 1, 0.01)
        XCTAssertEqual(result.energy, 0)
    }
    func testInvalidSamplesNeverEscapeAsNaN() throws {
        let analyzer = SpectrumAnalyzer()
        XCTAssertNil(analyzer.process([1], sampleRate: 0))
        let levels = try XCTUnwrap(analyzer.process(Array(repeating: .nan, count: 2048), sampleRate: 48_000))
        XCTAssertEqual(levels.energy, 0); XCTAssertTrue(levels.bands.allSatisfy(\.isFinite))
    }
    func testFocusPauseResumeUsesElapsedTime() {
        var focus = FocusSession(minutes: 25)
        let start = Date(timeIntervalSince1970: 1000)
        focus.start(at: start)
        focus.pause(at: start.addingTimeInterval(100))
        XCTAssertEqual(focus.remaining(at: start.addingTimeInterval(1000)), 1400)
        focus.start(at: start.addingTimeInterval(2000))
        XCTAssertFalse(focus.finishIfNeeded(at: start.addingTimeInterval(3399)))
        XCTAssertTrue(focus.finishIfNeeded(at: start.addingTimeInterval(3400)))
        XCTAssertFalse(focus.finishIfNeeded(at: start.addingTimeInterval(3401)))
        XCTAssertEqual(focus.remaining(at: start), 1500)
    }
    func testLockLayoutLeavesClockAndLoginClearAcrossDisplays() {
        for screen in [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: -1920, y: 80, width: 1920, height: 1080), CGRect(x: 500, y: -900, width: 800, height: 600), CGRect(x: 0, y: 0, width: 2560, height: 1440)] {
            let panel = OverlayGeometry.lockPanel(in: screen)
            XCTAssertTrue(screen.contains(panel))
            XCTAssertGreaterThan(panel.minY, screen.minY + screen.height * 0.25)
            XCTAssertLessThan(panel.maxY, screen.minY + screen.height * 0.74)
        }
    }
    func testPlaybackBoundsAndFormatting() {
        let track = Track(id: "a", title: "A\tB", artist: "Üç\nDört", album: "", duration: 120, position: 500, playing: true, source: .spotify)
        XCTAssertEqual(track.progress, 1); XCTAssertEqual(track.position, 120)
        XCTAssertEqual(PlaybackTime.format(.nan), "0:00")
        XCTAssertEqual(PlaybackTime.format(-1), "0:00")
        XCTAssertEqual(PlaybackTime.format(125), "2:05")
        let invalid = Track(id: "b", title: "", artist: "", album: "", duration: .infinity, position: .nan, playing: false, source: .music)
        XCTAssertEqual(invalid.progress, 0)
    }
}
