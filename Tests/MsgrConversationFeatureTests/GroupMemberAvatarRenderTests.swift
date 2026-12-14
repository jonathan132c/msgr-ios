#if canImport(AppKit)
    import AppKit
    import Foundation
    @testable import MsgrConversationFeature
    import MsgrDesign
    import SwiftUI
    import XCTest

    /// MSGR-11.258-IOS: the inspector and the pushed Group info screen now draw one `GroupMemberAvatar`. This pins that
    /// the merge changed nothing visible: each avatar's MEASURED frame is still the size its surface fixed — 36 pt in
    /// the inspector's members card, 40 pt in the pushed Members section — and the members still draw in the roster's
    /// order. It is an invariance pin (green before and after the refactor), not a red-to-green claim.
    @MainActor
    final class GroupMemberAvatarRenderTests: XCTestCase {
        private var window: NSWindow?

        override func setUp() async throws {
            MsgrTestProbe.reset()
            MsgrTestProbe.isRecording = true
        }

        override func tearDown() async throws {
            MsgrTestProbe.isRecording = false
            MsgrTestProbe.onChange = nil
            MsgrTestProbe.reset()
            window?.close()
            window = nil
        }

        private func host(_ view: some View, size: CGSize) {
            let root = NavigationStack { view }.frame(width: size.width, height: size.height)
            let hosting = NSHostingView(rootView: root)
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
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

        func testTheInspectorsMemberAvatarsAre36PtAndKeepTheRostersOrder() async throws {
            let model = GroupInfoModel(
                conversationID: "c", groups: RecordingGroups(info: GroupInfoFixture.info), mute: .unused
            )
            host(
                GroupInfoInspectorView(model: model, onClose: {}, onDisband: {}, onSeeAll: {}),
                size: CGSize(width: 360, height: 1400)
            )
            await waitForProbe("the members card is drawn") { MsgrTestProbe.values["group-inspector-members"] != nil }

            let listed = try XCTUnwrap(MsgrTestProbe.values["group-inspector-members"])
            let shown = listed.split(separator: ",").map(String.init)
            XCTAssertEqual(shown, GroupInfoPresenter.previewMembers(GroupInfoFixture.info.members).map(\.id))
            XCTAssertFalse(shown.isEmpty)
            await waitForProbe("every previewed avatar is measured") {
                shown.allSatisfy { MsgrTestProbe.frames["group-inspector-member-avatar-\($0)"] != nil }
            }
            for id in shown {
                let frame = try XCTUnwrap(MsgrTestProbe.frames["group-inspector-member-avatar-\(id)"])
                XCTAssertEqual(frame.width, 36, accuracy: 0.5, id)
                XCTAssertEqual(frame.height, 36, accuracy: 0.5, id)
            }
        }

        func testThePushedScreensMemberAvatarsAre40Pt() async throws {
            let members = GroupInfoFixture.info.members
            host(GroupMembersSection(members: members), size: CGSize(width: 390, height: 1400))
            await waitForProbe("every member's avatar is measured") {
                members.allSatisfy { MsgrTestProbe.frames["group-member-avatar-\($0.id)"] != nil }
            }
            for member in members {
                let frame = try XCTUnwrap(MsgrTestProbe.frames["group-member-avatar-\(member.id)"])
                XCTAssertEqual(frame.width, 40, accuracy: 0.5, member.id)
                XCTAssertEqual(frame.height, 40, accuracy: 0.5, member.id)
            }
        }
    }
#endif
