import XCTest
import AppKit
import YankiCore
@testable import Yanki

private final class LyricsURLProtocol: URLProtocol {
    static var response: ((URLRequest) -> (Int, Any, TimeInterval))!
    private var pending: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (code, body, delay) = Self.response(request)
        let data = try! JSONSerialization.data(withJSONObject: body)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let response = HTTPURLResponse(url: self.request.url!, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        pending = work; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    override func stopLoading() { pending?.cancel() }
}

@MainActor final class LyricsServiceTests: XCTestCase {
    private func track(_ name: String = "Test Song", duration: Double = 250.079) -> Track {
        Track(id: "test:" + name, title: name, artist: "Test Artist", album: "Test Album", duration: duration, position: 10, playing: false, source: .spotify)
    }
    private func record(_ name: String = "Test Song", duration: Double = 256, synced: String? = "[00:01]First line\n[00:05]Second line", plain: String = "First line\nSecond line") -> [String: Any] {
        var data: [String: Any] = ["id": 123, "trackName": name, "artistName": "Test Artist", "albumName": "Test Album", "duration": duration, "instrumental": false, "plainLyrics": plain]
        if let synced { data["syncedLyrics"] = synced }
        return data
    }
    private func service(enabled: Bool = true, cacheRoot: URL? = nil) -> LyricsService {
        let suite = "TiniTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(enabled, forKey: "onlineLyricsEnabled")
        let root = cacheRoot ?? FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [LyricsURLProtocol.self]
        let session = URLSession(configuration: config)
        let service = LyricsService(session: session, cacheRoot: root, defaults: defaults)
        addTeardownBlock {
            await MainActor.run { service.cancel() }
            session.invalidateAndCancel(); defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        return service
    }
    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Lyrics request did not reach the expected state")
    }

    func testSameAlbumDurationDifferenceLoadsActualLyrics() async throws {
        let result = record()
        LyricsURLProtocol.response = { request in (200, request.url!.path == "/api/search" ? [result] as Any : result as Any, 0) }
        let service = service(); service.fetch(track: track())
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(service.lines.map(\.text), ["First line", "Second line"])
        XCTAssertEqual(service.lines.map(\.time), [1, 5])
        XCTAssertNotNil(service.warning)
    }

    func testSearchPrefersSyncedLyricsOverCloserPlainRecord() async throws {
        let plain = record(duration: 250, synced: nil), synced = record()
        LyricsURLProtocol.response = { request in request.url!.path == "/api/get" ? (200, plain as Any, 0) : (200, [plain, synced] as Any, 0) }
        let service = service(); service.fetch(track: track())
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(service.lines.count, 2)
    }

    func testPlainLyricsRemainAvailableWhenSearchHasNoTimedVersion() async throws {
        let plain = record(duration: 250, synced: nil)
        LyricsURLProtocol.response = { request in request.url!.path == "/api/get" ? (200, plain as Any, 0) : (200, [] as [Any], 0) }
        let service = service(), model = AppModel(lyricsService: service, pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        model.setTrack(track())
        try await waitUntil { service.status == .unsynced && model.lyricsLinesEstimated }
        XCTAssertTrue(model.lyricsAvailable)
        XCTAssertEqual(model.plainLyrics, "First line\nSecond line")
        // Kullanıcı isteği: düz metin sayfa sayfa değil, tahmini satır zamanlarıyla akar.
        // Kaynak zamansız kalır; tahmin yalnızca ayarlarda belirtilir.
        XCTAssertEqual(model.lyrics.map(\.text), ["First line", "Second line"])
        XCTAssertTrue(service.lines.isEmpty)
        XCTAssertEqual(model.lyricTiming, .unsynced)
        model.setTrack(nil)
        XCTAssertEqual(model.plainLyrics, "")
        XCTAssertFalse(model.lyricsAvailable)
    }

    func testWrongSongCannotPopulateCurrentTrack() async throws {
        let wrong = record("Another Song")
        LyricsURLProtocol.response = { request in request.url!.path == "/api/get" ? (200, wrong as Any, 0) : (200, [wrong] as Any, 0) }
        let service = service(); service.fetch(track: track())
        try await waitUntil { service.status == .notFound }
        XCTAssertTrue(service.lines.isEmpty)
        XCTAssertTrue(service.plainLyrics.isEmpty)
    }

    func testTrackSwitchCancelsOldLyricsAndKeepsLyricsScene() async throws {
        let old = record("Old Song"), new = record("New Song", synced: "[00:01]New words")
        LyricsURLProtocol.response = { request in
            let name = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "track_name" }?.value
            let result = name == "Old Song" ? old : new
            return (200, request.url!.path == "/api/search" ? [result] as Any : result as Any, name == "Old Song" ? 0.8 : 0)
        }
        let service = service(), model = AppModel(lyricsService: service, pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        model.sceneMode = .lyrics; model.setTrack(track("Old Song"))
        try await Task.sleep(nanoseconds: 50_000_000)
        model.setTrack(track("New Song"))
        XCTAssertTrue(model.lyrics.isEmpty)
        try await waitUntil { service.status == .ready }
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(model.lyrics.map(\.text), ["New words"])
        XCTAssertEqual(model.sceneMode, .lyrics)
        XCTAssertEqual(service.trackID, "test:New Song")
    }

    func testEnablingLookupFetchesCurrentTrackWithoutSettingsView() async throws {
        let result = record()
        LyricsURLProtocol.response = { request in (200, request.url!.path == "/api/search" ? [result] as Any : result as Any, 0) }
        let service = service(enabled: false), model = AppModel(lyricsService: service, pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        model.setTrack(track()); XCTAssertTrue(model.lyrics.isEmpty)
        service.onlineEnabled = true
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(model.lyrics.count, 2)
    }

    func testUsableSearchResultDoesNotWaitForExactLookup() async throws {
        let result = record()
        var paths: [String] = []
        LyricsURLProtocol.response = { request in
            paths.append(request.url!.path)
            return request.url!.path == "/api/search" ? (200, [result] as Any, 0) : (200, result as Any, 1)
        }
        let service = service(); service.fetch(track: track())
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(paths, ["/api/search"])
    }
    func testPlainTextAppearsBeforeSlowTimedUpgrade() async throws {
        let plain = record(duration: 250, synced: nil), timed = record()
        LyricsURLProtocol.response = { request in
            request.url!.path == "/api/search" ? (200, [plain] as Any, 0) : (200, timed as Any, 0.6)
        }
        let service = service(); service.fetch(track: track())
        try await waitUntil { service.status == .unsynced }
        XCTAssertEqual(service.plainLyrics, "First line\nSecond line")
        XCTAssertTrue(service.lines.isEmpty)
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(service.lines.map(\.time), [1, 5])
    }
    func testRevisitingTrackRestoresMemoryCacheSynchronously() async throws {
        let result = record()
        var requests = 0
        LyricsURLProtocol.response = { request in
            requests += 1
            return (200, request.url!.path == "/api/search" ? [result] as Any : result as Any, 0)
        }
        let service = service(); service.fetch(track: track())
        try await waitUntil { service.status == .ready }
        service.prepare(for: track("Another Song")); XCTAssertTrue(service.lines.isEmpty)
        service.fetch(track: track())
        XCTAssertEqual(service.status, .ready)
        XCTAssertEqual(service.lines.count, 2)
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(service.origin?.contains("önbellek") == true)
    }
    func testNewServiceRestoresDiskCacheSynchronouslyWithoutNetwork() async throws {
        let result = record()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        LyricsURLProtocol.response = { request in (200, request.url!.path == "/api/search" ? [result] as Any : result as Any, 0) }
        let first = service(cacheRoot: root); first.fetch(track: track())
        try await waitUntil { first.status == .ready }
        var requests = 0
        LyricsURLProtocol.response = { _ in requests += 1; return (500, [:], 0) }
        let second = service(cacheRoot: root); second.fetch(track: track())
        XCTAssertEqual(second.status, .ready)
        XCTAssertEqual(second.lines.map(\.time), [1, 5])
        XCTAssertEqual(requests, 0)
    }
    func testRoundedCacheKeyCannotReuseTimingAfterDurationMetadataChanges() async throws {
        let result = record(duration: 258)
        LyricsURLProtocol.response = { request in (200, request.url!.path == "/api/search" ? [result] as Any : result as Any, 0) }
        let service = service(); service.fetch(track: track(duration: 250.49))
        try await waitUntil { service.status == .ready }
        service.fetch(track: track(duration: 250.01))
        XCTAssertEqual(service.status, .unsynced)
        XCTAssertTrue(service.lines.isEmpty)
        XCTAssertFalse(service.plainLyrics.isEmpty)
    }

    func testFailedTimedUpgradeKeepsAlreadyVisibleText() async throws {
        let plain = record(duration: 250, synced: nil)
        var exactRequested = false
        LyricsURLProtocol.response = { request in
            if request.url!.path == "/api/search" { return (200, [plain], 0) }
            exactRequested = true; return (500, [:], 0)
        }
        let service = service(); service.fetch(track: track())
        try await waitUntil { service.status == .unsynced }
        try await waitUntil { exactRequested && service.warning != nil }
        XCTAssertEqual(service.status, .unsynced)
        XCTAssertFalse(service.plainLyrics.isEmpty)
        XCTAssertNil(service.error)
    }
    func testSearchFailureStillTriesExactSignature() async throws {
        let result = record()
        LyricsURLProtocol.response = { request in request.url!.path == "/api/search" ? (500, [:] as Any, 0) : (200, result as Any, 0) }
        let service = service(); service.fetch(track: track())
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(service.lines.count, 2)
    }
    func testSwitchDuringPlainUpgradeCannotRestoreOldSong() async throws {
        let old = record("Old Song", synced: nil), new = record("New Song", synced: "[00:01]New words")
        LyricsURLProtocol.response = { request in
            let name = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "track_name" }?.value
            let result = name == "Old Song" ? old : new
            return (200, request.url!.path == "/api/search" ? [result] as Any : result as Any, request.url!.path == "/api/get" ? 0.6 : 0)
        }
        let service = service(); service.fetch(track: track("Old Song"))
        try await waitUntil { service.status == .unsynced }
        service.fetch(track: track("New Song"))
        XCTAssertTrue(service.plainLyrics.isEmpty)
        try await waitUntil { service.status == .ready }
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(service.lines.map(\.text), ["New words"])
        XCTAssertEqual(service.trackID, "test:New Song")
    }

    func testOldEstimatedPreferenceCannotEnableSyntheticTimes() async throws {
        let result = record(duration: 253, synced: "[00:31.74]First line\n[03:00]Final line", plain: "First line\nFinal line")
        LyricsURLProtocol.response = { request in request.url!.path == "/api/search" ? (200, [result] as Any, 0) : (404, [:] as Any, 0) }
        let service = service(); service.fetch(track: track(duration: 236.59))
        try await waitUntil { service.status == .unsynced }
        XCTAssertTrue(service.lines.isEmpty)
        XCTAssertTrue(service.wordLines.isEmpty)
        XCTAssertEqual(service.timingQuality, .unsynced)
        XCTAssertFalse(service.plainLyrics.isEmpty)
    }
    func testSourceLineTimesNeverInventWordStarts() async throws {
        let result = record()
        LyricsURLProtocol.response = { request in (200, request.url!.path == "/api/search" ? [result] as Any : result as Any, 0) }
        let service = service(); service.fetch(track: track())
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(service.lines.map(\.time), [1, 5])
        XCTAssertEqual(service.timingQuality, .lineOnly)
        XCTAssertTrue(service.wordLines.allSatisfy { $0.words.isEmpty })
    }

    func testWordStageDetectsDifferentLyricsWithSameFirstLineAndCount() {
        let first = [TimedLyric(time: 1, text: "Shared intro"), TimedLyric(time: 5, text: "Old words")]
        let second = [first[0], TimedLyric(time: 5, text: "New words")]
        func stage(_ lines: [TimedLyric]) -> WordStage {
            WordStage(lines: WordLyricTiming.linesOnly(lines, duration: 20).wordLines, cursor: LyricCursor(line: 1, word: 0), style: .bigWords, tint: .white, onLight: false, scatter: 0, tilt: 0, pictures: false, cover: nil, reduced: true)
        }
        XCTAssertNotEqual(stage(first), stage(second))
    }

    func testRemovedSectionsAreAbsentFromNavigation() {
        let pages = SettingsPage.allCases.map(\.rawValue)
        for removed in ["devices", "wallpapers", "mirror", "tools"] { XCTAssertFalse(pages.contains(removed)) }
        XCTAssertTrue(pages.contains("glow"))
    }
    func testGlowFallsBackWithoutCaptureAndHidesWhenPaused() {
        XCTAssertEqual(GlowPlaybackMode(enabled: true, playing: true, locked: true, motion: .audio, audioRunning: false), .steady)
        XCTAssertEqual(GlowPlaybackMode(enabled: true, playing: true, locked: true, motion: .audio, audioRunning: true), .audio)
        XCTAssertEqual(GlowPlaybackMode(enabled: true, playing: true, locked: true, motion: .steady, audioRunning: true), .steady)
        XCTAssertEqual(GlowPlaybackMode(enabled: true, playing: false, locked: true, motion: .audio, audioRunning: true), .hidden)
        XCTAssertEqual(GlowPlaybackMode(enabled: false, playing: true, locked: true, motion: .steady, audioRunning: false), .hidden)
        var envelope = BeatEnvelope()
        for _ in 0..<20 { envelope.steady(playing: true) }
        XCTAssertGreaterThan(envelope.presence, 0.75)
        XCTAssertGreaterThan(envelope.level, 0)
    }
    func testGlowIsHiddenOutsideLockEvenWithMusicAndCapture() {
        for enabled in [true, false] { for motion in GlowMotion.allCases { for capture in [true, false] {
            XCTAssertEqual(GlowPlaybackMode(enabled: enabled, playing: true, locked: false, motion: motion, audioRunning: capture), .hidden)
        } } }
    }
    func testRecordButtonReturnsDirectlyFromCoverAndLyrics() {
        let model = AppModel(lyricsService: service(enabled: false), pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        for scene in [SceneMode.cover, .lyrics] {
            model.sceneMode = scene; model.selectRecord()
            XCTAssertEqual(model.sceneMode, .record)
        }
        model.selectRecord(); XCTAssertEqual(model.sceneMode, .cover)
    }
    func testPlayerBandHitTestingConvertsBothAppKitCoordinateSystems() {
        for size in [CGSize(width: 1710, height: 1107), CGSize(width: 1920, height: 1080)] {
            let origin = PlayerBand.origin(in: size)
            let height = PlayerBand.frame(in: CGRect(origin: .zero, size: size)).height
            let layout = LockSceneLayout(screen: size, mode: .cover)
            for rect in [layout.vinyl, layout.cover, layout.card] {
                let expected = CGPoint(x: rect.midX, y: rect.midY)
                for flipped in [true, false] {
                    let topY = expected.y - origin.y
                    let local = CGPoint(x: expected.x - origin.x, y: flipped ? topY : height - topY)
                    let actual = PlayerBand.scenePoint(local: local, bandHeight: height, flipped: flipped, screen: size)
                    XCTAssertEqual(actual.x, expected.x, accuracy: 0.001)
                    XCTAssertEqual(actual.y, expected.y, accuracy: 0.001)
                    XCTAssertTrue(layout.isInteractive(actual))
                }
            }
        }
    }
    func testDifferentDurationUsesSameSongsTextWithoutWrongTiming() async throws {
        let result = record(duration: 210, synced: "[00:01]Matching song text", plain: "Matching song text")
        LyricsURLProtocol.response = { request in request.url!.path == "/api/get" ? (404, [:] as Any, 0) : (200, [result] as Any, 0) }
        let service = service(), model = AppModel(lyricsService: service, pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        model.locked = true; model.sceneMode = .lyrics; model.setTrack(track(duration: 181))
        try await waitUntil { service.status == .unsynced }
        XCTAssertTrue(model.lyricsAvailable)
        XCTAssertEqual(model.plainLyrics, "Matching song text")
        XCTAssertTrue(service.lines.isEmpty)
        XCTAssertTrue(service.wordLines.isEmpty)
        XCTAssertEqual(model.sceneMode, .lyrics)
        XCTAssertNotNil(service.warning)
    }
    func testLateMetadataForSameTrackRestartsLyricsLookup() async throws {
        let result = record()
        LyricsURLProtocol.response = { request in (200, request.url!.path == "/api/search" ? [result] as Any : result as Any, 0) }
        let service = service(), model = AppModel(lyricsService: service, pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        var incomplete = track(); incomplete.artist = ""
        model.locked = true; model.sceneMode = .lyrics; model.setTrack(incomplete)
        XCTAssertEqual(service.status, .notFound)
        model.setTrack(track())
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(model.lyrics.count, 2)
        XCTAssertEqual(model.sceneMode, .lyrics)
    }

    func testColdLookupRanksThePlayingAlbumAheadOfForeignWordSync() async throws {
        var other = record(duration: 148, synced: "[00:04.29]A")
        other["albumName"] = "Other"; other["hasWordSync"] = true
        let album = record(duration: 148, synced: "[00:01.66]A")
        LyricsURLProtocol.response = { _ in (200, [other, album], 0) }
        let service = service()
        service.fetch(track: track(duration: 148.2))
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(try XCTUnwrap(service.lines.first?.time), 1.66, accuracy: 0.0001)
    }

    func testNewTrackChecksExactSignatureWhenSearchOnlyHasAnotherAlbum() async throws {
        var other = record(duration: 148, synced: "[00:04.29]A")
        other["albumName"] = "Compilation"; other["hasWordSync"] = true
        let exact = record(duration: 148, synced: "[00:01.66]A")
        var paths = [String]()
        LyricsURLProtocol.response = { req in
            paths.append(req.url!.path)
            return (200, paths.count == 1 ? [other] as Any : exact as Any, 0)
        }
        let service = service()
        service.fetch(track: track(duration: 148))
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(paths, ["/api/search", "/api/get"])
        XCTAssertEqual(try XCTUnwrap(service.lines.first?.time), 1.66, accuracy: 0.0001)
    }

    func testOlderCrossAlbumCacheIsUpgradedAndReusedOffline() async throws {
        var old = record(duration: 148, synced: "[00:04.29]A")
        old["albumName"] = "Compilation"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let song = track(duration: 148), first = service(cacheRoot: root)
        LyricsURLProtocol.response = { req in
            req.url!.path == "/api/search" ? (200, [old] as Any, 0) : (404, [:] as Any, 0)
        }
        first.fetch(track: song)
        try await waitUntil { first.status == .ready }
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        var data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        data.removeValue(forKey: "albumChecked")
        try JSONSerialization.data(withJSONObject: data).write(to: file)
        let exact = record(duration: 148, synced: "[00:01.66]A")
        LyricsURLProtocol.response = { _ in (200, [exact], 0) }
        let second = service(cacheRoot: root)
        second.fetch(track: song)
        XCTAssertEqual(second.lines.first?.time, 4.29)
        try await waitUntil { abs((second.lines.first?.time ?? 0) - 1.66) < 0.0001 }
        LyricsURLProtocol.response = { _ in XCTFail("Rechecked cache should be reused"); return (500, [:], 0) }
        let third = service(cacheRoot: root)
        third.fetch(track: song)
        XCTAssertEqual(try XCTUnwrap(third.lines.first?.time), 1.66, accuracy: 0.0001)
    }

    func testCursorRespectsShortWordsAndDoesNotHoldLastWordThroughBreaks() {
        let lines = [
            WordTimedLine(text: "A B", start: 4.29, end: 7.165, words: [
                LyricWord(text: "A", start: 4.29, end: 4.39, estimated: false),
                LyricWord(text: "B", start: 4.39, end: 7.165, estimated: false)]),
            WordTimedLine(text: "C", start: 11.42, end: 14.95, words: [
                LyricWord(text: "C", start: 11.42, end: 14.95, estimated: false)])]
        XCTAssertEqual(LyricCursor.find(in: lines, at: 4.28).line, -1)
        XCTAssertEqual(LyricCursor.find(in: lines, at: 4.38).word, 0)
        XCTAssertEqual(LyricCursor.find(in: lines, at: 4.39).word, 1)
        XCTAssertTrue(LyricCursor.find(in: lines, at: 8).inBreak)
        XCTAssertEqual(LyricCursor.find(in: lines, at: 11.42), LyricCursor(line: 1, word: 0))
        XCTAssertTrue(LyricCursor.find(in: lines, at: 30).inBreak)
        XCTAssertEqual(LyricCursor.find(in: lines, at: 4.29).word, 0)
    }

    func testShortenedPlayUsesOnlyConsistentEstimatesWithoutInventingWordTiming() async throws {
        let plain = (1...10).map { "Line \($0)" }.joined(separator: "\n")
        func variant(_ shift: Int, id: Int) -> [String: Any] {
            let lrc = (1...10).map { String(format: "[00:%02d.00]Line %d", $0 * 4 + shift, $0) }.joined(separator: "\n")
            var version = record(duration: 107 + Double(id), synced: lrc, plain: plain)
            version["id"] = id
            return version
        }
        let choices = [variant(0, id: 1), variant(1, id: 2)]
        LyricsURLProtocol.response = { req in
            req.url!.path == "/api/search" ? (200, choices as Any, 0) : (404, [:] as Any, 0)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let song = track(duration: 100)
        let first = service(cacheRoot: root)
        let model = AppModel(lyricsService: first, pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        model.setTrack(song)
        try await waitUntil { model.lyrics.first?.time == 4.5 }
        XCTAssertTrue(first.lines.isEmpty)
        XCTAssertTrue(first.wordLines.isEmpty)
        XCTAssertTrue(model.lyricsLinesEstimated)
        XCTAssertEqual(model.lyricTiming, .unsynced)
        LyricsURLProtocol.response = { _ in XCTFail("Unnecessary online request"); return (500, [:], 0) }
        let second = service(cacheRoot: root)
        second.fetch(track: song)
        try await waitUntil { second.estimatedVersionLines.first?.time == 4.5 }
        let conflicts = [variant(0, id: 1), variant(7, id: 2)]
        LyricsURLProtocol.response = { req in
            req.url!.path == "/api/search" ? (200, conflicts as Any, 0) : (404, [:] as Any, 0)
        }
        let third = service()
        third.fetch(track: song)
        try await waitUntil { third.status == .unsynced }
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertTrue(third.estimatedVersionLines.isEmpty)
    }

    func testSingleNearbyVersionPreservesBreaksOnlyAsEstimates() async throws {
        let plain = (1...10).map { "Example line \($0)" }.joined(separator: "\n")
        let times = [4, 8, 12, 16, 44, 48, 52, 56, 98, 102]
        let lrc = times.enumerated().map { i,t in
            String(format: "[%02d:%02d.00]Example line %d", t / 60, t % 60, i + 1)
        }.joined(separator: "\n")
        let version = record(duration: 108, synced: lrc, plain: plain)
        LyricsURLProtocol.response = { req in
            req.url!.path == "/api/search" ? (200, [version] as Any, 0) : (404, [:] as Any, 0)
        }
        let lookup = service()
        let model = AppModel(lyricsService: lookup, pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        model.setTrack(track(duration: 100))
        try await waitUntil { lookup.versionGuide.count == 10 && model.lyrics == lookup.versionGuide }
        XCTAssertEqual(model.lyricTiming, .unsynced)
        XCTAssertTrue(lookup.lines.isEmpty && lookup.wordLines.isEmpty && lookup.estimatedVersionLines.isEmpty)
        XCTAssertGreaterThan(model.lyrics[4].time - model.lyrics[3].time, 25)
        XCTAssertLessThan(model.lyrics[9].time, 100)
        XCTAssertTrue(model.wordLines.flatMap(\.words).allSatisfy(\.estimated))
        lookup.prepare(for: nil)
        XCTAssertTrue(lookup.versionGuide.isEmpty)
    }

    func testLongInstrumentalMarginsDoNotStretchAShortVocalSection() async throws {
        let plain = (0..<10).map { "Example line \($0)" }.joined(separator: "\n")
        let lrc = (0..<10).map { String(format: "[02:%02d.00]Example line %d", $0 * 4, $0) }.joined(separator: "\n")
        let version = record(duration: 330, synced: lrc, plain: plain)
        LyricsURLProtocol.response = { req in
            req.url!.path == "/api/search" ? (200, [version] as Any, 0) : (404, [:] as Any, 0)
        }
        let lookup = service()
        lookup.fetch(track: track(duration: 280))
        try await waitUntil { lookup.versionGuide.count == 10 }
        let guide = lookup.versionGuide
        XCTAssertEqual(guide[0].time, 95)
        XCTAssertEqual(guide[9].time - guide[0].time, 36)
        XCTAssertEqual(lookup.timingQuality, .unsynced)
        XCTAssertTrue(lookup.wordLines.isEmpty && lookup.lines.isEmpty)
    }
}
