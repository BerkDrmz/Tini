import XCTest
import IOKit.pwr_mgt
@testable import Yanki

@MainActor final class PlaybackSleepGuardTests: XCTestCase {
    func testIdleAssertionsFollowPlaybackAndOnlyLockedDisplayStaysAwake() {
        var types: [String] = [], released: [UInt32] = []
        let guarder = PlaybackSleepGuard(create: { types.append($0); return UInt32(types.count) }, release: { released.append($0) })
        guarder.update(playing: true, enabled: true, lockVisible: false)
        XCTAssertEqual(types, [kIOPMAssertionTypePreventUserIdleSystemSleep])
        XCTAssertTrue(guarder.preventingSystemSleep); XCTAssertFalse(guarder.preventingDisplaySleep)
        guarder.update(playing: true, enabled: true, lockVisible: true)
        guarder.update(playing: true, enabled: true, lockVisible: true)
        XCTAssertEqual(types, [kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionTypePreventUserIdleDisplaySleep])
        guarder.update(playing: true, enabled: true, lockVisible: false)
        XCTAssertEqual(released, [2]); XCTAssertTrue(guarder.preventingSystemSleep)
        guarder.update(playing: false, enabled: true, lockVisible: true)
        XCTAssertEqual(released, [2, 1]); XCTAssertFalse(guarder.preventingSystemSleep)
    }
    func testOptOutShutdownAndDeinitReleaseOwnedAssertions() {
        var next: UInt32 = 0, released: [UInt32] = []
        var guarder: PlaybackSleepGuard? = PlaybackSleepGuard(create: { _ in next += 1; return next }, release: { released.append($0) })
        guarder?.update(playing: true, enabled: false, lockVisible: true)
        XCTAssertEqual(next, 0)
        guarder?.update(playing: true, enabled: true, lockVisible: true)
        guarder?.update(playing: true, enabled: false, lockVisible: true)
        XCTAssertEqual(Set(released), [1, 2])
        guarder?.update(playing: true, enabled: true, lockVisible: true)
        guarder?.stop(); guarder?.stop()
        XCTAssertEqual(Set(released), [1, 2, 3, 4]); XCTAssertEqual(released.count, 4)
        guarder?.update(playing: true, enabled: true, lockVisible: true)
        guarder = nil
        XCTAssertEqual(Set(released), [1, 2, 3, 4, 5, 6]); XCTAssertEqual(released.count, 6)
    }
    func testCreationFailureNeverClaimsSleepIsPreventedAndCanRetry() {
        var succeeds = false
        let guarder = PlaybackSleepGuard(create: { _ in succeeds ? 42 : nil }, release: { _ in })
        guarder.update(playing: true, enabled: true, lockVisible: true)
        XCTAssertFalse(guarder.preventingSystemSleep); XCTAssertFalse(guarder.preventingDisplaySleep)
        succeeds = true
        guarder.update(playing: true, enabled: true, lockVisible: false)
        XCTAssertTrue(guarder.preventingSystemSleep); XCTAssertFalse(guarder.preventingDisplaySleep)
    }
}
