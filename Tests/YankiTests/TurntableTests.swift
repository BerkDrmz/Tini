import SwiftUI
import XCTest
@testable import Yanki

final class TurntableTests: XCTestCase {
    func testDeckTextureSizeCoversDisplayAndPreservesFullDesktopDetail() {
        for scale in [1.0, 2.0] {
            for width in stride(from: 128.0, through: 1600, by: 8) {
                XCTAssertGreaterThanOrEqual(Double(DeckPart.plinth.pixels(width: width, scale: scale)),
                                            min(width * scale, 1419))
                XCTAssertGreaterThanOrEqual(Double(DeckPart.arm.pixels(width: width, scale: scale)),
                                            min(width * PickupGeometry.height * scale, 1086))
            }
        }
        XCTAssertEqual(DeckPart.plinth.pixels(width: 223, scale: 2), 512)
        XCTAssertEqual(DeckPart.plinth.pixels(width: 357, scale: 2), 832)
        XCTAssertEqual(DeckPart.plinth.pixels(width: 694, scale: 2), 1419)
        XCTAssertEqual(DeckPart.arm.pixels(width: 694, scale: 2), 1086)
    }

    func testStylusFollowsPlayableBandAndParksOffRecord() {
        let pivot = PickupGeometry.pivot, spindle = PickupGeometry.spindle
        for label in [0.22, 0.34, 0.48] {
            func radius(_ cue: Double) -> Double {
                let angle = PickupGeometry.bearing(cue: cue, labelRatio: label)
                let x = pivot.x - PickupGeometry.length * sin(angle)
                let y = pivot.y + PickupGeometry.length * cos(angle)
                return hypot(x - spindle.x, y - spindle.y) / PickupGeometry.recordRadius
            }
            XCTAssertGreaterThan(radius(12), 1.1)
            var previous = 1.0
            for step in 0...100 {
                let r = radius(30.2 + Double(step) / 5)
                XCTAssertLessThan(r, previous)
                XCTAssertGreaterThan(r, label + 0.067)
                previous = r
            }
            XCTAssertEqual(previous, label + 0.079, accuracy: 0.001)
        }
    }

    func testPausedScheduleHasNoPeriodicWakeups() {
        let start = Date()
        for interval in [1.0 / 30, 0.5, 10] {
            let paused = PlaybackSchedule(interval: interval, running: false)
            XCTAssertEqual(Array(paused.entries(from: start, mode: .normal).prefix(3)), [start])
            let active = PlaybackSchedule(interval: interval, running: true)
            let dates = Array(active.entries(from: start, mode: .normal).prefix(3))
            XCTAssertEqual(dates.count, 3)
            XCTAssertEqual(try XCTUnwrap(dates.last).timeIntervalSince(start), 2 * interval, accuracy: 0.00001)
        }
    }

    func testSurfaceResolutionTracksDisplayAndSharesBuckets() {
        XCTAssertEqual(VinylRenderer.surfacePixels(diameter: 116, scale: 2), 320)
        XCTAssertEqual(VinylRenderer.surfacePixels(diameter: 180, scale: 2), 512)
        XCTAssertEqual(VinylRenderer.surfacePixels(diameter: 182, scale: 2), 512)
        XCTAssertEqual(VinylRenderer.surfacePixels(diameter: 410, scale: 2), 880)
    }
}
