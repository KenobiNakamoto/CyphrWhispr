import AppKit
import XCTest
@testable import CyphrWhispr

final class SolarFluxTests: XCTestCase {
    @MainActor func testSavedSettingsDestinations() {
        let tabs = SettingsView.Tab.allCases
        XCTAssertEqual(tabs.map(\.title), [
            "Dictation", "Pill", "Models", "Text cleanup", "Files", "History", "General", "About"
        ])
        XCTAssertEqual(SettingsView.Tab(rawValue: "Customization"), .customization)
        XCTAssertEqual(SettingsView.Tab(rawValue: "Shortcut"), .shortcut)
        XCTAssertEqual(SettingsView.Tab(rawValue: "Transcribe"), .transcribe)
        XCTAssertEqual(SettingsView.Tab(rawValue: "Polish"), .polish)
    }

    @MainActor func testQuickControlsAndCommands() throws {
        let controller = StatusItemController()
        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)
        let prefs = PreferencesStore.shared
        for (title, value) in [("Activation", prefs.activationMode.displayName),
                               ("Pill size", prefs.pillSize.rawValue.capitalized),
                               ("Model", prefs.activeModelName), ("Language", prefs.dictationLanguageName)] {
            let item = try XCTUnwrap(menu.item(withTitle: title))
            XCTAssertEqual(item.representedObject as? String, value)
            XCTAssertFalse(try XCTUnwrap(item.submenu).items.isEmpty)
        }
        for key in ["o", ",", "q"] {
            let item = try XCTUnwrap(menu.items.first { $0.keyEquivalent == key })
            XCTAssertTrue(item.target === controller)
            XCTAssertTrue(item.isEnabled)
        }
        XCTAssertEqual(menu.item(withTitle: "Copy last transcript")?.isEnabled,
                       LastTranscriptStore.shared.lastTranscript != nil)
    }

    @MainActor func testRecordingAndFinishingRemainDistinctAndCancellable() {
        let controller = StatusItemController()
        let menu = NSMenu()
        for (state, label) in [(AppState.streaming, "Listening"), (.finalizing, "Finishing")] {
            controller.update(for: state)
            controller.menuNeedsUpdate(menu)
            XCTAssertEqual(menu.items.first?.title, label)
            XCTAssertNotNil(menu.item(withTitle: "Cancel dictation"))
        }
        controller.update(for: .idle)
        controller.menuNeedsUpdate(menu)
        XCTAssertNil(menu.item(withTitle: "Cancel dictation"))
    }

    @MainActor func testSolarResourcesAndSilhouette() {
        XCTAssertNotNil(NSImage(named: "SolarHorizon"))
        XCTAssertNotNil(NSImage(named: "AppIcon"))
        let path = SolarMark().path(in: CGRect(x: 0, y: 0, width: 100, height: 50))
        XCTAssertTrue(path.contains(CGPoint(x: 25, y: 12)))
        XCTAssertTrue(path.contains(CGPoint(x: 74, y: 10)))
        XCTAssertTrue(path.contains(CGPoint(x: 74, y: 40)))
        XCTAssertFalse(path.contains(CGPoint(x: 74, y: 25)))
    }
}
