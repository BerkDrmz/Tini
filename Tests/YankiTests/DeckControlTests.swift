import XCTest
import YankiCore
@testable import Yanki

@MainActor final class DeckControlTests: XCTestCase {
    func testTargetsStayInsideDeckAndDoNotOverlap() async {
        for width in [128.0, 223, 357, 694] {
            let size = CGSize(width: 1.6076 * width, height: 0.78 * width)
            let deck = DeckControl.lockDeck(in: size)
            let targets = DeckControl.allCases.map { $0.frame(in: deck) }
            for (index, target) in targets.enumerated() {
                XCTAssertTrue(deck.contains(target))
                XCTAssertTrue(targets.dropFirst(index + 1).allSatisfy { !$0.intersects(target) })
            }
            for (control, x, y) in [(DeckControl.power, 1166.0, 930.0), (.restart, 165, 1005), (.speed, 1267, 939)] {
                XCTAssertTrue(control.frame(in: deck).contains(CGPoint(
                    x: deck.minX + width * x / 1419, y: deck.minY + deck.height * y / 1108)))
            }
        }
    }

    func testTransportAndVisualSpeedAreIndependent() async {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "vinylPeriod")
        defer {
            if let original { defaults.set(original, forKey: "vinylPeriod") }
            else { defaults.removeObject(forKey: "vinylPeriod") }
        }
        let model = AppModel(pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        var commands = [MusicService.Command]()
        func press(_ control: DeckControl) { control.perform(on: model) { commands.append($0) } }
        press(.power); press(.restart)
        XCTAssertTrue(commands.isEmpty)
        let song = Track(id: "deck", title: "Prova", artist: "", album: "", duration: 120, position: 58, playing: true, source: .spotify)
        model.loadFixture(track: song, artwork: nil, lyrics: [])
        press(.power); press(.restart)
        guard commands.count == 2, case .toggle = commands[0], case .seek(let time) = commands[1] else {
            return XCTFail("Unexpected transport commands")
        }
        XCTAssertEqual(time, 0)
        model.vinylPeriod = 1.8
        for expected in [60.0 / 45, 60.0 / 78, 6, 3.6, 1.8] {
            press(.speed)
            XCTAssertEqual(model.vinylPeriod, expected, accuracy: 0.00001)
        }
        XCTAssertEqual(commands.count, 2)
        XCTAssertEqual(model.sceneMode, .record)
    }
}
