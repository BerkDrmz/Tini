import XCTest
import YankiCore
@testable import Yanki

private final class MusixmatchTestKeys: LyricsAPIKeyStore {
    var value: String?
    init(_ value: String? = "test-only-key") { self.value = value }
    func read() -> String? { value }
    func save(_ value: String) throws { self.value = value }
    func remove() throws { value = nil }
}

private final class MusixmatchURLProtocol: URLProtocol {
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

@MainActor final class MusixmatchLyricsTests: XCTestCase {
    private func track(_ name: String = "Test Song") -> Track {
        Track(id: "test:" + name, title: name, artist: "Test Artist", album: "Test Album", duration: 236.59, position: 30, playing: true, source: .spotify)
    }
    private func envelope(_ body: Any = [:], status: Int = 200) -> [String: Any] { ["message": ["header": ["status_code": status], "body": body]] }
    private func search(title: String = "Test Song", duration: Double = 237) -> [String: Any] {
        envelope(["track_list": [["track": ["track_id": 123, "track_name": title, "artist_name": "Test Artist", "album_name": "Test Album", "track_length": duration, "has_subtitles": 1, "restricted": 0, "track_share_url": "https://www.musixmatch.com/lyrics/Test-Artist/Test-Song"]]]])
    }
    private func subtitle(duration: Double = 237, restricted: Int = 0, regions: [String: [String]]? = nil, lrc: String = "[00:31.74]First line\n[02:00.50]Last line") -> [String: Any] {
        var result: [String: Any] = ["subtitle_id": 456, "subtitle_body": lrc, "subtitle_length": duration, "restricted": restricted, "lyrics_copyright": "Test copyright", "pixel_tracking_url": "https://tracking.musixmatch.com/t1.0/test"]
        if let regions { result["region_restriction"] = regions }
        return envelope(["subtitle": result])
    }
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MusixmatchURLProtocol.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { session.invalidateAndCancel() }
        return session
    }
    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<250 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Expected lyrics state was not reached")
    }
    func testActualSubtitleTimesAreRetainedAndLengthFilterIsSent() async throws {
        let search = search(), subtitle = subtitle()
        var paths: [String] = []
        MusixmatchURLProtocol.response = { request in
            paths.append(request.url!.path)
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "apikey" }?.value, "test-only-key")
            if request.url!.path.hasSuffix("track.subtitle.get") {
                XCTAssertEqual(query.first { $0.name == "f_subtitle_length_max_deviation" }?.value, "2")
                return (200, subtitle, 0)
            }
            return (200, search, 0)
        }
        let result = try await MusixmatchLyricsClient(session: session(), store: MusixmatchTestKeys(), country: "TR", requestSpacing: 0).find(track: track())
        XCTAssertEqual(LRCParser.parse(result!.lrc).map(\.time), [31.74, 120.5])
        XCTAssertEqual(result?.copyright, "Test copyright")
        XCTAssertEqual(paths, ["/ws/1.1/track.search", "/ws/1.1/track.subtitle.get"])
    }
    func testWrongSongAndDifferentDurationNeverTriggerSubtitleRequest() async throws {
        for search in [search(title: "Other Song"), search(duration: 253)] {
            var requests = 0
            MusixmatchURLProtocol.response = { _ in requests += 1; return (200, search, 0) }
            let result = try await MusixmatchLyricsClient(session: session(), store: MusixmatchTestKeys(), requestSpacing: 0).find(track: track())
            XCTAssertNil(result); XCTAssertEqual(requests, 1)
        }
    }
    func testRestrictedSubtitleAndBlockedCountryAreNotDisplayed() async throws {
        let search = search()
        for subtitle in [subtitle(restricted: 1), subtitle(regions: ["allowed": ["XW"], "blocked": ["TR"]]), subtitle(regions: ["allowed": ["IT"], "blocked": ["XW"]])] {
            MusixmatchURLProtocol.response = { request in (200, request.url!.path.hasSuffix("track.search") ? search : subtitle, 0) }
            let result = try await MusixmatchLyricsClient(session: session(), store: MusixmatchTestKeys(), country: "TR", requestSpacing: 0).find(track: track())
            XCTAssertNil(result)
        }
    }
    func testSubtitleDurationAndTimestampBoundsAreCheckedAgain() async throws {
        let search = search()
        for subtitle in [subtitle(duration: 253), subtitle(lrc: "[08:00]Wrong recording") ] {
            MusixmatchURLProtocol.response = { request in (200, request.url!.path.hasSuffix("track.search") ? search : subtitle, 0) }
            let result = try await MusixmatchLyricsClient(session: session(), store: MusixmatchTestKeys(), requestSpacing: 0).find(track: track())
            XCTAssertNil(result)
        }
    }
    func testMissingKeyMakesNoRequestsAndKeyStorageIsExplicit() async throws {
        var requests = 0
        MusixmatchURLProtocol.response = { _ in requests += 1; return (500, [:], 0) }
        let keys = MusixmatchTestKeys(nil), client = MusixmatchLyricsClient(session: session(), store: MusixmatchTestKeys(nil))
        let missing = try await client.find(track: track())
        XCTAssertNil(missing)
        XCTAssertEqual(requests, 0)
        let connected = MusixmatchLyricsClient(session: session(), store: keys)
        try connected.connect(key: "another-test-key")
        XCTAssertEqual(keys.value, "another-test-key"); XCTAssertTrue(connected.configured)
        try connected.disconnect(); XCTAssertNil(keys.value); XCTAssertFalse(connected.configured)
    }
    func testAuthenticationAndPlanErrorsAreExplainedWithoutRawRequestDetails() async throws {
        for (status, expected) in [(401, MusixmatchFailure.invalidKey), (403, .accessDenied), (402, .quota)] {
            let body = envelope([], status: status)
            MusixmatchURLProtocol.response = { _ in (200, body, 0) }
            do {
                _ = try await MusixmatchLyricsClient(session: session(), store: MusixmatchTestKeys(), requestSpacing: 0).find(track: track())
                XCTFail("Expected provider failure")
            } catch { XCTAssertEqual(error as? MusixmatchFailure, expected) }
        }
    }
    func testNotFoundIsEmptyAndQuotaPreventsImmediateRetry() async throws {
        let empty = envelope([], status: 404)
        MusixmatchURLProtocol.response = { _ in (200, empty, 0) }
        let client = MusixmatchLyricsClient(session: session(), store: MusixmatchTestKeys(), requestSpacing: 0)
        let missing = try await client.find(track: track())
        XCTAssertNil(missing)
        var requests = 0
        let quota = envelope([], status: 402)
        MusixmatchURLProtocol.response = { _ in requests += 1; return (200, quota, 0) }
        for _ in 0..<2 { do { _ = try await client.find(track: track()) } catch {} }
        XCTAssertEqual(requests, 1)
    }
    func testSpotifyIdentifierMustMatchExactlyAndCannotBeEmpty() {
        var song = track(); song.id = "spotify:track:1234567890123456789012"
        XCTAssertTrue(MusixmatchLyricsClient.matchesSpotifyID("1234567890123456789012", track: song))
        XCTAssertFalse(MusixmatchLyricsClient.matchesSpotifyID("1234567890123456789013", track: song))
        XCTAssertFalse(MusixmatchLyricsClient.matchesSpotifyID(nil, track: song))
        XCTAssertFalse(MusixmatchLyricsClient.matchesSpotifyID("", track: song))
        song.source = .music
        XCTAssertFalse(MusixmatchLyricsClient.matchesSpotifyID("1234567890123456789012", track: song))
    }
    func testUnsafeAttributionOrTrackingURLsAreRejected() {
        XCTAssertNil(MusixmatchLyricsClient.musixmatchURL("https://musixmatch.com.attacker.example/x"))
        XCTAssertNil(MusixmatchLyricsClient.musixmatchURL("file:///tmp/x"))
        XCTAssertEqual(MusixmatchLyricsClient.musixmatchURL("http://tracking.musixmatch.com/t1.0/test")?.scheme, "https")
    }
    func testConnectedSecondaryProvidesRealTimesWithoutDiskPersistence() async throws {
        let search = search(), subtitle = subtitle()
        var sourceRequests = 0
        MusixmatchURLProtocol.response = { request in
            if request.url!.host == "api.musixmatch.com" {
                sourceRequests += 1
                return (200, request.url!.path.hasSuffix("track.search") ? search : subtitle, 0)
            }
            return (404, [:], 0)
        }
        let suite = "TiniTests." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "onlineLyricsEnabled"); defaults.set(true, forKey: "estimatedLyricsFlowEnabled")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let session = session(), keys = MusixmatchTestKeys(nil)
        let client = MusixmatchLyricsClient(session: session, store: keys, country: "TR", requestSpacing: 0)
        let service = LyricsService(session: session, cacheRoot: root, defaults: defaults, musixmatch: client)
        addTeardownBlock { await MainActor.run { service.cancel() }; UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        service.prepare(for: track())
        service.connectMusixmatch(key: "test-only-key")
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(service.origin, "Musixmatch #456")
        XCTAssertEqual(service.lines.map(\.time), [31.74, 120.5])
        XCTAssertEqual(service.timingQuality, .lineOnly)
        XCTAssertTrue(service.wordLines.allSatisfy { $0.words.isEmpty })
        XCTAssertEqual(service.copyright, "Test copyright")
        XCTAssertFalse(defaults.bool(forKey: "estimatedLyricsFlowEnabled"))
        XCTAssertEqual(sourceRequests, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    func testOldSecondaryReplyCannotReplaceNewTrack() async throws {
        let oldSearch = search(title: "Old Song"), newSearch = search(title: "New Song"), subtitle = subtitle()
        MusixmatchURLProtocol.response = { request in
            let name = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q_track" }?.value
            return (200, request.url!.path.hasSuffix("track.search") ? (name == "Old Song" ? oldSearch : newSearch) : subtitle, name == "Old Song" ? 0.7 : 0)
        }
        let suite = "TiniTests." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "onlineLyricsEnabled")
        let session = session(), client = MusixmatchLyricsClient(session: session, store: MusixmatchTestKeys(), requestSpacing: 0)
        let service = LyricsService(session: session, cacheRoot: FileManager.default.temporaryDirectory.appendingPathComponent(suite), defaults: defaults, musixmatch: client)
        addTeardownBlock { await MainActor.run { service.cancel() }; UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        service.fetch(track: track("Old Song"))
        try await Task.sleep(nanoseconds: 20_000_000)
        service.fetch(track: track("New Song"))
        try await waitUntil { service.status == .ready }
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(service.trackID, "test:New Song")
        XCTAssertEqual(service.origin, "Musixmatch #456")
    }
}
