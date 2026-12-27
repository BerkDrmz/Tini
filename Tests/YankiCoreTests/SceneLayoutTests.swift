import XCTest
@testable import YankiCore

final class SceneLayoutTests: XCTestCase {
    private let reference = CGSize(width: 1710, height: 1107)

    func testPlainLyricsCanReceivePointerEventsOnlyInsideTheirColumn() {
        for screen in [reference, CGSize(width: 1280, height: 800), CGSize(width: 1920, height: 1080)] {
            let layout = LockSceneLayout(screen: screen, mode: .lyrics)
            let point = CGPoint(x: layout.lyrics.midX, y: layout.lyrics.midY)
            XCTAssertFalse(layout.isInteractive(point))
            XCTAssertTrue(layout.isInteractive(point, lyricsInteractive: true))
            XCTAssertFalse(layout.isInteractive(CGPoint(x: screen.width * 0.9, y: point.y), lyricsInteractive: true))
            XCTAssertFalse(layout.isInteractive(CGPoint(x: point.x, y: screen.height * 0.9), lyricsInteractive: true))
            for mode in [SceneMode.record, .cover] {
                XCTAssertFalse(LockSceneLayout(screen: screen, mode: mode).isInteractive(point, lyricsInteractive: true))
            }
        }
    }

    func testRecordModeMatchesMeasuredReferenceFrames() {
        let layout = LockSceneLayout(screen: reference, mode: .record)
        // Referans uygulamanın erişilebilirlik çerçeveleri: plak (768, 470, 174), küçük kapak (708, 691, 54).
        XCTAssertEqual(layout.vinyl.minX, 768, accuracy: 0.5); XCTAssertEqual(layout.vinyl.minY, 470, accuracy: 0.5)
        XCTAssertEqual(layout.vinyl.width, 174, accuracy: 0.5)
        XCTAssertEqual(layout.cover.minX, 708, accuracy: 1); XCTAssertEqual(layout.cover.minY, 691, accuracy: 1)
        XCTAssertEqual(layout.cover.width, 54, accuracy: 0.5)
        XCTAssertEqual(layout.card.midX, 855, accuracy: 0.5)
        XCTAssertEqual(layout.card.maxX - 15, 1001, accuracy: 1.5)   // kalan süre etiketinin sağ kenarı
    }

    func testModesCycleInReferenceOrder() {
        XCTAssertEqual(SceneMode.record.next(lyricsAvailable: true), .cover)
        XCTAssertEqual(SceneMode.cover.next(lyricsAvailable: true), .lyrics)
        XCTAssertEqual(SceneMode.lyrics.next(lyricsAvailable: true), .record)
        XCTAssertEqual(SceneMode.cover.next(lyricsAvailable: false), .record)
    }

    func testEveryModeStaysClearOfClockAndPasswordAreasOnCommonScreens() {
        let screens = [reference, CGSize(width: 1470, height: 956), CGSize(width: 1512, height: 982), CGSize(width: 1728, height: 1117),
                       CGSize(width: 1280, height: 800), CGSize(width: 1920, height: 1080), CGSize(width: 2560, height: 1440), CGSize(width: 3008, height: 1692)]
        for screen in screens { for mode in SceneMode.allCases { for record in [true, false] {
            let layout = LockSceneLayout(screen: screen, mode: mode, showsRecord: record)
            XCTAssertTrue(layout.staysClearOfSystemUI, "\(screen) \(mode) record=\(record)")
            for rect in [layout.card, layout.cover] {
                XCTAssertGreaterThanOrEqual(rect.minX, 0); XCTAssertLessThanOrEqual(rect.maxX, screen.width)
            }
        } } }
    }

    func testOnlyVisibleShapesCaptureTheMouse() {
        let layout = LockSceneLayout(screen: reference, mode: .record)
        XCTAssertTrue(layout.isInteractive(CGPoint(x: layout.vinyl.midX, y: layout.vinyl.midY)))
        XCTAssertFalse(layout.isInteractive(CGPoint(x: layout.vinyl.minX + 3, y: layout.vinyl.minY + 3)), "plağın köşesi saydam ve tıklanamaz olmalı")
        XCTAssertTrue(layout.isInteractive(CGPoint(x: layout.card.midX, y: layout.card.midY)))
        XCTAssertFalse(layout.isInteractive(CGPoint(x: 200, y: 600)))
        XCTAssertFalse(layout.isInteractive(CGPoint(x: 855, y: 130)), "saat bölgesi")
        XCTAssertFalse(layout.isInteractive(CGPoint(x: 855, y: 1000)), "parola bölgesi")
        let noRecord = LockSceneLayout(screen: reference, mode: .record, showsRecord: false)
        XCTAssertFalse(noRecord.isInteractive(CGPoint(x: noRecord.vinyl.midX, y: noRecord.vinyl.midY - 60)))
    }

    func testCoverGrowsAndRecordShrinksIntoTheCard() {
        let record = LockSceneLayout(screen: reference, mode: .record), cover = LockSceneLayout(screen: reference, mode: .cover)
        XCTAssertGreaterThan(cover.cover.width, record.cover.width * 5)
        XCTAssertLessThan(cover.vinyl.width, record.vinyl.width / 3)
        XCTAssertTrue(cover.card.contains(CGPoint(x: cover.vinyl.midX, y: cover.vinyl.midY)))
        XCTAssertTrue(record.card.contains(CGPoint(x: record.cover.midX, y: record.cover.midY)))
        let lyrics = LockSceneLayout(screen: reference, mode: .lyrics)
        XCTAssertLessThan(lyrics.cover.maxX, lyrics.lyrics.minX, "kapak solda, sözler sağda")
        XCTAssertLessThanOrEqual(lyrics.lyrics.maxX, reference.width)
    }

    func testDesktopScenesAreCentredLikeTheReference() {
        let layout = DesktopSceneLayout(screen: reference)
        XCTAssertEqual(layout.deck.width, 694, accuracy: 2); XCTAssertEqual(layout.deck.minY, 294, accuracy: 2)
        XCTAssertEqual((layout.tiltedSleeve.minX + layout.deck.maxX) / 2, reference.width / 2, accuracy: 2)
        XCTAssertEqual(layout.jacket.minX, 461, accuracy: 4); XCTAssertEqual(layout.jacket.width, 498, accuracy: 2)
        XCTAssertEqual(layout.jacketVinyl(out: true).maxX, 1245, accuracy: 6)
        XCTAssertEqual(layout.auraCover.minX, 647, accuracy: 2); XCTAssertEqual(layout.auraCover.minY, 271, accuracy: 1)
    }

    func testTonearmFollowsProgressAndRestsWhenPaused() {
        XCTAssertEqual(DesktopSceneLayout.tonearmAngle(progress: 0, playing: true), 30.2, accuracy: 0.01)
        XCTAssertEqual(DesktopSceneLayout.tonearmAngle(progress: 0.404, playing: true), 38.3, accuracy: 0.1)   // referansta 2:05 / 5:09
        XCTAssertEqual(DesktopSceneLayout.tonearmAngle(progress: 3, playing: true), 50.2, accuracy: 0.01)
        XCTAssertEqual(DesktopSceneLayout.tonearmAngle(progress: 0.5, playing: false), 12)
    }
    func testReferenceLyricsCompositionLeavesClockAndPasswordClear() {
        for screen in [reference, CGSize(width: 1280, height: 800), CGSize(width: 1920, height: 1080), CGSize(width: 2560, height: 1440)] {
            let layout = LockSceneLayout(screen: screen, mode: .lyrics)
            XCTAssertTrue(layout.staysClearOfSystemUI)
            XCTAssertEqual(layout.cover.minY, layout.lyrics.minY, accuracy: 0.001)
            XCTAssertGreaterThan(layout.lyrics.minY, layout.reservedTop)
            XCTAssertLessThanOrEqual(layout.lyrics.maxY, layout.reservedBottom)
            XCTAssertLessThan(layout.cover.maxX, layout.lyrics.minX)
            XCTAssertEqual(layout.card.midX, layout.cover.midX, accuracy: 0.001)
            XCTAssertLessThan(layout.cover.maxY, layout.card.minY)
        }
    }
}
