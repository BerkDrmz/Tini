import SwiftUI
import XCTest
import YankiCore
@testable import Yanki

@MainActor final class StarRenderingTests: XCTestCase {
    private func star(_ word: String = "ışık", duration: Double = 1) -> ConstellationStar {
        let token = LyricWord(text: word, start: 1, end: 1 + duration, estimated: false)
        let line = WordTimedLine(text: word, start: 1, end: token.end, words: [token])
        return ConstellationPlanner.plan(lines: [line], aspect: 3, spread: 0.5, seed: 1)[0].stars[0]
    }

    func testLabelIdentityTracksTypographyAndSurfaceButNotAnimationAge() {
        func key(_ word: String = "ışık", duration: Double = 1, active: Bool = true, width: CGFloat = 450,
                 color: NSColor = .orange, light: Bool = false, scale: CGFloat = 2, rtl: Bool = false) -> StarLabelCache.Key {
            var env = EnvironmentValues()
            env.displayScale = scale
            env.layoutDirection = rtl ? .rightToLeft : .leftToRight
            return .init(star: star(word, duration: duration), active: active, size: CGSize(width: width, height: 230),
                         tint: color, onLight: light, environment: env)
        }
        let original = key()
        XCTAssertEqual(original, key(duration: 0.9))
        for different in [key("Işık"), key(duration: 0.2), key(active: false), key(width: 451),
                          key(color: .blue), key(light: true), key(scale: 1), key(rtl: true)] {
            XCTAssertNotEqual(original, different)
        }
    }

    func testCacheReusesResolvedLabelsAndEvictsEarlierWords() throws {
        let cache = StarLabelCache()
        let keys = (0...2 * ConstellationPlanner.maxStars).map { index in
            StarLabelCache.Key(star: star("örnek \(index)"), active: true, size: CGSize(width: 350, height: 170),
                               tint: .orange, onLight: false, environment: EnvironmentValues())
        }
        let counts = Counts()
        let view = Canvas { context, _ in
            func draw(_ key: StarLabelCache.Key) {
                let label = cache.label(key) {
                    counts.misses += 1
                    let text = context.resolve(Text(key.word))
                    return .init(text: text, effect: nil, measured: text.measure(in: key.size), fontSize: 14)
                }
                context.draw(label.text, at: CGPoint(x: 80, y: 20))
            }
            for _ in 0..<15 { draw(keys[0]) }
            for key in keys.dropFirst() { draw(key) }
            draw(keys[0])
            counts.passes += 1
        }.frame(width: 160, height: 40)
        XCTAssertNotNil(ImageRenderer(content: view).cgImage)
        XCTAssertEqual(counts.passes, 1)
        XCTAssertEqual(counts.misses, keys.count + 1)
    }

    private final class Counts {
        var misses = 0
        var passes = 0
    }

    func testFrameScheduleRetainsWordOnsetsAcrossSeeksAndHolds() throws {
        let anchor = Date(timeIntervalSinceReferenceDate: 1200)
        let events = [1.0, 1.12, 1.48, 9.0, 9.03, 21.8]
        for start in [0.0, 8.9, 1.06, 15.0] {
            let schedule = LyricEventSchedule(events: events, anchorDate: anchor, anchorTime: start, playing: true)
            var entries = schedule.entries(from: anchor, mode: .normal)
            var t = start
            for event in events where event >= start {
                while t < event { t = try XCTUnwrap(entries.next()).timeIntervalSince(anchor) + start }
                XCTAssertLessThanOrEqual(t - event, WordEventClock.frame + 1e-6)
                let next = try XCTUnwrap(entries.next()).timeIntervalSince(anchor) + start
                XCTAssertEqual(next - t, 1.0 / 30, accuracy: 1e-6)
                t = next
            }
        }
    }

    func testDisplayTicksFollowPlaybackAcrossShortWordsAndLongHolds() throws {
        let events = [0.015, 0.08, 0.19, 0.37, 3.2, 3.24, 7.9, 8.41]
        let anchor = Date(timeIntervalSinceReferenceDate: 3200)
        for start in [0.0, 3.17, 7.6, 0.1] {
            let schedule = LyricEventSchedule(events: events, anchorDate: anchor, anchorTime: start, playing: true)
            var last = anchor
            var rendered = [Double]()
            for i in 1...300 {
                let tick = anchor.addingTimeInterval(Double(i) / 30 + (i.isMultiple(of: 2) ? 0.0004 : 0))
                let t = start + tick.timeIntervalSince(anchor)
                let accepted = schedule.accepts(tick, after: last)
                if events.contains(where: { $0 <= t && t - $0 < 0.45 }) { XCTAssertTrue(accepted) }
                if accepted { rendered.append(t); last = tick }
            }
            for event in events where event >= start {
                XCTAssertLessThanOrEqual(try XCTUnwrap(rendered.first { $0 >= event }) - event, 1.0 / 30 + 0.0005)
            }
            XCTAssertLessThan(rendered.count, 160)
        }
        let paused = LyricEventSchedule(events: events, anchorDate: anchor, anchorTime: 3.2, playing: false)
        XCTAssertFalse(paused.accepts(anchor.addingTimeInterval(1), after: anchor))
    }

    func testFrameMonitorIncludesLongStallsButExcludesRestsAndSeeks() {
        let monitor = StarFrameMonitor()
        for (time, position, moving) in [(1.0, 0.0, true), (1.033, 0.033, true), (1.15, 0.15, false),
                                         (4, 3, true), (4.03, 20, true), (4.063, 20.033, false)] {
            monitor.record(at: time, position: position, key: "fixture", moving: moving)
        }
        let report = monitor.snapshot()
        XCTAssertEqual(report["draws"], 6)
        XCTAssertEqual(report["intervals"], 3)
        XCTAssertEqual(report["over50"], 1)
        XCTAssertEqual(report["medianMs"], 33)
        XCTAssertEqual(report["maxMs"], 117)
    }

    func testPulsePlanInvalidatesWhenOnlyMiddleTimestampChanges() {
        let model = AppModel(startPolling: false)
        let cache = RhythmPlanCache()
        model.lyrics = [TimedLyric(time: 1, text: "A"), TimedLyric(time: 3, text: "B"), TimedLyric(time: 8, text: "B")]
        let before = cache.plan(for: model)
        XCTAssertEqual(before, cache.plan(for: model))
        model.lyrics[1] = TimedLyric(time: 3.18, text: "B")
        XCTAssertNotEqual(before, cache.plan(for: model))
    }
}
