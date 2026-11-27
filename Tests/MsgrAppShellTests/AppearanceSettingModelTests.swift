import Foundation
@testable import MsgrAppShell
import MsgrDesign
import XCTest

/// MSGR-25.1-IOS: the Appearance choice is read from the device's store at launch (nothing saved, or a value no
/// choice spells, is System for fresh and existing installs alike), and selecting one saves it and changes the
/// model's choice at once — the value the shell's root resolves through `MsgrAppearance.resolvedScheme(for:)`.
final class AppearanceSettingModelTests: XCTestCase {
    private var suiteName = ""
    private var directory = URL(fileURLWithPath: "/")

    override func setUp() {
        suiteName = "msgr-appearance-tests-\(UUID().uuidString)"
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("msgr-appearance-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    func testLaunchReadsAStoredChoice() {
        let store = DefaultsAppearanceMemo(suiteName: suiteName)
        store.write(.light)
        XCTAssertEqual(ShellView.launchAppearanceChoice(reading: store), .light)
        XCTAssertEqual(MsgrAppearance.resolvedScheme(for: ShellView.launchAppearanceChoice(reading: store)), .light)
        store.write(.dark)
        XCTAssertEqual(ShellView.launchAppearanceChoice(reading: store), .dark)
    }

    func testNothingSavedOrNoStoreIsSystem() {
        XCTAssertEqual(ShellView.launchAppearanceChoice(reading: DefaultsAppearanceMemo(suiteName: suiteName)), .system)
        XCTAssertEqual(ShellView.launchAppearanceChoice(reading: FileAppearanceMemo(directory: directory)), .system)
        XCTAssertEqual(ShellView.launchAppearanceChoice(reading: nil), .system)
        XCTAssertNil(MsgrAppearance.resolvedScheme(for: ShellView.launchAppearanceChoice(reading: nil)))
    }

    func testAValueNoChoiceSpellsIsSystem() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set("sepia", forKey: DefaultsAppearanceMemo.key)
        XCTAssertEqual(ShellView.launchAppearanceChoice(reading: DefaultsAppearanceMemo(suiteName: suiteName)), .system)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("Dark".utf8).write(to: directory.appendingPathComponent("appearance-choice"))
        XCTAssertEqual(ShellView.launchAppearanceChoice(reading: FileAppearanceMemo(directory: directory)), .system)
    }

    @MainActor
    func testSelectSavesTheChoiceAndChangesItAtOnce() {
        let store = FileAppearanceMemo(directory: directory)
        let model = AppearanceSettingModel(store: store)
        XCTAssertEqual(model.choice, .system)

        model.select(.dark)
        XCTAssertEqual(model.choice, .dark)
        XCTAssertEqual(store.read(), .dark)
        XCTAssertEqual(AppearanceSettingModel(store: store).choice, .dark, "a relaunch did not restore the choice")

        model.select(.system)
        XCTAssertEqual(store.read(), .system)
        XCTAssertNil(MsgrAppearance.resolvedScheme(for: AppearanceSettingModel(store: store).choice))
    }

    @MainActor
    func testWithoutAStoreTheChoiceLastsTheSession() {
        let model = AppearanceSettingModel(store: nil)
        model.select(.light)
        XCTAssertEqual(model.choice, .light)
        XCTAssertEqual(AppearanceSettingModel(store: nil).choice, .system)
    }
}
