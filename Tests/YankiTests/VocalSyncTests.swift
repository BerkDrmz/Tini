import XCTest
import YankiCore
@testable import Yanki

@MainActor final class VocalSyncTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let suite = "TiniVocalTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
    func testOptInPersistsAndPausedOrMissingLyricsNeverStartCapture() {
        let defaults = defaults(), service = VocalSyncService(defaults: defaults)
        XCTAssertFalse(service.enabled)
        service.enabled = true
        XCTAssertTrue(VocalSyncService(defaults: defaults).enabled)
        service.update(track: .demo, lines: [], wordTiming: false, sourceID: "fixture", position: 0, active: false, audioRunning: false, captureError: nil)
        XCTAssertFalse(service.wantsAudio); XCTAssertFalse(service.listening); XCTAssertEqual(service.adjustment, 0)
        service.enabled = false
        XCTAssertEqual(service.status, "Kapalı")
    }
    func testAutomaticModeDoesNotDoubleApplyPreviouslySavedManualCorrection() {
        let defaults = defaults(), speech = VocalSyncService(defaults: defaults), lyrics = LyricsService(defaults: defaults)
        let model = AppModel(lyricsService: lyrics, pulseProfiles: PulseProfileService(lookupEnabled: false), vocalSync: speech, startPolling: false)
        model.setTrack(Track(id: "fixture", title: "Fixture", artist: "Fixture", album: "Fixture", duration: 200, position: 10, playing: false, source: .spotify))
        lyrics.setTimingAdjustment(0.2)
        XCTAssertEqual(model.lyricPosition(), 10.2, accuracy: 0.0001)
        speech.enabled = true
        XCTAssertEqual(model.lyricPosition(), 10, accuracy: 0.0001)
        XCTAssertFalse(speech.calibrated)
        speech.enabled = false
        XCTAssertEqual(model.lyricPosition(), 10.2, accuracy: 0.0001)
    }
    func testAudioClockRejectsDroppedFramesAndResetsBetweenRecognitionSessions() {
        let feeder = VocalAudioFeeder()
        feeder.reset(active: true)
        feeder.append(Array(repeating: 0.1, count: 480), sampleRate: 48_000, hostTime: 100)
        feeder.append(Array(repeating: 0.1, count: 480), sampleRate: 48_000, hostTime: 100.01)
        XCTAssertEqual(feeder.snapshot().seconds, 0.02, accuracy: 0.0001)
        XCTAssertFalse(feeder.snapshot().discontinuous)
        feeder.append(Array(repeating: 0.1, count: 480), sampleRate: 48_000, hostTime: 101)
        XCTAssertTrue(feeder.snapshot().discontinuous)
        feeder.reset(active: false)
        XCTAssertNil(feeder.snapshot().origin)
        feeder.append([0.1], sampleRate: 48_000, hostTime: 102)
        XCTAssertNil(feeder.snapshot().origin)
    }
    func testLiveResamplingKeepsTimingAndBoundsTheAudioWindow() {
        let feeder = VocalAudioFeeder(); feeder.reset(active: true)
        let packet = Array(repeating: Float(0.1), count: 480)
        for index in 0..<4000 { feeder.append(packet, sampleRate: 48_000, hostTime: 100 + Double(index) * 0.01) }
        let window = feeder.window(after: 0)!
        XCTAssertEqual(window.through, 40, accuracy: 0.001)
        XCTAssertEqual(window.samples.count, 18 * 16_000)
        XCTAssertEqual(window.hostTime, 122, accuracy: 0.01)
        XCTAssertFalse(feeder.snapshot().discontinuous)
        feeder.reset(active: false); XCTAssertNil(feeder.window(after: 0))
    }
    func testVerifiedCorrectionSurvivesPauseButNotSourceChangeOrExplicitReset() {
        let defaults = defaults(); defaults.set(true, forKey: "autoLyricSyncEnabled")
        let service = VocalSyncService(defaults: defaults)
        let song = Track(id: "fixture", title: "Fixture", artist: "Fixture", album: "Fixture", duration: 200, position: 20, playing: false, source: .spotify)
        let texts = ["Bir gün yine sana döneceğim", "Bu gece seni çok özledim"]
        let lines = zip(texts, [10.3, 14.3]).map { WordTimedLine(text: $0.0, start: $0.1, end: $0.1 + 3, words: []) }
        service.playerPosition = { 20 }
        service.update(track: song, lines: lines, wordTiming: false, sourceID: "fixture", position: 20, active: false, audioRunning: false, captureError: nil)
        let words = zip(texts, [10.0, 14.0]).flatMap { text, start in
            text.split(separator: " ").enumerated().map { RecognizedVocalWord(text: String($0.element), position: start + Double($0.offset) * 0.3, duration: 0.25, confidence: 0.9) }
        }
        let origin = ProcessInfo.processInfo.systemUptime - 20
        let audit = service.timingAudit
        audit.draw(reference: 10.3, position: 10.31, latency: 0.1, host: origin + 10.31)
        service.consume(words, origin: origin)
        XCTAssertEqual(service.timingSummary?.medianMS, 210)
        XCTAssertTrue(service.calibrated); XCTAssertEqual(service.adjustment, 0.3, accuracy: 0.02)
        service.update(track: song, lines: lines, wordTiming: false, sourceID: "fixture", position: 20, active: false, audioRunning: false, captureError: nil)
        XCTAssertTrue(service.calibrated); XCTAssertEqual(service.adjustment, 0.3, accuracy: 0.02)
        XCTAssertFalse(service.wantsAudio); XCTAssertFalse(service.listening)
        service.update(track: song, lines: lines, wordTiming: false, sourceID: "changed-source", position: 20, active: false, audioRunning: false, captureError: nil)
        XCTAssertFalse(service.calibrated); XCTAssertEqual(service.adjustment, 0)
        XCTAssertFalse(audit === service.timingAudit)
        XCTAssertNil(service.timingSummary)
        service.stop(); XCTAssertTrue(service.recognizedPreview.isEmpty)
    }

    func testWindowWrapSilenceAndQuietSamples() throws {
        let feeder = VocalAudioFeeder()
        feeder.reset(active: true)
        let quiet = Array(repeating: Float(0.000001), count: 16_000)
        let silent = Array(repeating: Float(0), count: 16_000)
        for i in 0..<18 { feeder.append(silent, sampleRate: 16_000, hostTime: 100 + Double(i)) }
        XCTAssertNil(feeder.window(after: 0))
        feeder.append(quiet, sampleRate: 16_000, hostTime: 118)
        let window = try XCTUnwrap(feeder.window(after: 0))
        XCTAssertEqual(window.hostTime, 101)
        XCTAssertEqual(window.samples.count, 18 * 16_000)
        XCTAssertEqual(window.samples.suffix(16_000), quiet[...])
        XCTAssertNil(feeder.window(after: 12))
        for i in 19..<37 { feeder.append(silent, sampleRate: 16_000, hostTime: 100 + Double(i)) }
        XCTAssertNil(feeder.window(after: 19))
        XCTAssertEqual(feeder.snapshot().seconds, 37)
    }

    func testVaryingPacketSizesKeepTheSameAudioClock() throws {
        let feeder = VocalAudioFeeder()
        feeder.reset(active: true)
        var frames = 0
        for _ in 0..<600 {
            for n in [512, 256, 1024, 128] {
                feeder.append(Array(repeating: Float(0.2), count: n), sampleRate: 48_000, hostTime: 100 + Double(frames) / 48_000)
                frames += n
            }
        }
        let window = try XCTUnwrap(feeder.window(after: 0))
        XCTAssertEqual(window.samples.count, 288_000)
        XCTAssertEqual(window.hostTime, 106, accuracy: 0.001)
        XCTAssertEqual(window.through, 24, accuracy: 0.001)
        XCTAssertTrue(window.samples.allSatisfy { abs($0 - 0.2) < 0.001 })
    }

    func testReferenceBoundIncludesEveryPossibleOffsetAndRejectsEmptyPhrases() {
        let line = WordTimedLine(text: "one two three", start: 20, end: 24, words: [])
        let reference = VocalReference(lines: [line], wordTiming: false)
        XCTAssertTrue(reference.canMatch(window: 0...12))
        XCTAssertTrue(reference.canMatch(window: 28...46))
        XCTAssertFalse(reference.canMatch(window: 0...11.99))
        XCTAssertFalse(reference.canMatch(window: 28.01...50))
        let service = VocalSyncService(defaults: defaults())
        service.enabled = true
        let track = Track(id: "a", title: "Fixture", artist: "Test", album: "", duration: 123, position: 30, playing: true, source: .spotify)
        service.update(track: track, lines: [WordTimedLine(text: "A B", start: 1, end: 3, words: [])],
                       wordTiming: false, sourceID: "test", position: 30, active: true, audioRunning: true, captureError: nil)
        XCTAssertFalse(service.wantsAudio)
        XCTAssertEqual(service.analysisCount, 0)
    }

    func testAdaptiveCadencePreservesFirstMatchAndReactsToUncertainty() {
        var cadence = RecognitionCadence()
        let texts = ["blue trees grow", "birds fly away", "three leaves fall"]
        let lines = texts.enumerated().map { index, text in
            WordTimedLine(text: text, start: Double(index * 4), end: Double(index * 4 + 3), words: [])
        }
        let reference = VocalReference(lines: lines, wordTiming: false)
        var words: [RecognizedVocalWord] = []
        for (i,text) in texts.enumerated() {
            for (j,w) in text.split(separator: " ").enumerated() {
                words.append(RecognizedVocalWord(text: String(w), position: Double(i * 4) + 0.1 + Double(j) * 0.3, duration: 0.25, confidence: 0.95))
            }
        }
        var report = reference.match(in: words)
        XCTAssertEqual(report.anchors.count, 3)
        cadence.observe(measured: -0.1, evidence: 3, report: report)
        XCTAssertFalse(cadence.compact)
        cadence.observe(measured: -0.12, evidence: 5, report: report)
        XCTAssertTrue(cadence.compact)
        XCTAssertEqual(cadence.interval, 8)
        XCTAssertEqual(cadence.windowSeconds(elapsed: 9), 9)
        XCTAssertEqual(cadence.windowSeconds(elapsed: 9.6), 9.6)
        XCTAssertEqual(cadence.windowSeconds(elapsed: 11), 18)
        cadence.observe(measured: 0.15, evidence: 5, report: report)
        XCTAssertFalse(cadence.compact)
        cadence.observe(measured: -0.1, evidence: 4, report: report)
        XCTAssertFalse(cadence.compact)
        cadence.observe(measured: -0.1, evidence: 4, report: report)
        XCTAssertTrue(cadence.compact)
        XCTAssertEqual(cadence.interval, 8)
        report.ambiguousMatches = 1
        cadence.observe(measured: -0.1, evidence: 4, report: report)
        XCTAssertFalse(cadence.compact)
        cadence.observe(measured: nil, evidence: 4, report: report)
        XCTAssertFalse(cadence.compact)
    }

    func testStableWindowIncludesDriftAtEightSecondsAndRetainsRecoveryHistory() throws {
        let reference = VocalReference(lines: [
            WordTimedLine(text: "blue trees grow", start: 1, end: 3, words: []),
            WordTimedLine(text: "birds fly away", start: 5, end: 7, words: [])
        ], wordTiming: false)
        let words = "blue trees grow birds fly away".split(separator: " ").enumerated().map { index, word in
            RecognizedVocalWord(text: String(word), position: [1, 1.3, 1.6, 5, 5.3, 5.6][index], duration: 0.25, confidence: 0.95)
        }
        let report = reference.match(in: words)
        var cadence = RecognitionCadence()
        for _ in 0..<2 { cadence.observe(measured: 0, evidence: 4, report: report) }
        XCTAssertTrue(cadence.compact)
        let feeder = VocalAudioFeeder()
        feeder.reset(active: true)
        for i in 0..<26 {
            feeder.append([Float](repeating: Float(i), count: 16_000), sampleRate: 16_000, hostTime: 100 + Double(i))
            if i == 24 { XCTAssertNil(feeder.window(after: 18, cadence: cadence)) }
        }
        let recent = try XCTUnwrap(feeder.window(after: 18, cadence: cadence))
        XCTAssertEqual(recent.through, 26)
        XCTAssertEqual(recent.samples.count, 144_000)
        XCTAssertEqual(recent.hostTime, 117)
        XCTAssertEqual(recent.samples.first, 17)
        XCTAssertEqual(recent.samples.last, 25)
        cadence.observe(measured: 0.8, evidence: 4, report: report)
        let full = try XCTUnwrap(feeder.window(after: 18, cadence: cadence))
        XCTAssertEqual(full.samples.count, 288_000)
        XCTAssertEqual(full.hostTime, 108)
        XCTAssertEqual(full.samples.suffix(recent.samples.count), recent.samples[...])
    }

    func testModelIsRetainedForShortPausesOnly() {
        XCTAssertFalse(VocalSyncService.shouldReleaseModel(enabled: true, idle: 0))
        XCTAssertFalse(VocalSyncService.shouldReleaseModel(enabled: true, idle: 299))
        XCTAssertTrue(VocalSyncService.shouldReleaseModel(enabled: true, idle: 300))
        XCTAssertTrue(VocalSyncService.shouldReleaseModel(enabled: false, idle: 0))
    }
}
