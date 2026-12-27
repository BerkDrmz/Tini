import XCTest
@testable import YankiCore

final class VocalAlignmentTests: XCTestCase {
    private let texts = ["Bir gün yine sana döneceğim", "Bu gece seni çok özledim"]
    private func lines(_ starts: [Double] = [10.3, 14.3]) -> [WordTimedLine] {
        zip(texts, starts).map { WordTimedLine(text: $0.0, start: $0.1, end: $0.1 + 3, words: []) }
    }
    private func heard(_ text: String, at start: Double, confidence: Double = 0.9) -> [RecognizedVocalWord] {
        text.split(separator: " ").enumerated().map { RecognizedVocalWord(text: String($0.element), position: start + Double($0.offset) * 0.3, duration: 0.25, confidence: confidence) }
    }
    func testActualPhrasesMeasurePositiveAndNegativeOffsetsWithoutChangingSourceTimes() {
        let source = lines(), reference = VocalReference(lines: source, wordTiming: false)
        var tracker = VocalAlignmentTracker()
        let anchors = reference.anchors(in: heard(texts[0], at: 10) + heard(texts[1], at: 14))
        XCTAssertEqual(anchors.count, 2)
        XCTAssertEqual(tracker.ingest(anchors, currentPosition: 17)!, 0.3, accuracy: 0.02)
        XCTAssertEqual(source.map(\.start), [10.3, 14.3])
        tracker.reset()
        let late = reference.anchors(in: heard(texts[0], at: 10.6) + heard(texts[1], at: 14.6))
        XCTAssertEqual(tracker.ingest(late, currentPosition: 18)!, -0.3, accuracy: 0.02)
    }
    func testSilenceWrongWordsWeakRecognitionAndSinglePhraseCannotCalibrate() {
        let reference = VocalReference(lines: lines(), wordTiming: false)
        XCTAssertTrue(reference.anchors(in: []).isEmpty)
        XCTAssertTrue(reference.anchors(in: heard("Completely different spoken words here", at: 10)).isEmpty)
        XCTAssertTrue(reference.anchors(in: heard(texts[0], at: 10, confidence: 0.2)).isEmpty)
        var tracker = VocalAlignmentTracker()
        XCTAssertNil(tracker.ingest(reference.anchors(in: heard(texts[0], at: 10)), currentPosition: 13))
        XCTAssertNil(tracker.adjustment)
    }
    func testRepeatedChorusNeedsUnambiguousTimingAndCannotChooseArbitraryVerse() {
        let repeated = [WordTimedLine(text: texts[0], start: 10.3, end: 13, words: []), WordTimedLine(text: texts[0], start: 15.3, end: 18, words: [])]
        let reference = VocalReference(lines: repeated, wordTiming: false)
        XCTAssertTrue(reference.anchors(in: heard(texts[0], at: 10)).isEmpty)
        let tracked = reference.anchors(in: heard(texts[0], at: 10), near: 0.3)
        XCTAssertEqual(tracked.count, 1); XCTAssertEqual(tracked.first!.reference, 10.3)
    }
    func testPartialHypothesisDuplicatesCannotBecomeIndependentEvidence() {
        let reference = VocalReference(lines: lines(), wordTiming: false)
        let first = reference.anchors(in: heard(texts[0], at: 10))
        var tracker = VocalAlignmentTracker()
        for _ in 0..<10 { XCTAssertNil(tracker.ingest(first, currentPosition: 13)) }
        let second = reference.anchors(in: heard(texts[1], at: 14))
        XCTAssertNotNil(tracker.ingest(second, currentPosition: 17))
        XCTAssertEqual(tracker.evidenceCount, 2)
        XCTAssertNil(tracker.ingest(first + second, currentPosition: 17))
        tracker.reset(); XCTAssertNil(tracker.adjustment)
    }
    func testMissingWordTimesOnlyPermitLineStartAndFarOffsetsAreRejected() {
        let reference = VocalReference(lines: lines(), wordTiming: false)
        XCTAssertTrue(reference.anchors(in: heard("gün yine sana döneceğim", at: 10)).isEmpty)
        XCTAssertTrue(reference.anchors(in: heard(texts[0], at: 100)).isEmpty)
    }
    func testRealWordTimesPermitMidLinePhraseButEstimatedTimesDoNot() {
        let words = "Bir gün yine sana döneceğim inan bana".split(separator: " ").enumerated().map {
            LyricWord(text: String($0.element), start: 10 + Double($0.offset) * 0.3, end: 10.3 + Double($0.offset) * 0.3, estimated: false)
        }
        let line = WordTimedLine(text: words.map(\.text).joined(separator: " "), start: 10, end: 15, words: words)
        let observations = heard("yine sana döneceğim inan bana", at: 10.3)
        let anchors = VocalReference(lines: [line], wordTiming: true).anchors(in: observations)
        XCTAssertFalse(anchors.isEmpty); XCTAssertEqual(anchors.first!.adjustment, 0.3, accuracy: 0.0001)
        XCTAssertTrue(VocalReference(lines: [line], wordTiming: false).anchors(in: observations).isEmpty)
        let estimated = WordTimedLine(text: line.text, start: 10, end: 15, words: words.map { LyricWord(text: $0.text, start: $0.start, end: $0.end, estimated: true) })
        XCTAssertTrue(VocalReference(lines: [estimated], wordTiming: true).anchors(in: observations).isEmpty)
    }
    func testColloquialSpellingAndOneRecognitionLetterStillRequireAFullCoherentPhrase() {
        let line = WordTimedLine(text: "İçimde bi' kıpırtı var hayrola", start: 32.15, end: 36, words: [])
        let reference = VocalReference(lines: [line], wordTiming: false)
        let good = reference.anchors(in: heard("İçimde bir kıpırdı var hayrola", at: 32))
        XCTAssertEqual(good.count, 1); XCTAssertEqual(good.first!.adjustment, 0.15, accuracy: 0.001)
        XCTAssertTrue(reference.anchors(in: heard("İçimde bir araba var hayrola", at: 32)).isEmpty)
        XCTAssertTrue(reference.anchors(in: heard("İçimde bir kıpırdı var hayrola", at: 32, confidence: 0.6)).isEmpty)
    }
    func testZeroDurationConnectorDoesNotInvalidateARealPhraseOnset() {
        let reference = VocalReference(lines: lines(), wordTiming: false)
        var words = heard(texts[0], at: 10)
        words[1].duration = 0
        XCTAssertEqual(reference.anchors(in: words).count, 1)
        words[0].duration = 0
        XCTAssertTrue(reference.anchors(in: words).isEmpty)
    }

    func testLargeAdvanceNeedsSeparatedOnsetsAndFreshEvidence() {
        var tracker = VocalAlignmentTracker()
        func early(_ t: Double) -> VocalAnchor { VocalAnchor(reference: t + 0.67, heard: t, words: 5) }
        let pair = [early(1), early(5)]
        XCTAssertNil(tracker.ingest(pair, currentPosition: 6))
        XCTAssertNil(tracker.ingest(pair + [early(5.2), early(5.4)], currentPosition: 7))
        XCTAssertNil(tracker.adjustment)
        XCTAssertEqual(tracker.ingest([early(9)], currentPosition: 10) ?? -1, 0.68, accuracy: 0.001)
        let outlier = VocalAnchor(reference: 12, heard: 12, words: 4)
        XCTAssertNil(tracker.ingest([outlier], currentPosition: 14))
        XCTAssertEqual(tracker.adjustment ?? -1, 0.68, accuracy: 0.001)
    }

    func testNewVerseRemovesStaleLeadAtFirstEightSecondCheck() {
        var tracker = VocalAlignmentTracker()
        let before = [1.0, 4, 7, 10, 13].map { VocalAnchor(reference: $0 + 0.66, heard: $0, words: 4) }
        XCTAssertEqual(tracker.ingest(before, currentPosition: 15) ?? -1, 0.66, accuracy: 0.001)
        let next = [16.0, 20].map { VocalAnchor(reference: $0, heard: $0, words: 4) }
        XCTAssertEqual(tracker.ingest(before + next, currentPosition: 23) ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(tracker.evidenceCount, 2)
        XCTAssertNil(tracker.ingest(before + next, currentPosition: 24))
        XCTAssertEqual(tracker.adjustment, 0)
    }

    func testEarlyLyricsCanMoveBackWithoutWaitingForThirdPhrase() {
        let reference = VocalReference(lines: lines([9.34, 13.34]), wordTiming: false)
        let observations = heard(texts[0], at: 10) + heard(texts[1], at: 14)
        var tracker = VocalAlignmentTracker()
        XCTAssertEqual(tracker.ingest(reference.anchors(in: observations), currentPosition: 17) ?? 0, -0.66, accuracy: 0.001)
    }

    func testShortLinesAndTruncatedStrongOnsetsCanCorroborate() {
        let source = ["Short line", "Then another test begins now", "Longer sample for this fixture"]
        let lines = zip(source, [10.0, 11.2, 15]).map {
            WordTimedLine(text: $0.0, start: $0.1, end: $0.1 + 1, words: [])
        }
        let ref = VocalReference(lines: lines, wordTiming: false)
        let words = heard("Short line", at: 10.6) + heard("Then another test", at: 11.8) +
                    heard("Longer sample for this", at: 15.6)
        let anchors = ref.anchors(in: words)
        XCTAssertEqual(anchors.map(\.reference), [10, 15])
        var tracker = VocalAlignmentTracker()
        XCTAssertEqual(tracker.ingest(anchors, currentPosition: 18) ?? 0, -0.6, accuracy: 0.01)
        XCTAssertTrue(ref.anchors(in: heard("Longer sample for this", at: 15.6, confidence: 0.5)).isEmpty)
        XCTAssertTrue(ref.anchors(in: heard("Longer sample for", at: 15.6)).isEmpty)
    }

    func testAmbiguityNeedsAnIndependentNeighbor() {
        let repeated = lines([10, 14])[0]
        let reference = VocalReference(lines: [repeated, lines([14, 19])[0], lines([14, 19])[1]], wordTiming: false)
        let chorus = heard(texts[0], at: 14.5)
        XCTAssertTrue(reference.anchors(in: chorus).isEmpty)
        let result = reference.match(in: chorus + heard(texts[1], at: 19.5))
        XCTAssertEqual(result.anchors.map(\.reference).sorted(), [14, 19])
        XCTAssertEqual(result.ambiguousMatches, 0)
        XCTAssertEqual(reference.match(in: chorus + heard(texts[1], at: 17)).ambiguousMatches, 1)
    }

    func testOnlyEstimatedLinesCanRecoverLargeDriftWithThreeIndependentStarts() {
        let samples = ["example red blue green", "second phrase in test", "third example of drift"]
        let source = samples.enumerated().map { i, text in
            WordTimedLine(text: text, start: Double(i * 4 + 10), end: Double(i * 4 + 13), words: [])
        }
        let words = samples.enumerated().flatMap { heard($0.element, at: Double($0.offset * 4 + 24)) }
        let reference = VocalReference(lines: source, wordTiming: false, estimatedLines: true)
        let anchors = reference.anchors(in: words)
        XCTAssertEqual(anchors.count, 3)
        XCTAssertTrue(VocalReference(lines: source, wordTiming: false).anchors(in: words).isEmpty)
        var tracker = VocalAlignmentTracker()
        XCTAssertNil(tracker.ingest(anchors, currentPosition: 35))
        XCTAssertNil(tracker.ingest(Array(anchors.prefix(2)), currentPosition: 35, estimatedLines: true))
        XCTAssertEqual(tracker.ingest(anchors, currentPosition: 35, estimatedLines: true), -14)
    }
}
