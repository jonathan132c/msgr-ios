import AppKit
import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import Observation
import SwiftUI
import XCTest

/// Holds the muted flag the hosted inspector's seam reads, observable so the tile re-renders when it is written.
@MainActor @Observable
private final class MuteBox {
    var muted = false
}

/// Re-checks a condition on every `MsgrTestProbe` change until it holds (a wait on the effect's own signal).
@MainActor
private final class ProbeWaiter {
    private let condition: @MainActor () -> Bool
    private let expectation: XCTestExpectation
    private var done = false

    init(condition: @escaping @MainActor () -> Bool, expectation: XCTestExpectation) {
        self.condition = condition
        self.expectation = expectation
    }

    func check() {
        guard !done, condition() else { return }
        done = true
        expectation.fulfill()
    }
}

/// MSGR-32.5-IOS: the inspector's production views hosted in a 360 x 820 AppKit window (the artboard's `aside`) over
/// the fixture group and a real encrypted temp database: the panel's measured width and header, the artboard's copy,
/// the
/// Mute tile reading "Muted" through the very closure its button holds, the member preview, Close, and the contact
/// variant with no Back row. What they assert is what the views rendered (`MsgrTestProbe`), not their inputs.
@MainActor
final class ConversationInspectorRenderTests: XCTestCase {
    private var window: NSWindow?
    private var directory: URL?
    private var conversation: ConversationModel?

    override func setUp() async throws {
        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = true
    }

    override func tearDown() async throws {
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
        MsgrTestProbe.reset()
        conversation?.stop()
        conversation = nil
        window?.close()
        window = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func host(_ view: some View) {
        let root = NavigationStack { view }.frame(width: 360, height: 820)
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 360, height: 820), styleMask: [.borderless], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        self.window = window
    }

    private func waitForProbe(_ description: String, _ condition: @escaping @MainActor () -> Bool) async {
        let expectation = expectation(description: description)
        let waiter = ProbeWaiter(condition: condition, expectation: expectation)
        MsgrTestProbe.onChange = { waiter.check() }
        waiter.check()
        await fulfillment(of: [expectation], timeout: 10)
        MsgrTestProbe.onChange = nil
    }

    func testTheGroupInspectorDrawsTheArtboardsPanelAndMuteReadsMuted() async throws {
        let box = MuteBox()
        let model = GroupInfoModel(
            conversationID: "c",
            groups: FixtureGroupManaging(),
            mute: GroupInfoMute(
                isMuted: { box.muted }, setMuted: { muted in await MainActor.run { box.muted = muted } }
            )
        )
        var closed = false
        host(ConversationInspectorView(isGroup: true, onClose: { closed = true }, content: {
            GroupInfoInspectorView(model: model, onClose: { closed = true }, onDisband: {}, onSeeAll: {})
        }))

        await waitForProbe("the loaded group's four tiles and the panel are drawn") {
            MsgrTestProbe.values["group-inspector-action-mute"] == "Mute"
                && MsgrTestProbe.frames["conversation-inspector"] != nil
                && MsgrTestProbe.values["group-inspector-members"] != nil
        }
        let panel = try XCTUnwrap(MsgrTestProbe.frames["conversation-inspector"])
        XCTAssertEqual(panel.width, 360, accuracy: 0.5)
        XCTAssertEqual(MsgrTestProbe.values["group-inspector-card"], "4 weeks|Admin approval")
        let tile = try XCTUnwrap(MsgrTestProbe.frames["group-inspector-action-mute"])
        XCTAssertEqual(tile.height, 64, accuracy: 0.5)
        XCTAssertTrue(
            try XCTUnwrap(MsgrTestProbe.values["group-inspector-members"]).split(separator: ",").count
                <= MsgrMetric.inspectorMembersPreviewCount
        )

        // Clause 2: the button reads "Muted" after the very closure the tile holds, and "Mute" before.
        XCTAssertTrue(MsgrTestProbe.activate("group-inspector-action-mute"))
        await waitForProbe("the tile reads Muted") { MsgrTestProbe.values["group-inspector-action-mute"] == "Muted" }
        XCTAssertTrue(box.muted)

        // Close is the header's own button.
        XCTAssertFalse(closed)
        XCTAssertTrue(MsgrTestProbe.activate("conversation-inspector-close"))
        XCTAssertTrue(closed)
    }

    /// MSGR-33.7-IOS task 4: the inspector's member preview carries the warning dot for a member whose flag is true —
    /// drawn on that member's tile and read as the one-element row's last phrase — and nothing for the others. Red
    /// against an `InspectorMemberAvatar` without `msgrScreenshotWarning`.
    func testTheGroupInspectorsMemberPreviewCarriesTheScreenshotWarningDot() async throws {
        var info = GroupInfoFixture.info
        let flaggedID = try XCTUnwrap(info.members.first(where: { !$0.isSelf })?.id)
        info.members = info.members.map { member in
            GroupInfoMember(
                id: member.id, name: member.name, label: member.label, isAdmin: member.isAdmin,
                isSelf: member.isSelf, allowsScreenshots: member.id == flaggedID
            )
        }
        let model = GroupInfoModel(conversationID: "c", groups: RecordingGroups(info: info), mute: .unused)
        host(ConversationInspectorView(isGroup: true, onClose: {}, content: {
            GroupInfoInspectorView(model: model, onClose: {}, onDisband: {}, onSeeAll: {})
        }))

        await waitForProbe("the member preview is drawn") { MsgrTestProbe.values["group-inspector-members"] != nil }
        let previewed = try XCTUnwrap(MsgrTestProbe.values["group-inspector-members"]).split(separator: ",")
            .map(String.init)
        XCTAssertTrue(previewed.contains(flaggedID), "the flagged member is not in the preview")
        for id in previewed {
            let flagged = id == flaggedID
            let dot = MsgrTestProbe.values[MsgrScreenshotWarningDot.identifier(prefix: "group-inspector-member-\(id)")]
            XCTAssertEqual(dot, flagged ? "shown" : "none", "member \(id)")
            let label = try XCTUnwrap(MsgrTestProbe.values["group-inspector-member-\(id)"])
            XCTAssertEqual(label.hasSuffix(", \(MsgrScreenshotWarningDot.label)"), flagged, "member \(id): \(label)")
        }
    }

    /// The Conversation artboard's chat, started and loaded over a real encrypted temp database, and its profile.
    private func loadedProfile() async throws -> ContactProfileModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationInspectorRenderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database), messages: messages, calendar: calendar
        )
        let conversation = ConversationModel(
            conversationID: ConversationFixture.conversationID, makeStore: { messages },
            messaging: RecordingMessaging(), calendar: calendar
        )
        self.conversation = conversation
        conversation.start()
        await waitUntil("the conversation loads") { conversation.phase == .ready }
        return conversation.makeContactProfileModel()
    }

    func testTheContactInspectorHasNoBackRowOfItsOwn() async throws {
        let profile = try await loadedProfile()
        var closed = false
        host(ConversationInspectorView(isGroup: false, onClose: { closed = true }, content: {
            ContactProfileView(model: profile, presentation: .inspector, onBack: { closed = true })
        }))

        await waitForProbe("the contact inspector is drawn") {
            MsgrTestProbe.frames["conversation-inspector"] != nil
                && MsgrTestProbe.actions["conversation-inspector-close"] != nil
        }
        XCTAssertNil(MsgrTestProbe.actions["contact-profile-back"], "the inspector drew the profile's own Back row")
        XCTAssertTrue(MsgrTestProbe.activate("conversation-inspector-close"))
        XCTAssertTrue(closed)
    }

    func testTheContactProfileKeepsItsBackRowAsAScreen() async throws {
        let profile = try await loadedProfile()
        var back = false
        host(ContactProfileView(model: profile, onBack: { back = true }))

        await waitForProbe("the screen's Back row is drawn") { MsgrTestProbe.actions["contact-profile-back"] != nil }
        XCTAssertTrue(MsgrTestProbe.activate("contact-profile-back"))
        XCTAssertTrue(back)
    }
}
