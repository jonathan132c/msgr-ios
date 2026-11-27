@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-25.4-IOS: the production launch path resolves its appearance through `MsgrAppearance` from a System
/// default (with nothing saved — MSGR-25.1-IOS's stored choice is pinned by AppearanceSettingModelTests — fresh and
/// upgraded installs start the same), which follows the device — never the forced dark style the shell applied
/// before. The DEBUG probe reports what the app resolved.
final class AppearanceWiringTests: XCTestCase {
    func testLaunchStartsFromSystemAndFollowsTheDevice() {
        let nothingSaved = DefaultsAppearanceMemo(suiteName: "msgr-appearance-wiring-\(UUID().uuidString)")
        XCTAssertEqual(ShellView.launchAppearanceChoice(reading: nothingSaved), .system)
        XCTAssertNil(MsgrAppearance.resolvedScheme(for: ShellView.launchAppearanceChoice(reading: nothingSaved)))
    }

    /// A UI-test launch never reads or writes the real defaults: its store is the pinned throwaway directory's file,
    /// or none at all, so other suites always start with nothing saved.
    func testUITestLaunchStoreIsNeverTheStandardDefaults() throws {
        XCTAssertTrue(ShellView.appearanceStore(arguments: []) is DefaultsAppearanceMemo)

        let uiTest = ["-msgr-ui-test-keychain", "registered"]
        XCTAssertNil(ShellView.appearanceStore(arguments: uiTest), "an unpinned UI-test launch must save nothing")

        let name = "appearance-\(UUID().uuidString)"
        let pinned = try XCTUnwrap(
            ShellView.appearanceStore(arguments: uiTest + [UITestLaunchMode.storeArgument, name]) as? FileAppearanceMemo
        )
        XCTAssertEqual(pinned.directory, UITestLaunchMode.pinnedStoreDirectory(
            arguments: uiTest + [UITestLaunchMode.storeArgument, name]
        ))
    }

    func testAppearanceProbeIsInstalledOnlyWhenAUITestLaunchAsksForIt() {
        let uiTest = ["-msgr-ui-test-keychain", "registered"]
        XCTAssertTrue(UITestAppearanceProbeView.isRequested(arguments: uiTest + [UITestAppearanceProbeView.argument]))
        XCTAssertFalse(UITestAppearanceProbeView.isRequested(arguments: uiTest))
        XCTAssertFalse(UITestAppearanceProbeView.isRequested(arguments: [UITestAppearanceProbeView.argument]))
    }

    func testAppearanceProbeLabelsTheResolvedScheme() {
        XCTAssertEqual(UITestAppearanceProbeView.label(for: .light), "light")
        XCTAssertEqual(UITestAppearanceProbeView.label(for: .dark), "dark")
    }

    /// The walkthrough's attachment-preview leg: only a UI-test launch asking for it installs the fixture document,
    /// and any other launch clears it again (a stale fixture would replace a real File pick).
    @MainActor
    func testAttachmentPickIsInstalledOnlyWhenAUITestLaunchAsksForIt() {
        defer { AttachmentMenuUITestPick.file = nil }
        let uiTest = ["-msgr-ui-test-keychain", "registered"]
        UITestLaunchMode.installAttachmentPick(arguments: uiTest + [UITestLaunchMode.attachmentPickArgument])
        let picked = AttachmentMenuUITestPick.file
        XCTAssertEqual(picked?.fileName, UITestLaunchMode.attachmentPickFileName)
        XCTAssertEqual(picked?.contentType, "text/plain")
        XCTAssertFalse(picked?.isImage ?? true, "the fixture must open the preview without a thumbnail")

        UITestLaunchMode.installAttachmentPick(arguments: uiTest)
        XCTAssertNil(AttachmentMenuUITestPick.file)
        UITestLaunchMode.installAttachmentPick(arguments: [UITestLaunchMode.attachmentPickArgument])
        XCTAssertNil(AttachmentMenuUITestPick.file, "a non-UI-test launch installed the fixture")
    }
}
