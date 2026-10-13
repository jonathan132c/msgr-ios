import AppKit
import Foundation
import MsgrAPI
import MsgrCore
import MsgrDesign
@testable import MsgrSettingsFeature
import SwiftUI
import XCTest

/// MSGR-4.9-IOS: the Username screen hosted in an AppKit window on macOS, one model state at a time. The
/// simulator UI tests drive the screen end to end; these prove every state lays out and draws, and that each
/// state-dependent section (the Confirm button for a pending reservation, the card and footer for a confirmed
/// username, the Nobody warning while the number is hidden, an inline error) actually changes what is drawn.
@MainActor
final class UsernameViewRenderTests: XCTestCase {
    private static let base = URL(string: "https://msgr.example")
    private static let screen = CGSize(width: 390, height: 844)

    private var visibility: NumberVisibility = .everyone

    private func makeModel(
        manager: ScriptedUsernameManager = ScriptedUsernameManager(),
        initial: Username? = nil
    ) throws -> UsernameModel {
        try UsernameModel(
            manager: manager,
            store: InMemoryUsernameStore(initial),
            pasteboard: RecordingPasteboard(),
            linkBase: XCTUnwrap(Self.base),
            initial: initial,
            numberVisibility: { [unowned self] in visibility },
            onUsernameChanged: { _ in }
        )
    }

    /// The screen's pixels: hosted in an AppKit window at an iPhone-sized frame, laid out, and cached to a bitmap.
    /// Block screenshots is off so the content draws directly (the secure container itself is MsgrDesign's).
    private func draw(_ model: UsernameModel, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let host = NSHostingView(
            rootView: UsernameView(model: model, onBack: {}).environment(\.msgrBlockScreenshots, false)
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
        let bitmap = try XCTUnwrap(
            host.bitmapImageRepForCachingDisplay(in: host.bounds),
            "the screen did not draw",
            file: file,
            line: line
        )
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertEqual(bitmap.size, Self.screen, file: file, line: line)
        return try XCTUnwrap(bitmap.tiffRepresentation, file: file, line: line)
    }

    private func username(_ raw: String) throws -> Username {
        try XCTUnwrap(Username(raw))
    }

    /// The comparisons below mean something only if one state always draws the same pixels.
    func testTheSameStateDrawsTheSamePixels() throws {
        let rowan = try username("rowan.42")
        visibility = .nobody

        XCTAssertEqual(try draw(makeModel(initial: rowan)), try draw(makeModel(initial: rowan)))
        XCTAssertEqual(try draw(makeModel()), try draw(makeModel()))
    }

    func testAPendingReservationDrawsMoreThanTheEmptyField() async throws {
        let empty = try draw(makeModel())
        let model = try makeModel(manager: ScriptedUsernameManager(reserve: [.success(UsernameReservation(
            username: username("rowan.42"),
            reservationToken: "t"
        ))]))
        model.nicknameEntry = "rowan"
        await model.submitNickname()
        XCTAssertNotNil(model.pending)

        XCTAssertNotEqual(try draw(model), empty, "the suffix and Confirm button changed nothing on screen")
    }

    func testAConfirmedUsernameDrawsTheCardAndFooter() throws {
        let empty = try draw(makeModel())

        XCTAssertNotEqual(try draw(makeModel(initial: username("rowan.42"))), empty, "no card or footer was drawn")
    }

    func testTheNobodyWarningChangesTheConfirmedScreen() throws {
        let rowan = try username("rowan.42")
        let everyone = try draw(makeModel(initial: rowan))
        visibility = .nobody

        XCTAssertNotEqual(try draw(makeModel(initial: rowan)), everyone, "the Nobody warning was not drawn")
    }

    func testAFailureIsDrawnUnderTheField() async throws {
        let rowan = try username("rowan.42")
        let model = try makeModel(
            manager: ScriptedUsernameManager(delete: .failure(.request(.unauthorized))),
            initial: rowan
        )
        let before = try draw(model)
        await model.deleteUsername()
        XCTAssertEqual(model.failure, .couldNotDelete)

        XCTAssertNotEqual(try draw(model), before, "the delete failure was not drawn")
    }
}
