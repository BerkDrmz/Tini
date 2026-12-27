import XCTest
import Combine
import YankiCore
@testable import Yanki

/// Çalarken düzenli okumalar yalnızca konumu ilerletir; bunlar bütün arayüzü yeniden hesaplatmamalı.
@MainActor final class PlaybackPublishTests: XCTestCase {
    private func song(_ position: Double, playing: Bool = true) -> Track {
        Track(id: "spotify:track:1", title: "Şarkı", artist: "Sanatçı", album: "Albüm", duration: 200, position: position, playing: playing, source: .spotify)
    }

    func testPositionOnlyReadsRefreshPositionWithoutPublishing() {
        let model = AppModel(startPolling: false)
        let start = Date()
        model.applyPlayerSnapshot(song(10), at: start)
        var changes = 0
        let watch = model.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }

        // 3 sn sonra çalıcı 13,1 diyor (beklenen 13): yayın yok, konum yeni okumadan sayılır.
        model.applyPlayerSnapshot(song(13.1), at: start.addingTimeInterval(3))
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(model.position(at: start.addingTimeInterval(4)), 14.1, accuracy: 1e-6)

        // Uzun süre yalnızca konum okumaları: 6 sn'lik ileri sayma sınırına takılmaz.
        for i in 2...10 { model.applyPlayerSnapshot(song(10 + Double(i) * 3), at: start.addingTimeInterval(Double(i) * 3)) }
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(model.position(at: start.addingTimeInterval(32)), 42, accuracy: 1e-6)
    }

    func testSeekPauseAndOtherChangesStillPublish() {
        let model = AppModel(startPolling: false)
        let start = Date()
        model.applyPlayerSnapshot(song(10), at: start)
        var changes = 0
        let watch = model.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }

        // Atlama: beklenen 13 yerine 60.
        model.applyPlayerSnapshot(song(60), at: start.addingTimeInterval(3))
        XCTAssertGreaterThan(changes, 0)
        XCTAssertEqual(model.track?.position, 60)
        XCTAssertEqual(model.position(at: start.addingTimeInterval(4)), 61, accuracy: 1e-6)

        // Duraklatma yayınlanır ve konum donar.
        changes = 0
        model.applyPlayerSnapshot(song(63, playing: false), at: start.addingTimeInterval(6))
        XCTAssertGreaterThan(changes, 0)
        XCTAssertEqual(model.position(at: start.addingTimeInterval(20)), 63, accuracy: 1e-6)

        // Konum dışındaki değişiklik (ör. süre) yayınlanır.
        changes = 0
        model.applyPlayerSnapshot(song(63, playing: true), at: start.addingTimeInterval(7))
        var longer = song(66); longer.duration = 210
        model.applyPlayerSnapshot(longer, at: start.addingTimeInterval(10))
        XCTAssertGreaterThan(changes, 0)
        XCTAssertEqual(model.track?.duration, 210)
    }

    func testSeekingBackToLastPublishedPositionResetsSilentClock() {
        let model = AppModel(startPolling: false)
        let start = Date()
        model.applyPlayerSnapshot(song(10), at: start)
        model.applyPlayerSnapshot(song(13), at: start.addingTimeInterval(3))
        model.applyPlayerSnapshot(song(16), at: start.addingTimeInterval(6))
        model.applyPlayerSnapshot(song(10), at: start.addingTimeInterval(7))
        XCTAssertEqual(model.lyricPosition(at: start.addingTimeInterval(7.5)), 10.5, accuracy: 0.001)
        model.applyPlayerSnapshot(song(115), at: start.addingTimeInterval(8))
        XCTAssertEqual(model.lyricPosition(at: start.addingTimeInterval(8.5)), 115.5, accuracy: 0.001)
    }
}
