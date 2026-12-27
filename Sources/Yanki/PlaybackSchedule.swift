import SwiftUI

/// Keep the original playback cadence. Paused views receive the initial date
/// only, then rely on model changes (seek, resume or new track).
struct PlaybackSchedule: TimelineSchedule {
    let interval: TimeInterval
    let running: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
        guard running else { return AnySequence(CollectionOfOne(startDate)) }
        return AnySequence(PeriodicTimelineSchedule(from: startDate, by: interval).entries(from: startDate, mode: mode))
    }
}
