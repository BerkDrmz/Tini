import XCTest
import YankiCore
@testable import Yanki

private final class UnisonURLProtocol: URLProtocol {
    static var response: ((URLRequest) -> (Int, Any, TimeInterval))!
    private var pending: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (code, body, delay) = Self.response(request)
        let data = try! JSONSerialization.data(withJSONObject: body)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let response = HTTPURLResponse(url: self.request.url!, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json", "Retry-After": "30"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        pending = work; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    override func stopLoading() { pending?.cancel() }
}

@MainActor final class UnisonLyricsTests: XCTestCase {
    private func track(_ title: String = "Test Song", duration: Double = 180) -> Track {
        Track(id: "test:" + title, title: title, artist: "Test Artist", album: "Test Album", duration: duration, position: 0, playing: true, source: .spotify)
    }
    private func record(_ title: String = "Test Song", artist: String = "Test Artist", duration: Double = 180, text: String = "Source words", matchedBy: String = "song_artist") -> [String: Any] {
        let xml = "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body dur=\"\(duration)s\"><div><p begin=\"1.125s\" end=\"4s\"><span begin=\"1.125s\" end=\"4s\">\(text)</span></p><p begin=\"5.750s\" end=\"8s\">Last line</p></div></body></tt>"
        return ["success": true, "data": ["id": 7, "videoId": "abcdefghijk", "song": title, "artist": artist, "album": "Test Album", "format": "ttml", "syncType": "richsync", "lyrics": xml, "matchedBy": matchedBy, "submitter": ["keyId": String(repeating: "a", count: 64), "displayName": "Test Curator"]]]
    }
    private func setup(root: URL? = nil) -> (URLSession, URL) {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [UnisonURLProtocol.self]
        let session = URLSession(configuration: config), root = root ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { session.invalidateAndCancel(); try? FileManager.default.removeItem(at: root) }
        return (session, root)
    }
    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<250 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Expected lyrics state was not reached")
    }
    func testFreeRequestIncludesRecordingMetadataButNoCredentialsAndKeepsSourceTimes() async throws {
        let response = record()
        UnisonURLProtocol.response = { request in
            XCTAssertEqual(request.url!.host, "unison.betterlyrics.org")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-API-Key"))
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "song" }?.value, "Test Song")
            XCTAssertEqual(query.first { $0.name == "duration" }?.value, "180.000")
            return (200, response, 0)
        }
        let (session, root) = setup()
        let result = try await UnisonLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track())
        XCTAssertEqual(result?.parsed.lines.map(\.time), [1.125, 5.75])
        XCTAssertEqual(result?.credit.submitter, "Test Curator")
        XCTAssertEqual(result?.credit.sourceURL.absoluteString, "https://unison.betterlyrics.org/song/abcdefghijk")
        XCTAssertEqual(result?.parsed.timingQuality, .lineOnly)
        XCTAssertTrue(result!.parsed.wordLines.flatMap(\.words).allSatisfy { !$0.estimated })
    }
    func testWrongSongArtistDurationOrLinkedVideoCannotPassAsExactSync() async throws {
        for response in [record("Other Song"), record(artist: "Other Artist"), record(duration: 196), record(matchedBy: "linked_video")] {
            UnisonURLProtocol.response = { _ in (200, response, 0) }
            let (session, root) = setup()
            let result = try await UnisonLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track())
            XCTAssertNil(result)
        }
    }
    func testMissingTimesAreNotGeneratedAndPlaintextIsNotAccepted() async throws {
        for format in ["plain", "ttml"] {
            var body = record()["data"] as! [String: Any]
            body["format"] = format
            body["lyrics"] = format == "plain" ? "Words without times" : "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body dur=\"180s\"><p>Words without times</p></body></tt>"
            let response: [String: Any] = ["success": true, "data": body]
            UnisonURLProtocol.response = { _ in (200, response, 0) }
            let (session, root) = setup()
            let result = try await UnisonLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track())
            XCTAssertNil(result)
        }
    }
    func testWarmCacheWorksWithoutNetworkAndDurationIsNotRoundedTogether() async throws {
        let response = record()
        var requests = 0
        UnisonURLProtocol.response = { _ in requests += 1; return (200, response, 0) }
        let (session, root) = setup(), client = UnisonLyricsClient(session: session, cacheRoot: root, spacing: 0)
        _ = try await client.find(track: track())
        let warm = try await UnisonLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track())
        XCTAssertNotNil(warm); XCTAssertEqual(requests, 1)
        _ = try await client.find(track: track(duration: 180.1))
        XCTAssertEqual(requests, 2)
    }
    func testMissingRecordIsNotRepeatedUntilRefreshAndRateLimitIsRespected() async throws {
        var requests = 0
        UnisonURLProtocol.response = { _ in requests += 1; return (404, ["success": false], 0) }
        let (session, root) = setup(), client = UnisonLyricsClient(session: session, cacheRoot: root, spacing: 0)
        _ = try await client.find(track: track()); _ = try await client.find(track: track())
        XCTAssertEqual(requests, 1)
        _ = try await client.find(track: track(), refresh: true); XCTAssertEqual(requests, 2)
        UnisonURLProtocol.response = { _ in requests += 1; return (429, ["success": false], 0) }
        for title in ["Other", "Third"] {
            do { _ = try await client.find(track: track(title)); XCTFail("Expected rate limit") }
            catch UnisonLookupFailure.rateLimited {}
        }
        XCTAssertEqual(requests, 3)
    }
    func testDefaultApplicationUsesFreeSourceWithoutPaidClient() {
        let model = AppModel(startPolling: false)
        XCTAssertNotNil(model.lyricsService.unison)
        XCTAssertNotNil(model.lyricsService.lrcmux)
        XCTAssertNil(model.lyricsService.musixmatch)
    }
    func testUnsyncedPrimaryRecordCanUpgradeFromFreeSource() async throws {
        let response = record()
        UnisonURLProtocol.response = { request in
            if request.url!.host == "unison.betterlyrics.org" { return (200, response, 0) }
            if request.url!.path == "/api/search" {
                return (200, [["id": 1, "trackName": "Test Song", "artistName": "Test Artist", "albumName": "Test Album", "duration": 200, "instrumental": false, "plainLyrics": "Untimed words"]], 0)
            }
            return (404, [:], 0)
        }
        let (session, root) = setup(), suite = "TiniTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!; defaults.set(true, forKey: "onlineLyricsEnabled")
        let client = UnisonLyricsClient(session: session, cacheRoot: root.appendingPathComponent("unison"), spacing: 0)
        let service = LyricsService(session: session, cacheRoot: root.appendingPathComponent("lrclib"), defaults: defaults, unison: client)
        addTeardownBlock { await MainActor.run { service.cancel() }; UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let model = AppModel(lyricsService: service, pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        model.sceneMode = .lyrics; model.setTrack(track())
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(service.origin, "Unison #7")
        XCTAssertEqual(model.lyrics.map(\.time), [1.125, 5.75])
        XCTAssertEqual(model.sceneMode, .lyrics)
        XCTAssertEqual(service.unisonCredit?.submitter, "Test Curator")
        XCTAssertTrue(model.plainLyrics.isEmpty)
    }
    func testPrimaryRateLimitDoesNotBlockIndependentFreeSource() async throws {
        let response = record()
        UnisonURLProtocol.response = { request in (request.url!.host == "unison.betterlyrics.org" ? 200 : 429, request.url!.host == "unison.betterlyrics.org" ? response : [:], 0) }
        let (session, root) = setup(), suite = "TiniTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!; defaults.set(true, forKey: "onlineLyricsEnabled")
        let service = LyricsService(session: session, cacheRoot: root, defaults: defaults, unison: UnisonLyricsClient(session: session, cacheRoot: root.appendingPathComponent("unison"), spacing: 0))
        addTeardownBlock { await MainActor.run { service.cancel() }; UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        service.fetch(track: track())
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(service.origin, "Unison #7")
        XCTAssertNil(service.error)
    }
    func testLateFreeSourceReplyCannotReplaceNewTrack() async throws {
        let old = record("Old Song", text: "Old source"), new = record("New Song", text: "New source")
        UnisonURLProtocol.response = { request in
            guard request.url!.host == "unison.betterlyrics.org" else { return (404, [:], 0) }
            let title = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "song" }?.value
            return (200, title == "Old Song" ? old : new, title == "Old Song" ? 0.8 : 0)
        }
        let (session, root) = setup(), suite = "TiniTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!; defaults.set(true, forKey: "onlineLyricsEnabled")
        let service = LyricsService(session: session, cacheRoot: root, defaults: defaults, unison: UnisonLyricsClient(session: session, cacheRoot: root.appendingPathComponent("unison"), spacing: 0))
        addTeardownBlock { await MainActor.run { service.cancel() }; UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        service.fetch(track: track("Old Song"))
        try await Task.sleep(nanoseconds: 500_000_000)
        service.fetch(track: track("New Song"))
        try await waitUntil { service.status == .ready }
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(service.trackID, "test:New Song")
        XCTAssertEqual(service.lines.first?.text, "New source")
    }
}
