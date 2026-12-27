import Foundation
import IOKit.pwr_mgt

/// Temporary idle-only assertions. Never wakes a display or overrides explicit sleep.
@MainActor final class PlaybackSleepGuard {
    private var systemID: IOPMAssertionID?
    private var displayID: IOPMAssertionID?
    private let create: (String) -> IOPMAssertionID?
    private let release: (IOPMAssertionID) -> Void
    var preventingSystemSleep: Bool { systemID != nil }
    var preventingDisplaySleep: Bool { displayID != nil }

    init(create: @escaping (String) -> IOPMAssertionID? = { type in
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                               "Tını: müzik çalıyor" as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }, release: @escaping (IOPMAssertionID) -> Void = { _ = IOPMAssertionRelease($0) }) {
        self.create = create; self.release = release
    }
    func update(playing: Bool, enabled: Bool, lockVisible: Bool) {
        let active = playing && enabled
        if active, systemID == nil { systemID = create(kIOPMAssertionTypePreventUserIdleSystemSleep) }
        if !active, let id = systemID { release(id); systemID = nil }
        if active && lockVisible, displayID == nil { displayID = create(kIOPMAssertionTypePreventUserIdleDisplaySleep) }
        if !(active && lockVisible), let id = displayID { release(id); displayID = nil }
    }
    func stop() { update(playing: false, enabled: false, lockVisible: false) }
    deinit {
        if let systemID { release(systemID) }
        if let displayID { release(displayID) }
    }
}
