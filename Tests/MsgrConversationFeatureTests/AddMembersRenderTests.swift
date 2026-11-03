#if canImport(AppKit)
    import AppKit
    import Foundation
    @testable import MsgrConversationFeature
    import MsgrDesign
    import SwiftUI
    import XCTest

    /// MSGR-6.5-IOS: Add members hosted in an AppKit window on macOS (the simulator UI tests drive it end to end).
    /// Proves each state draws and that what is drawn follows the model: picking adds the chip row and relabels the
    /// button, the sheet and the done state cover the screen, Contacts' Find contacts replaces the rows, and a 403
    /// draws its line.
    @MainActor
    final class AddMembersRenderTests: XCTestCase {
        private static let screen = CGSize(width: 390, height: 844)

        private func draw(_ model: AddMembersModel) throws -> Data {
            let host = NSHostingView(
                rootView: AddMembersView(model: model, onBack: {}).environment(\.msgrBlockScreenshots, false)
            )
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: Self.screen),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            host.display()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the view did not draw")
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return try XCTUnwrap(bitmap.tiffRepresentation)
        }

        private func model(_ groups: ScriptedAddGroups = ScriptedAddGroups()) async -> AddMembersModel {
            let now = AddMembersPeople.now
            let model = AddMembersModel(
                conversationID: "group",
                groupName: "Tenants Union",
                memberCount: 248,
                groups: groups,
                now: { now },
                calendar: AddMembersPeople.utc
            )
            await model.load()
            return model
        }

        func testEveryStateDrawsWhatTheModelHolds() async throws {
            let model = await model()
            let idle = try draw(model)

            model.toggle("mara")
            model.toggle("jonas")
            let picked = try draw(model)
            XCTAssertNotEqual(picked, idle, "picking drew no chips and no new label")

            model.requestAdd()
            let confirming = try draw(model)
            XCTAssertNotEqual(confirming, picked, "the confirmation sheet did not draw")

            await model.confirm()?.value
            let done = try draw(model)
            XCTAssertNotEqual(done, confirming, "the done state did not draw")
        }

        func testContactsAndAFailureDraw() async throws {
            let groups = ScriptedAddGroups(contacts: .denied, granted: .denied)
            groups.failAdd(with: GroupActionError.notAllowed)
            let model = await model(groups)
            let recent = try draw(model)

            model.tab = .contacts
            let findContacts = try draw(model)
            XCTAssertNotEqual(findContacts, recent, "Contacts drew Recent chats")

            model.tab = .recent
            model.query = "jon"
            XCTAssertNotEqual(try draw(model), recent, "the search drew every row")
            model.query = ""
            model.toggle("mara")
            let picked = try draw(model)
            await model.confirm()?.value
            XCTAssertNotEqual(try draw(model), picked, "the 403 line did not draw")
        }
    }
#endif
