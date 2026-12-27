import XCTest
@testable import YankiCore

final class EstimatedWordTimingTests: XCTestCase {
    private let lyrics = [
        TimedLyric(time: 10, text: "She hit it from the back, louder than two sold out nights"),
        TimedLyric(time: 17, text: "I think she fell in love"),
        TimedLyric(time: 40, text: "♪"),
    ]

    func testEveryWordIsMarkedEstimatedAndOrdered() {
        let lines = EstimatedWordTiming.lines(lyrics, duration: 200)
        XCTAssertEqual(lines.count, 3)
        let words = lines.flatMap(\.words)
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(words.allSatisfy(\.estimated), "tahmini kelimeler gerçek diye işaretlenmemeli")
        for line in lines {
            XCTAssertEqual(line.words.first?.start, line.start)
            for pair in zip(line.words, line.words.dropFirst()) { XCTAssertLessThanOrEqual(pair.0.start, pair.1.start) }
            XCTAssertTrue(line.words.allSatisfy { $0.start >= line.start && $0.start < line.end })
        }
        // Parsed timing quality must never claim real word sync for estimated words.
        XCTAssertEqual(ParsedWordLyrics(wordLines: lines).timingQuality, .lineOnly)
    }

    func testLongGapDoesNotStretchWordsAcrossInstrumental() {
        let lines = EstimatedWordTiming.lines(lyrics, duration: 200)
        // "I think she fell in love" 23 sn'lik pencereye yayılmaz; kelimeler ilk birkaç saniyede biter.
        let second = lines[1]
        XCTAssertLessThan(second.words.last!.start - second.start, 4)
        // Son kelime bir sonraki satıra kadar etkin kalır (uzun tutulur → vurgulu).
        XCTAssertEqual(second.words.last!.end, second.end)
    }

    func testPunctuationAndSyllablesLengthenWords() {
        XCTAssertGreaterThan(EstimatedWordTiming.weight("back,"), EstimatedWordTiming.weight("back"))
        XCTAssertGreaterThan(EstimatedWordTiming.weight("dışarıdan"), EstimatedWordTiming.weight("sen"))
    }
}

final class ConstellationPlannerTests: XCTestCase {
    private func lines() -> [WordTimedLine] {
        EstimatedWordTiming.lines([
            TimedLyric(time: 0, text: "Turn the lights down low"),
            TimedLyric(time: 3, text: "Let the needle find the song"),
            TimedLyric(time: 6, text: "Every word arrives on time"),
            TimedLyric(time: 9, text: "She hit it from the back, louder than two sold out nights"),
        ], duration: 30)
    }

    func testGroupsResetWhenNextLineDoesNotFit() {
        let groups = ConstellationPlanner.plan(lines: lines(), aspect: 3, spread: 0.35, seed: 1)
        // İlk üç satır (16 kelime) bir arada; 12 kelimelik dördüncü satır sığmaz → yeni takımyıldız.
        XCTAssertEqual(groups.map(\.stars.count), [16, 12])
        XCTAssertTrue(groups.allSatisfy { $0.stars.count <= ConstellationPlanner.maxStars })
    }

    func testDeterministicAndInsideStage() {
        let a = ConstellationPlanner.plan(lines: lines(), aspect: 3, spread: 0.35, seed: 42)
        let b = ConstellationPlanner.plan(lines: lines(), aspect: 3, spread: 0.35, seed: 42)
        XCTAssertEqual(a, b, "aynı şarkı her açılışta aynı şekli çizmeli")
        for spread in [0.0, 0.35, 1.0] {
            for star in ConstellationPlanner.plan(lines: lines(), aspect: 3, spread: spread, seed: 7).flatMap(\.stars) {
                XCTAssertTrue((0.05...0.95).contains(star.point.x), "x \(star.point.x)")
                XCTAssertTrue((0.05...0.9).contains(star.point.y), "y \(star.point.y)")
            }
        }
    }

    func testStarsLinkToPreviousAndStayApart() {
        for group in ConstellationPlanner.plan(lines: lines(), aspect: 3, spread: 0.35, seed: 9) {
            for (index, star) in group.stars.enumerated() {
                if index > 0 { XCTAssertTrue(star.links.contains(index - 1)) }
                XCTAssertTrue(star.links.allSatisfy { $0 < index })
                XCTAssertLessThanOrEqual(star.links.count, 2)
            }
            let points = group.stars.map { CGPoint(x: $0.point.x * 3, y: $0.point.y) }
            var closest = Double.infinity
            for i in points.indices { for j in points.indices where j > i { closest = min(closest, Double(hypot(points[i].x - points[j].x, points[i].y - points[j].y))) } }
            XCTAssertGreaterThan(closest, 0.05, "yıldızlar üst üste binmemeli")
        }
    }

    func testLineEndWordsAreEmphasised() {
        let groups = ConstellationPlanner.plan(lines: lines(), aspect: 3, spread: 0.35, seed: 3)
        let stars = groups.flatMap(\.stars)
        XCTAssertEqual(stars.first { $0.text == "low" }?.emphasis, 2)
        XCTAssertEqual(stars.first { $0.text == "the" }?.emphasis, 0)
    }

    func testSettledStarsAndFrozenFrames() {
        let group = ConstellationPlanner.plan(lines: lines(), aspect: 3, spread: 0.35, seed: 3)[0]
        let starts = group.stars.map(\.start)
        // Etkin yıldız ve geçişi süren yıldızlar durağan katmana girmez.
        XCTAssertEqual(ConstellationPlanner.settledCount(in: group, at: starts[0]), 0)
        XCTAssertEqual(ConstellationPlanner.settledCount(in: group, at: starts[1] + 0.05), 0, "önceki kelimenin küçülmesi sürüyor")
        let later = starts[3] + 0.2
        let settled = ConstellationPlanner.settledCount(in: group, at: later)
        XCTAssertLessThan(settled, 4)
        for i in 0..<settled { XCTAssertGreaterThanOrEqual(later - starts[i], 0.3); XCTAssertGreaterThanOrEqual(later - starts[i + 1], 0.15) }
        // Hareket bitince zaman donar: aynı kelime sürerken çizim tekrarlanmaz.
        let groups = ConstellationPlanner.plan(lines: lines(), aspect: 3, spread: 0.35, seed: 3)
        let a = ConstellationPlanner.frameTime(in: groups, at: starts[0] + 0.7), b = ConstellationPlanner.frameTime(in: groups, at: starts[0] + 0.71)
        if starts[1] > starts[0] + 0.71 { XCTAssertEqual(a, b) }
        XCTAssertEqual(ConstellationPlanner.frameTime(in: groups, at: starts[0] + 0.1), starts[0] + 0.1, accuracy: 1e-9)
        XCTAssertEqual(ConstellationPlanner.frameTime(in: groups, at: -5), -1)
    }

    func testGroupLookup() {
        let groups = ConstellationPlanner.plan(lines: lines(), aspect: 3, spread: 0.35, seed: 3)
        XCTAssertEqual(ConstellationPlanner.groupIndex(in: groups, at: -1), -1)
        XCTAssertEqual(ConstellationPlanner.groupIndex(in: groups, at: 0.5), 0)
        XCTAssertEqual(ConstellationPlanner.groupIndex(in: groups, at: 9.01), 1)
    }
}

final class FullScreenWordsLayoutTests: XCTestCase {
    func testWordsAvoidClockAndPasswordOnCommonScreens() {
        for size in [CGSize(width: 1710, height: 1107), CGSize(width: 1512, height: 982), CGSize(width: 1920, height: 1080), CGSize(width: 2560, height: 1440), CGSize(width: 1280, height: 800)] {
            let layout = LockSceneLayout(screen: size, mode: .lyrics, fullScreenWords: true)
            XCTAssertTrue(layout.fullScreenWords)
            XCTAssertTrue(layout.staysClearOfSystemUI, "\(size)")
            // Sözlere tıklamak plağa döner; alanın dışı kilit ekranına geçer.
            XCTAssertTrue(layout.isInteractive(CGPoint(x: size.width / 2, y: size.height / 2)))
            XCTAssertFalse(layout.isInteractive(CGPoint(x: size.width / 2, y: size.height * 0.9)))
            XCTAssertFalse(layout.isInteractive(CGPoint(x: size.width / 2, y: size.height * 0.15)))
        }
        // Yıldızsız kelime stilleri: kapak solda kalır, sözler kapağın sağındaki geniş alanda.
        for size in [CGSize(width: 1710, height: 1107), CGSize(width: 1920, height: 1080), CGSize(width: 1280, height: 800), CGSize(width: 2560, height: 1440)] {
            let wide = LockSceneLayout(screen: size, mode: .lyrics, wideLyrics: true)
            let column = LockSceneLayout(screen: size, mode: .lyrics)
            XCTAssertFalse(wide.fullScreenWords)
            XCTAssertEqual(wide.cover, column.cover)
            XCTAssertGreaterThan(wide.lyrics.minX, wide.cover.maxX, "\(size)")
            XCTAssertGreaterThan(wide.lyrics.width, column.lyrics.width)
            XCTAssertLessThanOrEqual(wide.lyrics.maxX, size.width * 0.924, "oynatıcı bandının kenar payı")
            XCTAssertTrue(wide.staysClearOfSystemUI, "\(size)")
        }
        // Satır stili ve diğer görünümler eskisi gibi kalır.
        XCTAssertFalse(LockSceneLayout(screen: CGSize(width: 1710, height: 1107), mode: .cover, fullScreenWords: true).fullScreenWords)
        XCTAssertFalse(LockSceneLayout(screen: CGSize(width: 1710, height: 1107), mode: .lyrics).fullScreenWords)
    }
}

final class WordEventClockTests: XCTestCase {
    private let lines = [
        WordTimedLine(text: "bir iki", start: 10, end: 12, words: [
            LyricWord(text: "bir", start: 10, end: 10.6, estimated: true), LyricWord(text: "iki", start: 10.6, end: 12, estimated: true)]),
        WordTimedLine(text: "üç", start: 20, end: 22, words: [LyricWord(text: "üç", start: 20.3, end: 22, estimated: false)]),
    ]

    func testEventsAreSortedUniqueLineAndWordStarts() {
        XCTAssertEqual(WordEventClock.events(in: lines), [10, 10.6, 20, 20.3])
    }

    func testRunsAtFrameRateOnlyWhileStarsMove() {
        let events = WordEventClock.events(in: lines)
        // Kelime belirdikten sonra hareket bitene kadar (0,5 sn + pay) saniyede 30 kare.
        XCTAssertEqual(WordEventClock.delay(after: 10.0, events: events), WordEventClock.frame)
        XCTAssertEqual(WordEventClock.delay(after: 11.0, events: events), WordEventClock.frame)
        // Takımyıldız durunca bir sonraki olaydan biraz öncesine kadar uyur, ama en çok 1 sn.
        XCTAssertEqual(WordEventClock.delay(after: 11.2, events: events), WordEventClock.maxWait)
        XCTAssertEqual(WordEventClock.delay(after: 19.5, events: events), 20 - WordEventClock.margin - 19.5, accuracy: 1e-9)
        // Olaya çok yakınken kare hızına geçer; olayı kaçırmaz.
        XCTAssertEqual(WordEventClock.delay(after: 19.96, events: events), WordEventClock.frame)
        // İlk satırdan önce ve son kelimeden sonra.
        XCTAssertEqual(WordEventClock.delay(after: 9.4, events: events), 10 - WordEventClock.margin - 9.4, accuracy: 1e-9)
        XCTAssertEqual(WordEventClock.delay(after: 40, events: events), WordEventClock.maxWait)
        XCTAssertEqual(WordEventClock.delay(after: .nan, events: events), WordEventClock.maxWait)
        XCTAssertEqual(WordEventClock.delay(after: 5, events: []), WordEventClock.maxWait)
    }

    func testNeverSkipsAnEventWhenFollowed() {
        // Çizelgeyi baştan sona yürüt: her olaydan sonraki ilk kare olaydan en geç bir kare sonra gelir.
        let events = WordEventClock.events(in: lines)
        var time = 0.0, frames: [Double] = []
        while time < 30 { frames.append(time); time += WordEventClock.delay(after: time, events: events) }
        for event in events {
            let first = try! XCTUnwrap(frames.first { $0 >= event })
            XCTAssertLessThanOrEqual(first - event, WordEventClock.frame + 1e-9, "olay \(event)")
            // Hareket süresince kare aralığı 1/30 sn.
            let during = frames.filter { $0 >= event && $0 <= event + ConstellationPlanner.settleDuration }
            for pair in zip(during, during.dropFirst()) { XCTAssertEqual(pair.1 - pair.0, WordEventClock.frame, accuracy: 1e-9) }
        }
        // Boş zamanda kare sayısı az: 30 sn'de 30 Hz yerine çoğunlukla 1 Hz.
        XCTAssertLessThan(frames.count, 150)
    }
}
