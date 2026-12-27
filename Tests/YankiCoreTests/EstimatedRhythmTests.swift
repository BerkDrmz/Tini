import XCTest
import CoreGraphics
@testable import YankiCore

final class EstimatedRhythmTests: XCTestCase {
    private let lines: [TimedLyric] = {
        var result: [TimedLyric] = []
        // 120 BPM (0,5 sn vuruş) ızgarasına oturan satırlar; iki nakarat tekrarı ve bir ara müzik.
        let verse = ["Bir gün gelir", "yollar biter", "sen de gidersin", "ben de kalırım"]
        let chorus = ["Gel gel gel", "kalbim seninle"]
        var t = 12.0
        for line in verse { result.append(TimedLyric(time: t, text: line)); t += 4 }
        for _ in 0..<2 { for line in chorus { result.append(TimedLyric(time: t, text: line)); t += 4 } }
        t += 20 // ara müzik
        for line in ["Başka bir gün", "başka yollar", "yine gidersin", "yine kalırım"] { result.append(TimedLyric(time: t, text: line)); t += 4 }
        return result
    }()

    func testDeterministicAndBounded() {
        let plan = RhythmPlan.make(catalogBPM: 120, profile: .pop, identity: "x", lines: lines, duration: 120)
        for t in stride(from: 0.0, to: 120, by: 0.137) {
            let a = plan.sample(at: t), b = plan.sample(at: t)
            XCTAssertEqual(a, b)
            for v in [a.level, a.bass, a.detail, a.impact, a.energy, a.phase] { XCTAssertTrue((0...1).contains(v), "\(t): \(v)") }
        }
    }

    func testCatalogTempoIsFoldedAndUsed() {
        XCTAssertEqual(RhythmPlan.make(catalogBPM: 58, profile: .pop, identity: "x", lines: [], duration: 60).bpm, 116, accuracy: 0.001)
        XCTAssertEqual(RhythmPlan.make(catalogBPM: 240, profile: .pop, identity: "x", lines: [], duration: 60).bpm, 120, accuracy: 0.001)
        // Katalog yoksa türün aralığında kalır.
        let fallback = RhythmPlan.make(catalogBPM: nil, profile: .electronic, identity: "x", lines: [], duration: 60).bpm
        XCTAssertTrue((124...140).contains(fallback))
        XCTAssertNil(RhythmPlan.normalizedTempo(0))
    }

    func testBeatsLandOnTheLyricGrid() {
        let plan = RhythmPlan.make(catalogBPM: 120, profile: .pop, identity: "x", lines: lines, duration: 120)
        // Satır başları ızgarada: vuruş anında bas, vuruş ortasındakinden güçlü.
        let onBeat = plan.sample(at: 12.0).bass, between = plan.sample(at: 12.25).bass
        XCTAssertGreaterThan(onBeat, between * 2)
        XCTAssertEqual(plan.offset.truncatingRemainder(dividingBy: 0.5), 0, accuracy: 0.01)
    }

    func testChorusIsBrighterThanVerseAndBreak() {
        let plan = RhythmPlan.make(catalogBPM: 120, profile: .pop, identity: "x", lines: lines, duration: 120)
        let verse = plan.energy(at: 18), chorus = plan.energy(at: 34), interlude = plan.energy(at: 55), intro = plan.energy(at: 5)
        XCTAssertGreaterThan(chorus, verse)
        XCTAssertGreaterThan(verse, interlude)
        XCTAssertLessThan(intro, verse)
        // Nakarat başında vurgu.
        XCTAssertGreaterThan(plan.sample(at: 28.02).impact, 0.8)
    }

    func testColorFlowIsContinuous() {
        let plan = RhythmPlan.make(catalogBPM: 120, profile: .pop, identity: "x", lines: lines, duration: 120)
        var previous = plan.phase(at: 0)
        for t in stride(from: 0.05, to: 120, by: 0.05) {
            let value = plan.phase(at: t)
            var step = value - previous; if step < -0.5 { step += 1 }
            XCTAssertGreaterThanOrEqual(step, 0, "\(t)")
            XCTAssertLessThan(step, 0.02, "\(t)")
            previous = value
        }
    }
}

final class PlainLyricsTimingTests: XCTestCase {
    private let text = """
    [Verse 1]
    Gülümse kaderine
    Bırak gitsin her şey

    [Nakarat]
    Ağlama sen bu gece
    Yarın başka bir gün

    Son satır burada
    """

    func testLinesFlowThroughTheSongInOrder() {
        let lines = PlainLyricsTiming.estimate(text, duration: 200)
        XCTAssertEqual(lines.map(\.text), ["Gülümse kaderine", "Bırak gitsin her şey", "Ağlama sen bu gece", "Yarın başka bir gün", "Son satır burada"])
        for pair in zip(lines, lines.dropFirst()) { XCTAssertLessThan(pair.0.time, pair.1.time) }
        XCTAssertGreaterThanOrEqual(lines.first!.time, 6, "giriş payı")
        XCTAssertLessThan(lines.last!.time, 200 - 8, "çıkış payı")
        // Kıta arası, satır arasından uzun (ara müzik).
        XCTAssertGreaterThan(lines[2].time - lines[1].time, lines[1].time - lines[0].time)
    }

    func testRejectsTooShortOrEmpty() {
        XCTAssertTrue(PlainLyricsTiming.estimate(text, duration: 10).isEmpty)
        XCTAssertTrue(PlainLyricsTiming.estimate("\n\n[Chorus]\n", duration: 200).isEmpty)
    }

    func testEveryLineFitsInsideTheSong() {
        let many = (0..<120).map { "Satır numarası \($0) uzun bir söz satırı" }.joined(separator: "\n")
        let lines = PlainLyricsTiming.estimate(many, duration: 150)
        XCTAssertEqual(lines.count, 120)
        XCTAssertTrue(lines.allSatisfy { $0.time < 150 })
    }
}

final class GlowOutlineTests: XCTestCase {
    func testAirDisplayRoundsOnlyTheTopAndScalesWithTheSafeArea() {
        let frame = CGRect(x: 0, y: 0, width: 1710, height: 1107)
        let notch = CGRect(x: 762.5, y: 0, width: 185, height: 33.5)
        let radius = GlowOutline.displayRadius(notch: notch)
        let path = GlowOutline.path(rect: frame, cornerRadius: radius, notch: notch)
        for x in [0.5, frame.width - 0.5] {
            XCTAssertFalse(path.contains(CGPoint(x: x, y: 0.5)))
            XCTAssertTrue(path.contains(CGPoint(x: x, y: radius + 1)))
            XCTAssertTrue(path.contains(CGPoint(x: x, y: frame.height - 0.5)))
        }
        let scaled = notch.applying(CGAffineTransform(scaleX: 0.75, y: 0.75))
        XCTAssertEqual(GlowOutline.displayRadius(notch: scaled), radius * 0.75, accuracy: 0.001)
        let external = GlowOutline.path(rect: frame, cornerRadius: GlowOutline.displayRadius(notch: nil), notch: nil)
        XCTAssertTrue(external.contains(CGPoint(x: 0.5, y: 0.5)))
    }

    func testOutlineGoesAroundTheNotch() {
        let rect = CGRect(x: 0, y: 0, width: 1710, height: 1107)
        let notch = CGRect(x: 762.5, y: 0, width: 185, height: 33.5)
        let path = GlowOutline.path(rect: rect, cornerRadius: 12, notch: notch)
        // Yol çentiğin alt kenarından geçer, içinden (üst kenardan) geçmez.
        let box = path.boundingBoxOfPath
        XCTAssertEqual(box, rect)
        let inside = CGPoint(x: notch.midX, y: 2), below = CGPoint(x: notch.midX, y: 40)
        XCTAssertFalse(path.contains(inside), "çentiğin içi çerçevenin dışında kalmalı")
        XCTAssertTrue(path.contains(below))
        XCTAssertTrue(path.contains(CGPoint(x: 300, y: 2)), "çentik dışındaki üst kenar aynı kalır")
        // Çentik yoksa düz yuvarlatılmış dikdörtgen.
        XCTAssertTrue(GlowOutline.path(rect: rect, cornerRadius: 12, notch: nil).contains(inside))
    }
}
