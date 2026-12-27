import AppKit
import QuartzCore
import XCTest
@testable import Yanki

@MainActor final class ArmLayerTests: XCTestCase {
    func testTrackingPreservesPivotAndReducedMotionCancelsTravel() async throws {
        let width: CGFloat = 357
        let view = ArmView(frame: CGRect(x: 0, y: 0, width: width, height: width * 0.78))
        func pose(_ angle: Double, _ lifted: Bool, _ duration: Double) -> Tonearm {
            Tonearm(angle: angle, lifted: lifted, w: width, labelRatio: 0.34,
                    travel: ArmTravel(duration: duration))
        }
        view.update(pose(12, false, 0), scale: 2)
        let parts = try XCTUnwrap(view.layer?.sublayers)
        XCTAssertEqual(parts.count, 2)
        let arm = try XCTUnwrap(parts.last)
        let shade = try XCTUnwrap(parts.first)
        let pivot = CGPoint(x: width * PickupGeometry.pivot.x, y: width * PickupGeometry.pivot.y)
        XCTAssertEqual(arm.position, pivot)
        let oldShadow = shade.position
        view.update(pose(30.2, true, 0.52), scale: 2)
        XCTAssertEqual(arm.position, pivot)
        XCTAssertGreaterThan(shade.position.y, oldShadow.y)
        XCTAssertEqual(arm.animation(forKey: "transform")?.duration, 0.52)
        view.update(pose(50.2, false, 0), scale: 2)
        XCTAssertEqual(arm.position, pivot)
        XCTAssertEqual(shade.position, oldShadow)
        XCTAssertTrue(parts.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
        let angle = PickupGeometry.bearing(cue: 50.2, labelRatio: 0.34) - PickupGeometry.tipOffset
        XCTAssertEqual(arm.transform.m12, sin(angle), accuracy: 1e-6)
    }
}
