import XCTest
@testable import YankiCore

final class RecordPresentationTests: XCTestCase {
    func testEveryStyleAndSizeFitsAboveTransportAndInsidePlayerBand() {
        let screens = [CGSize(width: 1024, height: 768), CGSize(width: 1280, height: 800), CGSize(width: 1710, height: 1107),
                       CGSize(width: 1920, height: 1080), CGSize(width: 2560, height: 1440), CGSize(width: 3008, height: 1692)]
        for screen in screens { for style in RecordPresentation.allCases { for size in [0.75, 1, 1.6] {
            let layout = LockSceneLayout(screen: screen, mode: .record, recordPresentation: style, recordSize: size)
            XCTAssertTrue(layout.staysClearOfSystemUI, "\(screen) \(style) \(size)")
            XCTAssertLessThan(layout.mainVisual.maxY, layout.card.minY)
            XCTAssertGreaterThanOrEqual(layout.mainVisual.minY, screen.height * 0.235)
            XCTAssertGreaterThanOrEqual(layout.mainVisual.minX, screen.width * 0.076)
            XCTAssertLessThanOrEqual(layout.mainVisual.maxX, screen.width * 0.924)
            XCTAssertTrue(layout.isInteractive(CGPoint(x: layout.mainVisual.midX, y: layout.mainVisual.midY)))
        } } }
    }
    func testSizeOnlyChangesMainArtworkAndNotPlaybackCard() {
        let screen = CGSize(width: 1710, height: 1107)
        for style in RecordPresentation.allCases {
            let small = LockSceneLayout(screen: screen, mode: .record, recordPresentation: style, recordSize: 0.75)
            let large = LockSceneLayout(screen: screen, mode: .record, recordPresentation: style, recordSize: 1.6)
            XCTAssertGreaterThan(large.mainVisual.width, small.mainVisual.width)
            XCTAssertGreaterThan(large.mainVisual.height, small.mainVisual.height)
            XCTAssertEqual(large.mainVisual.maxY, small.mainVisual.maxY, accuracy: 0.001)
            XCTAssertEqual(large.card, small.card); XCTAssertEqual(large.cover, small.cover)
            XCTAssertEqual(large.mainVisual.width / large.mainVisual.height, style.aspectRatio, accuracy: 0.001)
        }
    }
    func testCompactReturnDiscRemainsSameForAllPresentations() {
        for mode in [SceneMode.cover, .lyrics] {
            let baseline = LockSceneLayout(screen: CGSize(width: 1710, height: 1107), mode: mode)
            for style in RecordPresentation.allCases {
                let layout = LockSceneLayout(screen: baseline.screen, mode: mode, recordPresentation: style, recordSize: 1.6)
                XCTAssertEqual(layout.recordControl, baseline.vinyl)
                XCTAssertEqual(layout.card, baseline.card)
                XCTAssertTrue(layout.isInteractive(CGPoint(x: layout.recordControl.midX, y: layout.recordControl.midY)))
            }
        }
    }
    func testNonCircularArtworkIsClickableAndHiddenArtworkPassesThrough() {
        let screen = CGSize(width: 1710, height: 1107)
        for style in [RecordPresentation.sleeve, .turntable] {
            let layout = LockSceneLayout(screen: screen, mode: .record, recordPresentation: style)
            XCTAssertTrue(layout.isInteractive(CGPoint(x: layout.mainVisual.minX + 10, y: layout.mainVisual.midY)))
            let hidden = LockSceneLayout(screen: screen, mode: .record, showsRecord: false, recordPresentation: style)
            XCTAssertFalse(hidden.isInteractive(CGPoint(x: hidden.mainVisual.midX, y: hidden.mainVisual.midY)))
        }
    }
    func testInvalidSizesAreClampedAndDefaultGeometryIsPreserved() {
        let screen = CGSize(width: 1710, height: 1107)
        let baseline = LockSceneLayout(screen: screen, mode: .record)
        XCTAssertEqual(baseline.mainVisual, baseline.vinyl)
        XCTAssertEqual(LockSceneLayout(screen: screen, mode: .record, recordSize: .nan).mainVisual, baseline.mainVisual)
        XCTAssertEqual(LockSceneLayout(screen: screen, mode: .record, recordSize: -10).mainVisual,
                       LockSceneLayout(screen: screen, mode: .record, recordSize: 0.75).mainVisual)
        XCTAssertEqual(LockSceneLayout(screen: screen, mode: .record, recordSize: 100).mainVisual,
                       LockSceneLayout(screen: screen, mode: .record, recordSize: 1.6).mainVisual)
    }
}
