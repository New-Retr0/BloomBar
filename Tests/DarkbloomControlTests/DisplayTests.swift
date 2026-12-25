import XCTest
import DarkbloomKit
@testable import DarkbloomControl

final class DisplayTests: XCTestCase {
    func testCurrencyAndHover() {
        for (input, cents, full) in [(0.0009, "$0.00", "$0.0009"), (358.0, "$358.00", "$358.00"),
                                     (0.015, "$0.02", "$0.015"), (0.00000012, "$0.00", "$0.00000012"),
                                     (6.289469, "$6.29", "$6.289469"), (0.0, "$0.00", "$0.00")] {
            XCTAssertEqual(Fmt.usd(input), cents)
            XCTAssertEqual(Fmt.fullUSD(input), full)
        }
        XCTAssertEqual(Fmt.usd(nil), Fmt.dash)
        XCTAssertEqual(Fmt.fullUSD(.nan), Fmt.dash)
    }

    func testModelGroupingAndActivity() {
        var model = ModelCatalogEntry(id: ModelKey.oss.modelID, minRAMGB: 24)
        XCTAssertEqual(ModelGroup.group(for: model, memoryGB: 16), .incompatible)
        XCTAssertEqual(ModelGroup.group(for: model, memoryGB: 64), .available)
        XCTAssertEqual(ModelGroup.group(for: ModelCatalogEntry(id: "other"), memoryGB: 64), .downloadOnly)
        model.isLocal = true
        XCTAssertEqual(ModelGroup.group(for: model, memoryGB: 64), .onMac)
        var snapshot = ProviderSnapshot()
        XCTAssertEqual(ModelGroup.activity(model, snapshot: snapshot), "Not running")
        snapshot.running = true
        snapshot.state.fresh = true
        snapshot.state.pidMatches = true
        snapshot.readyToServe = true
        XCTAssertEqual(ModelGroup.activity(model, snapshot: snapshot), "Not loaded")
        model.isWarm = true
        XCTAssertEqual(ModelGroup.activity(model, snapshot: snapshot), "Ready · idle")
        snapshot.inferenceActive = true
        snapshot.currentModel = ModelKey.gemma.modelID
        XCTAssertEqual(ModelGroup.activity(model, snapshot: snapshot), "Loaded")
        snapshot.currentModel = model.id
        XCTAssertEqual(ModelGroup.activity(model, snapshot: snapshot), "Serving request")
        snapshot.state.fresh = false
        XCTAssertEqual(ModelGroup.activity(model, snapshot: snapshot), "Status unknown")
    }

    @MainActor func testCatalogRefreshTiming() {
        let now = Date()
        XCTAssertFalse(ModelsStore.refreshDue(lastAttempt: nil, captured: now.addingTimeInterval(-899), now: now))
        XCTAssertTrue(ModelsStore.refreshDue(lastAttempt: nil, captured: now.addingTimeInterval(-900), now: now))
        XCTAssertFalse(ModelsStore.refreshDue(lastAttempt: now, captured: nil, now: now))
        XCTAssertTrue(ModelsStore.refreshDue(lastAttempt: nil, captured: nil, now: now))
    }

    @MainActor func testMenuCardPersistsIndependentlyOfStatusItem() {
        let name = "dev.darkbloom.control.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = Preferences(defaults: defaults)
        XCTAssertEqual(prefs.menuCard, .automatic)
        XCTAssertTrue(prefs.menuCard.showsTokens(usd: nil))
        XCTAssertFalse(prefs.menuCard.showsTokens(usd: 0))
        XCTAssertFalse(Preferences.MenuCard.estimate.showsTokens(usd: nil))
        XCTAssertTrue(Preferences.MenuCard.tokens.showsTokens(usd: 1.25))
        prefs.menuBarDisplay = .iconAndGPU
        for mode in Preferences.MenuCard.allCases {
            prefs.menuCard = mode
            let restored = Preferences(defaults: defaults)
            XCTAssertEqual(restored.menuCard, mode)
            XCTAssertEqual(restored.menuBarDisplay, .iconAndGPU)
        }
    }

    @MainActor func testMenuDisplayAndSnowPersist() {
        let name = "dev.darkbloom.control.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = Preferences(defaults: defaults)
        XCTAssertFalse(prefs.christmasSnow)
        XCTAssertEqual(prefs.menuBarDisplay, .iconOnly)
        prefs.christmasSnow = true
        for mode in Preferences.MenuBarDisplay.allCases {
            prefs.menuBarDisplay = mode
            let restored = Preferences(defaults: defaults)
            XCTAssertEqual(restored.menuBarDisplay, mode)
            XCTAssertTrue(restored.christmasSnow)
        }
    }
}
