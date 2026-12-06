import XCTest
@testable import MoliShot

final class HotkeyManagerTests: XCTestCase {
    func testClearingDefaultShortcutPersistsAcrossManagerInstances() throws {
        let suiteName = "HotkeyManagerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let manager = HotkeyManager(userDefaults: defaults)
        defer { manager.unregisterAll() }

        let action = HotkeyAction.captureFull
        XCTAssertEqual(manager.combo(for: action), action.defaultCombo)

        manager.setCombo(nil, for: action)

        XCTAssertNil(manager.combo(for: action))
        let reloaded = HotkeyManager(userDefaults: defaults)
        XCTAssertNil(reloaded.combo(for: action))
        XCTAssertEqual(reloaded.combo(for: .captureArea), HotkeyAction.captureArea.defaultCombo)

        manager.setCombo(action.defaultCombo, for: action)
        XCTAssertEqual(reloaded.combo(for: action), action.defaultCombo)
    }

    func testClearingLegacyOCRShortcutKeepsItUnassigned() throws {
        let suiteName = "HotkeyManagerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let manager = HotkeyManager(userDefaults: defaults)
        defer { manager.unregisterAll() }

        let legacyCombo = HotkeyAction.colorPicker.defaultCombo
        defaults.set(legacyCombo.dictionary, forKey: "hotkey.ruler")
        XCTAssertEqual(manager.combo(for: .ocr), legacyCombo)

        manager.setCombo(nil, for: .ocr)

        XCTAssertNil(manager.combo(for: .ocr))
        XCTAssertNil(defaults.object(forKey: "hotkey.ruler"))
    }
}
