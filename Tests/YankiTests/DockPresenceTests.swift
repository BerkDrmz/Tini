import XCTest
import AppKit
@testable import Yanki

@MainActor final class DockPresenceTests: XCTestCase {
    func testDockPreferenceMapsToActivationPolicy() {
        XCTAssertEqual(DockPresence.policy(showInDock: true), .regular)
        // Dock'ta gizliyken menü çubuğu uygulaması gibi davranır (pencere açabilir, Dock/⌘Tab'da yok).
        XCTAssertEqual(DockPresence.policy(showInDock: false), .accessory)
    }

    func testDockPreferenceDefaultsToShownAndPersists() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: DockPresence.key)
        defer { if let previous { defaults.set(previous, forKey: DockPresence.key) } else { defaults.removeObject(forKey: DockPresence.key) } }

        defaults.removeObject(forKey: DockPresence.key)
        let model = AppModel(startPolling: false)
        XCTAssertTrue(model.showInDock, "mevcut kullanıcılar için varsayılan değişmemeli")
        model.showInDock = false
        XCTAssertEqual(defaults.object(forKey: DockPresence.key) as? Bool, false)
        XCTAssertFalse(AppModel(startPolling: false).showInDock, "tercih yeniden açılışta korunmalı")
    }
}
