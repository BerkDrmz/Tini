import XCTest
import Combine
import YankiCore
@testable import Yanki

@MainActor final class TonearmMotionTests: XCTestCase {
    private func key(_ id: String = "first", playing: Bool = true, reduced: Bool = false) -> TonearmPlaybackKey {
        TonearmPlaybackKey(trackID: id, playing: playing, reducedMotion: reduced)
    }
    func testEveryNewSongLiftsReturnsAndLandsEvenAtSameProgress() async {
        let arm = TonearmMotion(timeScale: 0.05)
        var phases: [TonearmMotion.Phase] = []
        let subscription = arm.$phase.dropFirst().sink { phases.append($0) }
        await arm.cue(key(), progress: 0)
        await arm.cue(key("second"), progress: 0)
        let cycle: [TonearmMotion.Phase] = [.lifting, .returning, .swinging, .lowering, .tracking]
        // Yeni şarkıda kol dinlenme yerindeyken plak değiştirilir.
        let change: [TonearmMotion.Phase] = [.lifting, .returning, .swapping, .swinging, .lowering, .tracking]
        XCTAssertEqual(phases, cycle + change)
        XCTAssertEqual(arm.recordKey, "second")
        XCTAssertEqual(arm.angle, 30.2, accuracy: 0.001)
        XCTAssertFalse(arm.lifted)
        withExtendedLifetime(subscription) {}
    }
    func testNewTrackInvalidatesOldPendingLanding() async throws {
        let arm = TonearmMotion(timeScale: 0.1)
        let old = Task { await arm.cue(key("old"), progress: 1) }
        try await Task.sleep(nanoseconds: 5_000_000)
        await arm.cue(key("new"), progress: 0)
        await old.value
        XCTAssertEqual(arm.phase, .tracking)
        XCTAssertEqual(arm.angle, 30.2, accuracy: 0.001)
        XCTAssertFalse(arm.lifted)
    }
    func testPausingDuringCueCannotLandLater() async throws {
        let arm = TonearmMotion(timeScale: 0.1)
        let old = Task { await arm.cue(key(), progress: 0.5) }
        try await Task.sleep(nanoseconds: 5_000_000)
        await arm.cue(key(playing: false), progress: 0.5)
        await old.value
        XCTAssertEqual(arm.phase, .parked)
        XCTAssertEqual(arm.angle, 12)
        XCTAssertFalse(arm.lifted)
    }
    func testPauseLiftsBeforeMovingAcrossGroovesAndLowersIntoRest() async {
        let arm = TonearmMotion(timeScale: 0.05)
        await arm.cue(key(reduced: true), progress: 0.8)
        var phases: [TonearmMotion.Phase] = []
        let subscription = arm.$phase.dropFirst().sink { phases.append($0) }
        await arm.cue(key(playing: false), progress: 0.8)
        XCTAssertEqual(phases, [.lifting, .returning, .lowering, .parked])
        XCTAssertFalse(arm.lifted)
        XCTAssertEqual(arm.angle, 12)
        withExtendedLifetime(subscription) {}
    }
    func testReducedMotionPlacesArmImmediatelyWithoutCuePhases() async {
        let arm = TonearmMotion()
        var phases: [TonearmMotion.Phase] = []
        let subscription = arm.$phase.dropFirst().sink { phases.append($0) }
        await arm.cue(key(reduced: true), progress: 0.5)
        XCTAssertEqual(phases, [.tracking])
        XCTAssertEqual(arm.angle, 40.2, accuracy: 0.001)
        arm.follow(progress: 0.75, reducedMotion: true)
        XCTAssertEqual(arm.angle, 45.2, accuracy: 0.001)
        withExtendedLifetime(subscription) {}
    }
    func testAlreadyCancelledCueCannotTakeOverNewerPose() async {
        let arm = TonearmMotion()
        await arm.cue(key("current", reduced: true), progress: 0.5)
        let old = Task { await arm.cue(key("old"), progress: 0) }
        old.cancel()
        await old.value
        XCTAssertEqual(arm.phase, .tracking)
        XCTAssertEqual(arm.angle, 40.2, accuracy: 0.001)
        XCTAssertFalse(arm.lifted)
    }
    func testDisappearingViewAndCancelledTaskCannotFinishCue() async throws {
        let arm = TonearmMotion(timeScale: 0.1)
        let task = Task { await arm.cue(key(), progress: 0.5) }
        try await Task.sleep(nanoseconds: 5_000_000)
        task.cancel(); arm.stop()
        await task.value
        XCTAssertEqual(arm.phase, .parked)
        XCTAssertEqual(arm.angle, 12)
        XCTAssertFalse(arm.lifted)
        arm.follow(progress: 1, reducedMotion: false)
        XCTAssertEqual(arm.angle, 12)
    }
}

@MainActor final class RecordSwapTests: XCTestCase {
    private func key(_ id: String?, playing: Bool = true, reduced: Bool = false) -> TonearmPlaybackKey {
        TonearmPlaybackKey(trackID: id, playing: playing, reducedMotion: reduced)
    }
    func testSongChangeEmptiesPlatterThenPlacesNewRecordWhileArmIsParked() async {
        let arm = TonearmMotion(timeScale: 0.05)
        await arm.cue(key("first"), progress: 0.2)
        XCTAssertEqual(arm.recordKey, "first")
        var records: [String?] = []
        var anglesWhileSwapping: [Double] = []
        let subscription = arm.$recordKey.dropFirst().sink { value in records.append(value); anglesWhileSwapping.append(arm.angle) }
        await arm.cue(key("second"), progress: 0)
        XCTAssertEqual(records, [nil, "second"], "eski plak kalkar, tabla boşalır, yeni plak iner")
        XCTAssertTrue(anglesWhileSwapping.allSatisfy { $0 == 12 }, "plak değişirken kol dinlenme yerinde")
        XCTAssertEqual(arm.phase, .tracking)
        XCTAssertTrue(arm.recordSpinning)
        withExtendedLifetime(subscription) {}
    }
    func testNewRecordWaitsBrieflyForArtwork() async {
        let arm = TonearmMotion(timeScale: 0.05)
        await arm.cue(key("first"), progress: 0)
        var ready = false
        let start = Date()
        let task = Task { await arm.cue(key("second"), progress: 0) { ready } }
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertNil(arm.recordKey, "kapak gelene kadar yeni plak inmez")
        ready = true
        await task.value
        XCTAssertEqual(arm.recordKey, "second")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
    func testRapidSkipStillEndsWithCurrentRecord() async throws {
        let arm = TonearmMotion(timeScale: 0.1)
        await arm.cue(key("a", reduced: true), progress: 0)
        let skipped = Task { await arm.cue(key("b"), progress: 0) }
        try await Task.sleep(nanoseconds: 50_000_000)
        await arm.cue(key("c"), progress: 0)
        await skipped.value
        XCTAssertEqual(arm.recordKey, "c")
        XCTAssertEqual(arm.phase, .tracking)
    }
    func testPausedSkipChangesRecordWithoutLowering() async {
        let arm = TonearmMotion(timeScale: 0.05)
        await arm.cue(key("a", playing: false), progress: 0)
        await arm.cue(key("b", playing: false), progress: 0)
        XCTAssertEqual(arm.recordKey, "b")
        XCTAssertEqual(arm.phase, .parked)
        XCTAssertEqual(arm.angle, 12)
    }
    func testReducedMotionSwapsInstantly() async {
        let arm = TonearmMotion()
        await arm.cue(key("a", reduced: true), progress: 0)
        await arm.cue(key("b", reduced: true), progress: 0)
        XCTAssertEqual(arm.recordKey, "b")
    }
}
