import XCTest
import YankiCore
@testable import Yanki

private final class ProfileURLProtocol: URLProtocol {
    static var response: ((URLRequest) -> (Int, Data, Double))!
    private var work: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (code, data, delay) = Self.response(request)
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let response = HTTPURLResponse(url: self.request.url!, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "text/javascript"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        work = item; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
    override func stopLoading() { work?.cancel() }
}

@MainActor final class PulseProfileTests: XCTestCase {
    private func track(_ name: String = "Song") -> Track {
        Track(id: "test:" + name, title: name, artist: "Artist", album: "Album", duration: 200, position: 10, playing: false, source: .spotify)
    }
    private func json(_ songs: [[String: Any]]) -> Data { try! JSONSerialization.data(withJSONObject: ["results": songs]) }
    private func song(_ name: String = "Song", artist: String = "Artist", genre: String = "Hip-Hop/Rap") -> [String: Any] {
        ["kind": "song", "trackName": name, "artistName": artist, "collectionName": "Album", "primaryGenreName": genre, "trackTimeMillis": 200_000]
    }
    private func service(cacheURL: URL? = nil) -> PulseProfileService {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ProfileURLProtocol.self]
        let session = URLSession(configuration: config)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TiniProfileTests-" + UUID().uuidString)
        addTeardownBlock { session.invalidateAndCancel(); try? FileManager.default.removeItem(at: root) }
        return PulseProfileService(session: session, cacheURL: cacheURL ?? root.appendingPathComponent("cache.json"), minimumInterval: 0)
    }
    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<250 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Profile lookup did not finish")
    }
    func testExactSongAutomaticallySelectsGenreAndRejectsCoverArtist() async throws {
        let data = json([song(artist: "Cover Artist", genre: "Rock"), song()])
        ProfileURLProtocol.response = { _ in (200, data, 0) }
        let profiles = service(); profiles.prepare(for: track())
        try await waitUntil { profiles.profile == .rap }
        XCTAssertEqual(profiles.trackID, "test:Song")
    }
    func testGenericSoundtrackCanUseSameArtistGenre() async throws {
        let data = json([song(genre: "Soundtrack"), song("Song (Instrumental)"), song(artist: "Cover Artist", genre: "Pop")])
        ProfileURLProtocol.response = { _ in (200, data, 0) }
        let profiles = service(); profiles.prepare(for: track())
        try await waitUntil { profiles.profile == .rap }
    }
    func testWrongSongAndMalformedResponseKeepNeutralProfile() async throws {
        var requests = 0
        let wrong = json([song("Another Song", genre: "Rock")])
        ProfileURLProtocol.response = { _ in requests += 1; return (200, wrong, 0) }
        let profiles = service(); profiles.prepare(for: track())
        try await waitUntil { requests == 1 }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(profiles.profile, .balanced)
        ProfileURLProtocol.response = { _ in requests += 1; return (200, Data("broken".utf8), 0) }
        profiles.prepare(for: track("Next Song"))
        try await waitUntil { requests == 2 }
        XCTAssertEqual(profiles.profile, .balanced)
    }
    func testTrackChangeCancelsPreviousProfileAndDisconnectClearsIt() async throws {
        let old = json([song("Old", genre: "Rock")]), new = json([song("New", genre: "Electronic")])
        ProfileURLProtocol.response = { request in
            let term = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "term" }?.value ?? ""
            return term.contains("Old") ? (200, old, 0.8) : (200, new, 0)
        }
        let profiles = service(); profiles.prepare(for: track("Old"))
        try await Task.sleep(nanoseconds: 400_000_000)
        profiles.prepare(for: track("New"))
        XCTAssertEqual(profiles.profile, .balanced)
        try await waitUntil { profiles.profile == .electronic }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(profiles.profile, .electronic)
        profiles.prepare(for: nil)
        XCTAssertEqual(profiles.profile, .balanced); XCTAssertNil(profiles.trackID)
    }
    func testCachedCategorySurvivesRestartWithoutAnotherRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var requests = 0; let data = json([song(genre: "Turkish Pop")])
        ProfileURLProtocol.response = { _ in requests += 1; return (200, data, 0) }
        let url = root.appendingPathComponent("cache.json")
        let first = service(cacheURL: url); first.prepare(for: track())
        try await waitUntil { first.profile == .pop }
        let second = service(cacheURL: url); second.prepare(for: track())
        XCTAssertEqual(second.profile, .pop); XCTAssertEqual(requests, 1)
    }
    func testModelAutomaticallyLoadsProfileAndCancelsWhenDisabled() async throws {
        let data = json([song(genre: "Rock")])
        ProfileURLProtocol.response = { _ in (200, data, 0) }
        let profiles = service()
        let suite = "ProfileModelTest-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: "onlineLyricsEnabled")
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lyricsService: LyricsService(defaults: defaults), pulseProfiles: profiles, startPolling: false)
        let oldEnabled = model.glowEnabled, oldMotion = model.glowMotion
        defer { model.glowEnabled = oldEnabled; model.glowMotion = oldMotion }
        model.glowMotion = .pulse; model.glowEnabled = true
        model.setTrack(track())
        try await waitUntil { profiles.profile == .rock }
        model.glowEnabled = false
        XCTAssertNil(profiles.trackID)
        XCTAssertFalse(model.audio.running)
    }
}
