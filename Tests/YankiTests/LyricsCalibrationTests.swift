import XCTest
import YankiCore
@testable import Yanki

@MainActor final class LyricsCalibrationTests: XCTestCase {
    private func track(_ title: String = "Song", duration: Double = 252.52, album: String = "Album") -> Track {
        Track(id: "spotify:test:" + title, title: title, artist: "Artist", album: album, duration: duration, position: 10, playing: false, source: .spotify)
    }
    private func setup() -> (LyricsService, UserDefaults) {
        let suite = "TiniCalibrationTests." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        let service = LyricsService(defaults: defaults)
        addTeardownBlock { await MainActor.run { service.cancel() }; UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return (service, defaults)
    }
    func testCalibrationStartsAtZeroForEveryRecordingIncludingCakmak() {
        let (service, _) = setup()
        for song in [track(), Track(id: "spotify:spotify:track:1LLew0Q24EfhVRgHllvuf5", title: "Çakmak Çakmak", artist: "Sibel Can", album: "Akşam Sefası", duration: 252.52, position: 10, playing: false, source: .spotify)] {
            service.prepare(for: song)
            XCTAssertEqual(service.timingAdjustment, 0)
            XCTAssertEqual(service.timingAdjustmentLabel, "Kaynak zamanı")
        }
    }
    func testCalibrationSurvivesRelaunchButDoesNotLeakToOtherSongAlbumOrMixedDuration() {
        let (service, defaults) = setup()
        service.prepare(for: track()); service.setTimingAdjustment(0.2)
        let reopened = LyricsService(defaults: defaults)
        reopened.prepare(for: track()); XCTAssertEqual(reopened.timingAdjustment, 0.2)
        for other in [track("Other"), track(duration: 236.59), track(album: "Live Album")] {
            reopened.prepare(for: other); XCTAssertEqual(reopened.timingAdjustment, 0)
        }
        reopened.prepare(for: track()); XCTAssertEqual(reopened.timingAdjustment, 0.2)
    }
    func testPositiveAdjustmentAdvancesLyricClockWhilePlaybackAndSourceLinesStayUnchanged() {
        let (service, defaults) = setup()
        let model = AppModel(lyricsService: service, pulseProfiles: PulseProfileService(lookupEnabled: false), vocalSync: VocalSyncService(defaults: defaults), startPolling: false)
        model.setTrack(track())
        let original = [TimedLyric(time: 10.1, text: "First"), TimedLyric(time: 12.345, text: "Second")]
        model.lyrics = original
        service.setTimingAdjustment(0.2)
        XCTAssertEqual(model.position(), 10)
        XCTAssertEqual(model.lyricPosition(), 10.2, accuracy: 0.00001)
        XCTAssertNil(LRCParser.activeIndex(in: original, at: model.position()))
        XCTAssertEqual(LRCParser.activeIndex(in: original, at: model.lyricPosition()), 0)
        XCTAssertEqual(model.lyrics, original)
        XCTAssertEqual(service.timingAdjustmentLabel, "200 ms önde")
        service.setTimingAdjustment(-0.1)
        XCTAssertEqual(model.position(), 10)
        XCTAssertEqual(model.lyricPosition(), 9.9, accuracy: 0.00001)
        XCTAssertEqual(service.timingAdjustmentLabel, "100 ms geride")
        XCTAssertEqual(model.lyrics, original)
    }
    func testResetOnlyRemovesCurrentRecordingCalibration() {
        let (service, defaults) = setup()
        service.prepare(for: track()); service.setTimingAdjustment(0.2)
        service.prepare(for: track("Other")); service.setTimingAdjustment(-0.3)
        service.prepare(for: track()); service.setTimingAdjustment(0)
        XCTAssertEqual(service.timingAdjustment, 0)
        let reloaded = LyricsService(defaults: defaults)
        reloaded.prepare(for: track()); XCTAssertEqual(reloaded.timingAdjustment, 0)
        reloaded.prepare(for: track("Other")); XCTAssertEqual(reloaded.timingAdjustment, -0.3)
    }
    func testFineStepsBoundsAndInvalidValues() {
        let (service, _) = setup()
        service.setTimingAdjustment(0.2); XCTAssertEqual(service.timingAdjustment, 0)
        service.prepare(for: track())
        for _ in 0..<3 { service.setTimingAdjustment(service.timingAdjustment + 0.1) }
        XCTAssertEqual(service.timingAdjustment, 0.3)
        service.setTimingAdjustment(.nan); service.setTimingAdjustment(.infinity)
        XCTAssertEqual(service.timingAdjustment, 0.3)
        service.setTimingAdjustment(99); XCTAssertEqual(service.timingAdjustment, 5)
        service.setTimingAdjustment(-99); XCTAssertEqual(service.timingAdjustment, -5)
        service.prepare(for: nil); XCTAssertEqual(service.timingAdjustment, 0)
        XCTAssertFalse(service.canAdjustTiming)
        service.prepare(for: .demo); service.setTimingAdjustment(0.2)
        XCTAssertEqual(service.timingAdjustment, 0); XCTAssertFalse(service.canAdjustTiming)
    }
    func testAdjustedLyricClockRemainsWithinRecordingAndNoTrackHasZeroClock() {
        let (service, defaults) = setup()
        let model = AppModel(lyricsService: service, pulseProfiles: PulseProfileService(lookupEnabled: false), vocalSync: VocalSyncService(defaults: defaults), startPolling: false)
        var song = track(); song.position = 0.05
        model.setTrack(song); service.setTimingAdjustment(-0.2)
        XCTAssertEqual(model.lyricPosition(), 0)
        song.position = song.duration - 0.05
        model.setTrack(song); service.setTimingAdjustment(0.2)
        XCTAssertEqual(model.lyricPosition(), song.duration)
        model.setTrack(nil); XCTAssertEqual(model.lyricPosition(), 0)
    }
}
