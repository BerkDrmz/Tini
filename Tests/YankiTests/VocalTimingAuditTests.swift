import XCTest
@testable import Yanki
@testable import YankiCore

final class VocalTimingAuditTests: XCTestCase {
    private func anchor(_ reference: Double, _ heard: Double) -> VocalAnchor {
        VocalAnchor(reference: reference, heard: heard, words: 4)
    }

    func testUsesFirstVisibleFrameAndOriginalAudioClockOnce() {
        let audit = VocalTimingAudit()
        audit.draw(reference: 11, position: 11, latency: 0.1, host: 101)
        audit.draw(reference: 11, position: 11.02, latency: 0.1, host: 101.02)
        audit.draw(reference: 11, position: 11.04, latency: 0.1, host: 101.04)
        let first = audit.compare([anchor(11, 11)], playbackStart: 10, hostStart: 100)
        XCTAssertEqual(first?.medianMS, -80)
        audit.draw(reference: 13, position: 13.03, latency: 0.1, host: 103.03)
        let second = audit.compare([anchor(11, 11), anchor(13, 12.8)], playbackStart: 10, hostStart: 100)
        XCTAssertEqual(second, .init(count: 2, medianMS: 25, meanAbsoluteMS: 105, p95MS: 130))
        XCTAssertEqual(second, audit.compare([anchor(13, 12.8)], playbackStart: 12, hostStart: 102))
    }

    func testRejectsMidWordJoinInvalidClockAndStaleOutputRoute() {
        let audit = VocalTimingAudit()
        audit.draw(reference: 1, position: 1.4, latency: 0, host: 101.4)
        audit.draw(reference: 2, position: 2.02, latency: 0, host: 102)
        audit.draw(reference: 3, position: 3.01, latency: 0.1, host: 103)
        audit.draw(reference: 4, position: 4.01, latency: 0.1, host: 102)
        XCTAssertNil(audit.compare([anchor(1, 1), anchor(2, 2), anchor(3, .nan), anchor(4, 4)],
                                   playbackStart: 0, hostStart: 100))
    }

    func testReducedMotionAndBoundedHistory() {
        let audit = VocalTimingAudit()
        for i in 0..<66 {
            let t = Double(i)
            audit.draw(reference: t, position: t, latency: 0, reduced: true, host: 100 + t)
            let result = audit.compare([anchor(t, t)], playbackStart: t, hostStart: 100 + t)
            XCTAssertEqual(result?.count, min(64, i + 1))
            XCTAssertEqual(result?.medianMS, 0)
        }
    }

    func testRepeatedPhrasesAndWeakTranscriptsAreNotIndependentEvidence() {
        let text = "kare çember üçgen yıldız"
        let lines = [1.0, 5.0].map { WordTimedLine(text: text, start: $0, end: $0 + 3, words: []) }
        let words = text.split(separator: " ").enumerated().map {
            RecognizedVocalWord(text: String($0.element), position: 1 + Double($0.offset) * 0.3, duration: 0.25, confidence: 0.9)
        }
        let repeated = VocalReference(lines: lines, wordTiming: false).match(in: words, near: 0)
        XCTAssertEqual(repeated.anchors.count, 1)
        XCTAssertTrue(repeated.auditAnchors.isEmpty)
        let unique = VocalReference(lines: [lines[0]], wordTiming: false)
        XCTAssertEqual(unique.match(in: words).auditAnchors.count, 1)
        var weak = words
        weak[0].confidence = 0.4
        XCTAssertTrue(unique.match(in: weak).auditAnchors.isEmpty)
    }

    @available(macOS 14.2, *)
    func testStereoFastPathProducesIdenticalSamplesAndOverwritesOldBuffer() {
        let input: [Float] = (0..<2050).map { sin(Float($0) * 0.123) }
        var actual = Array(repeating: Float.nan, count: input.count / 2)
        actual.withUnsafeMutableBufferPointer { CoreAudioCapture.mixStereo(input, into: $0) }
        for i in actual.indices {
            XCTAssertEqual(actual[i].bitPattern, (input[2 * i] / 2 + input[2 * i + 1] / 2).bitPattern)
        }
    }
}
