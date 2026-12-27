import XCTest
import YankiCore
@testable import Yanki

@MainActor final class RecordAppearanceTests: XCTestCase {
    func testSelectedPresentationAndSizePersistAndReturnFromCover() {
        let defaults = UserDefaults.standard
        let oldStyle = defaults.object(forKey: "recordPresentation"), oldSize = defaults.object(forKey: "recordSize")
        defer {
            if let oldStyle { defaults.set(oldStyle, forKey: "recordPresentation") } else { defaults.removeObject(forKey: "recordPresentation") }
            if let oldSize { defaults.set(oldSize, forKey: "recordSize") } else { defaults.removeObject(forKey: "recordSize") }
        }
        let model = AppModel(pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
        for style in RecordPresentation.allCases {
            model.recordPresentation = style; model.recordSize = 1.4; model.sceneMode = .cover
            model.selectRecord()
            XCTAssertEqual(model.sceneMode, .record)
            XCTAssertEqual(model.recordPresentation, style)
            let restored = AppModel(pulseProfiles: PulseProfileService(lookupEnabled: false), startPolling: false)
            XCTAssertEqual(restored.recordPresentation, style); XCTAssertEqual(restored.recordSize, 1.4)
            let drawn = model.lockLayout(in: CGSize(width: 1710, height: 1107))
            XCTAssertEqual(drawn.recordPresentation, style)
            XCTAssertTrue(drawn.isInteractive(CGPoint(x: drawn.recordControl.midX, y: drawn.recordControl.midY)))
        }
    }
}
