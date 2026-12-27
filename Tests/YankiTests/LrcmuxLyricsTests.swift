import XCTest
import YankiCore
@testable import Yanki

private final class LrcmuxURLProtocol: URLProtocol {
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

@MainActor final class LrcmuxLyricsTests: XCTestCase {
    private func track(_ title: String = "Test Song", duration: Double = 252.52) -> Track {
        Track(id: "test:" + title, title: title, artist: "Test Artist", album: "Test Album", duration: duration, position: 0, playing: true, source: .spotify)
    }
    private func record(_ title: String = "Test Song", artist: String = "Test Artist", album: String = "Test Album", duration: Double = 252, source: String = "deezer", level: String = "line", lines: [[String: Any]]? = nil) -> [String: Any] {
        ["track": ["title": title, "artist": artist, "album": album, "duration": duration],
         "meta": ["level": level, "source": ["id": source, "name": "Untrusted label"]],
         "lines": lines ?? [["text": "First source line", "start": 31630, "end": 36630], ["text": "Last source line", "start": 202780, "end": 204280]]]
    }
    private func setup() -> (URLSession, URL) {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [LrcmuxURLProtocol.self]
        let session = URLSession(configuration: config), root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
    private func service(session: URLSession, root: URL) -> LyricsService {
        let suite = "TiniTests." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "onlineLyricsEnabled")
        let service = LyricsService(session: session, cacheRoot: root.appendingPathComponent("lrclib"), defaults: defaults,
                                    lrcmux: LrcmuxLyricsClient(session: session, cacheRoot: root.appendingPathComponent("lrcmux"), spacing: 0))
        addTeardownBlock { await MainActor.run { service.cancel() }; UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return service
    }
    func testAnonymousRequestAndOriginalLineTimesIncludingSourceEndsArePreserved() async throws {
        let body = record()
        LrcmuxURLProtocol.response = { request in
            XCTAssertEqual(request.url!.host, "api.lrcmux.dev")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-API-Key"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(query["title"], "Test Song"); XCTAssertEqual(query["duration"], "253")
            XCTAssertEqual(query["sources"], "deezer,ytmusic"); XCTAssertEqual(query["strict"], "true")
            XCTAssertEqual(query["level"], "line")
            return (200, body, 0)
        }
        let (session, root) = setup()
        let result = try await LrcmuxLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track())
        XCTAssertEqual(result?.parsed.lines.map(\.time), [31.63, 202.78])
        XCTAssertEqual(result?.parsed.wordLines.map(\.end), [36.63, 204.28])
        XCTAssertEqual(result?.sourceName, "Deezer")
        XCTAssertEqual(result?.sourceURL.absoluteString, "https://www.deezer.com/")
        XCTAssertEqual(result?.parsed.timingQuality, .lineOnly)
        XCTAssertTrue(result!.parsed.wordLines.allSatisfy { $0.words.isEmpty })
    }
    func testAlbumRecordingCannotBeUsedForShortMixedPlaybackEvenIfQueryReturnsSuccess() async throws {
        let body = record()
        LrcmuxURLProtocol.response = { _ in (200, body, 0) }
        let (session, root) = setup()
        let result = try await LrcmuxLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track(duration: 236.59))
        XCTAssertNil(result)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    func testWrongTitleArtistAlbumUnverifiedSourceAndUntimedRecordsAreRejected() async throws {
        for body in [record("Other Song"), record(artist: "Other Artist"), record(album: "Live Album"), record(source: "kugou"), record(level: "none"), record(duration: 265)] {
            LrcmuxURLProtocol.response = { _ in (200, body, 0) }
            let (session, root) = setup()
            let result = try await LrcmuxLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track())
            XCTAssertNil(result)
        }
    }
    func testMissingUnorderedNegativeAndOutOfRangeTimesAreNotRepairedOrGenerated() async throws {
        let invalid: [[[String: Any]]] = [
            [["text": "No start", "end": 2000]], [["text": "No end", "start": 1000]],
            [["text": "Negative", "start": -1000, "end": 2000]],
            [["text": "Backwards", "start": 3000, "end": 2000]],
            [["text": "Beyond recording", "start": 255000, "end": 256000]],
            [["text": "First", "start": 5000, "end": 6000], ["text": "Unordered", "start": 1000, "end": 2000]]
        ]
        for lines in invalid {
            let body = record(lines: lines)
            LrcmuxURLProtocol.response = { _ in (200, body, 0) }
            let (session, root) = setup()
            let result = try await LrcmuxLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track())
            XCTAssertNil(result)
        }
    }
    func testWarmDiskCacheSkipsNetworkAndKeepsDifferentPlaybackDurationsSeparate() async throws {
        let body = record(); var requests = 0
        LrcmuxURLProtocol.response = { _ in requests += 1; return (200, body, 0) }
        let (session, root) = setup()
        _ = try await LrcmuxLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track())
        let cached = try await LrcmuxLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track())
        XCTAssertNotNil(cached); XCTAssertEqual(requests, 1)
        let mixed = try await LrcmuxLyricsClient(session: session, cacheRoot: root, spacing: 0).find(track: track(duration: 236.59))
        XCTAssertNil(mixed); XCTAssertEqual(requests, 2)
    }
    func testMissCacheRefreshAndProviderRateLimitAreRespected() async throws {
        var requests = 0
        LrcmuxURLProtocol.response = { _ in requests += 1; return (404, [:], 0) }
        let (session, root) = setup(), client = LrcmuxLyricsClient(session: session, cacheRoot: root, spacing: 0)
        _ = try await client.find(track: track()); _ = try await client.find(track: track())
        XCTAssertEqual(requests, 1)
        _ = try await client.find(track: track(), refresh: true); XCTAssertEqual(requests, 2)
        LrcmuxURLProtocol.response = { _ in requests += 1; return (429, [:], 0) }
        for title in ["Other", "Third"] {
            do { _ = try await client.find(track: track(title)); XCTFail("Expected rate limit") }
            catch LrcmuxLookupFailure.rateLimited {}
        }
        XCTAssertEqual(requests, 3)
    }
    func testCancellationDoesNotPersistAnOldReply() async throws {
        let body = record()
        LrcmuxURLProtocol.response = { _ in (200, body, 0.4) }
        let (session, root) = setup(), client = LrcmuxLyricsClient(session: session, cacheRoot: root, spacing: 0)
        let task = Task { try await client.find(track: track()) }
        try await Task.sleep(nanoseconds: 50_000_000); task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    func testPrimaryPlaintextCanUpgradeAndSourceCreditClearsOnTrackChange() async throws {
        let body = record()
        LrcmuxURLProtocol.response = { request in
            if request.url!.host == "api.lrcmux.dev" { return (200, body, 0) }
            if request.url!.path == "/api/search" {
                return (200, [["id": 1, "trackName": "Test Song", "artistName": "Test Artist", "albumName": "Test Album", "duration": 270, "instrumental": false, "plainLyrics": "Untimed text"]], 0)
            }
            return (404, [:], 0)
        }
        let (session, root) = setup(), service = service(session: session, root: root)
        service.fetch(track: track())
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(service.origin, "LRCMux · Deezer")
        XCTAssertEqual(service.lines.map(\.time), [31.63, 202.78])
        XCTAssertEqual(service.lrcmuxSourceName, "Deezer"); XCTAssertTrue(service.plainLyrics.isEmpty)
        service.prepare(for: track("Next"))
        XCTAssertNil(service.lrcmuxSourceName); XCTAssertNil(service.originURL)
        XCTAssertTrue(service.lines.isEmpty)
    }
    func testPrimaryRateLimitDoesNotBlockLrcmux() async throws {
        let body = record()
        LrcmuxURLProtocol.response = { request in
            request.url!.host == "api.lrcmux.dev" ? (200, body, 0) : (429, [:], 0)
        }
        let (session, root) = setup(), service = service(session: session, root: root)
        service.fetch(track: track())
        try await waitUntil { service.status == .ready }
        XCTAssertEqual(service.lrcmuxSourceName, "Deezer"); XCTAssertNil(service.error)
    }
    func testCancelledOldTrackReplyCannotReplaceNewTrackLyrics() async throws {
        let old = record("Old"), new = record("New")
        LrcmuxURLProtocol.response = { request in
            guard request.url!.host == "api.lrcmux.dev" else { return (404, [:], 0) }
            let title = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "title" }?.value
            return (200, title == "Old" ? old : new, title == "Old" ? 0.8 : 0)
        }
        let (session, root) = setup(), service = service(session: session, root: root)
        service.fetch(track: track("Old"))
        try await Task.sleep(nanoseconds: 300_000_000)
        service.fetch(track: track("New"))
        try await waitUntil { service.status == .ready }
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(service.trackID, "test:New"); XCTAssertEqual(service.lrcmuxSourceName, "Deezer")
    }
}
