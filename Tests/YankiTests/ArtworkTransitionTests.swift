import AppKit
import XCTest
import YankiCore
@testable import Yanki

private final class ArtworkTransitionURLProtocol: URLProtocol {
    static var response: (Int, Data) = (200, Data())
    private var pending: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, data) = Self.response
        let work = DispatchWorkItem { [weak self] in
            guard let self, let url = self.request.url else { return }
            self.client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        pending = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
    override func stopLoading() { pending?.cancel() }
}

@MainActor final class ArtworkTransitionTests: XCTestCase {
    private func image(_ color: NSColor) -> NSImage {
        let context = CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 24 * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(color.usingColorSpace(.sRGB)!.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: 24, height: 24))
    }
    private func track(_ id: String, artwork: Bool = false) -> Track {
        Track(id: id, title: id, artist: "Fixture", album: "Fixture", duration: 240, position: 1, playing: true, source: .spotify,
              artworkURL: artwork ? "https://tini-artwork.invalid/\(UUID().uuidString).png" : "")
    }
    private func setup() -> AppModel {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ArtworkTransitionURLProtocol.self]
        let session = URLSession(configuration: config)
        let suite = "TiniArtworkTests." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        let service = LyricsService(defaults: defaults)
        let model = AppModel(lyricsService: service, pulseProfiles: PulseProfileService(lookupEnabled: false), artworkSession: session, startPolling: false)
        addTeardownBlock { session.invalidateAndCancel(); await MainActor.run { service.cancel() }; defaults.removePersistentDomain(forName: suite) }
        return model
    }
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Artwork state was not reached")
    }
    func testRevisitingTwoCoversReusesBlurAndPublishesCorrectPalette() async throws {
        let model = setup()
        let red = image(.red), blue = image(.blue)
        model.loadFixture(track: track("first"), artwork: red, lyrics: [])
        try await waitUntil { model.backdrop != nil }
        let background = model.backdrop, colors = model.palette, redKey = model.artworkKey
        model.loadFixture(track: track("other"), artwork: blue, lyrics: [])
        try await waitUntil { model.ambientArtwork === blue }
        XCTAssertNotEqual(colors, model.palette)
        XCTAssertNotEqual(redKey, model.artworkKey)
        model.loadFixture(track: track("same-album"), artwork: red, lyrics: [])
        XCTAssertTrue(model.backdrop === background)
        XCTAssertEqual(redKey, model.artworkKey)
        XCTAssertTrue(model.ambientArtwork === red)
        XCTAssertEqual(model.palette, colors)
        XCTAssertEqual(model.track?.id, "same-album")
    }
    func testOldAmbientRemainsUntilNewArtworkIsReadyButOldCoverAndLyricsAreCleared() async throws {
        let model = setup(), old = image(.red), new = image(.blue)
        ArtworkTransitionURLProtocol.response = (200, new.tiffRepresentation!)
        model.loadFixture(track: track("old"), artwork: old, lyrics: [TimedLyric(time: 0, text: "Old")])
        try await waitUntil { model.backdrop != nil && !model.palette.isEmpty }
        let ambient = model.backdrop, palette = model.palette
        XCTAssertTrue(model.ambientArtwork === old)
        model.setTrack(track("new", artwork: true))
        XCTAssertTrue(model.backdrop === ambient); XCTAssertEqual(model.palette, palette)
        XCTAssertTrue(model.ambientArtwork === old)
        XCTAssertNil(model.artwork); XCTAssertTrue(model.lyrics.isEmpty)
        try await waitUntil { model.backdrop != nil && model.backdrop !== ambient }
        XCTAssertNotNil(model.artwork); XCTAssertNotEqual(model.palette, palette)
        XCTAssertTrue(model.ambientArtwork === model.artwork)
    }
    func testFailedArtworkUsesColoredFallbackAndDisconnectClearsPreviousAlbum() async throws {
        let model = setup()
        ArtworkTransitionURLProtocol.response = (404, Data())
        model.loadFixture(track: track("old"), artwork: image(.red), lyrics: [])
        try await waitUntil { model.backdrop != nil }
        model.setTrack(track("unavailable", artwork: true))
        XCTAssertNotNil(model.backdrop)
        try await waitUntil { model.artworkMissing }
        XCTAssertNil(model.backdrop); XCTAssertNil(model.ambientArtwork); XCTAssertTrue(model.palette.isEmpty)
        XCTAssertNotEqual(model.albumColor, .black)
        model.setTrack(nil)
        XCTAssertNil(model.artwork); XCTAssertNil(model.backdrop); XCTAssertNil(model.ambientArtwork); XCTAssertTrue(model.palette.isEmpty)
    }
    func testRapidChangesCannotRestoreCancelledArtwork() async throws {
        let model = setup()
        ArtworkTransitionURLProtocol.response = (200, image(.blue).tiffRepresentation!)
        model.setTrack(track("pending", artwork: true))
        model.setTrack(track("final"))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(model.track?.id, "final")
        XCTAssertNil(model.artwork); XCTAssertNil(model.backdrop); XCTAssertNil(model.ambientArtwork); XCTAssertTrue(model.palette.isEmpty)
    }
    func testCoverURLArrivingAfterTrackMetadataStillLoadsWithoutClearingLyrics() async throws {
        let model = setup()
        ArtworkTransitionURLProtocol.response = (200, image(.blue).tiffRepresentation!)
        var song = track("late-cover")
        model.setTrack(song)
        model.lyrics = [TimedLyric(time: 0, text: "Current")]
        song.artworkURL = track("url", artwork: true).artworkURL
        model.setTrack(song)
        try await waitUntil { model.backdrop != nil }
        XCTAssertNotNil(model.artwork)
        XCTAssertEqual(model.lyrics, [TimedLyric(time: 0, text: "Current")])
    }
    func testTemporaryEmptyPlayerResponseDoesNotClearSceneAndLongStopDoes() {
        let model = setup(), start = Date(timeIntervalSince1970: 1000)
        model.applyPlayerSnapshot(track("first"), at: start)
        model.applyPlayerSnapshot(nil, at: start.addingTimeInterval(1))
        XCTAssertEqual(model.track?.id, "first")
        model.applyPlayerSnapshot(track("second"), at: start.addingTimeInterval(1.5))
        XCTAssertEqual(model.track?.id, "second")
        model.applyPlayerSnapshot(nil, at: start.addingTimeInterval(2))
        model.applyPlayerSnapshot(nil, at: start.addingTimeInterval(4))
        XCTAssertNil(model.track)
        model.applyPlayerSnapshot(track("third"), at: start.addingTimeInterval(5))
        model.setTrack(nil)
        XCTAssertNil(model.track)
    }
}
