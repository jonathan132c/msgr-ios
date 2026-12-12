import AppKit
@testable import MsgrAppShell
import MsgrDesign
import MsgrProtocol
import SwiftUI
import XCTest

/// MSGR-11.255-IOS: what `InitialSyncHost` DRAWS over the root while the completion check, the wait and the finished
/// import run. The root is a `warn` fill (a token neither the cover nor the page background paints), rendered through
/// `AccentRender` and read back as pixels, so "covered" is measured, not inferred from an element being present.
@MainActor
final class InitialSyncHostRenderTests: XCTestCase {
    private static let size = CGSize(width: 300, height: 400)
    private static let scheme = ColorScheme.dark

    private func model(alreadyComplete: Bool) -> InitialSyncModel {
        InitialSyncModel(
            isComplete: { alreadyComplete },
            sendRequest: {},
            updates: { InitialStateProgressFeed().updates() }
        )
    }

    /// The root under test: a `warn`-filled view with the host laid over it.
    private func render(_ model: InitialSyncModel) throws -> AccentRender {
        try AccentRender.draw(
            Rectangle().fill(MsgrColor.warn).modifier(InitialSyncHost(model: model)),
            size: Self.size,
            scheme: Self.scheme
        )
    }

    /// The four corners, inset past any rounding, and the centre.
    private var corners: [CGPoint] {
        let inset: CGFloat = 12
        return [
            CGPoint(x: inset, y: inset),
            CGPoint(x: Self.size.width - inset, y: inset),
            CGPoint(x: inset, y: Self.size.height - inset),
            CGPoint(x: Self.size.width - inset, y: Self.size.height - inset),
        ]
    }

    private var centre: CGPoint {
        CGPoint(x: Self.size.width / 2, y: Self.size.height / 2)
    }

    private func assertAll(
        _ points: [CGPoint],
        in render: AccentRender,
        are token: Color,
        differFrom other: Color,
        _ what: String,
        line: UInt = #line
    ) throws {
        let other = try AccentRender.swatch(other, Self.scheme)
        for point in points {
            try AccentRender.assertSample(
                render.rgb(at: point), is: token, Self.scheme, "\(what) at \(point)", line: line
            )
            let sample = try XCTUnwrap(render.rgb(at: point), line: line)
            XCTAssertGreaterThan(
                sample.distance(to: other), AccentRender.tolerance, "\(what) at \(point) shows the root", line: line
            )
        }
    }

    /// Before the off-main store read returns, the root is hidden behind the content-free cover.
    func testTheCompletionCheckCoversTheRootBeforeTheStoreIsRead() throws {
        let model = model(alreadyComplete: false)
        XCTAssertEqual(model.state, .checking, "the model must be fresh and never resumed")

        let drawn = try render(model)

        try assertAll(
            corners + [centre], in: drawn, are: InitialSyncStyle.background, differFrom: MsgrColor.warn,
            "the completion check"
        )
    }

    /// The control: a device that already imported shows its root, so the sample can tell covered from uncovered.
    func testACompletedImportDrawsNoCover() async throws {
        let model = model(alreadyComplete: true)
        model.resume()
        await model.pending?.value
        XCTAssertEqual(model.state, .complete)

        let drawn = try render(model)

        for point in corners + [centre] {
            try AccentRender.assertSample(drawn.rgb(at: point), is: MsgrColor.warn, Self.scheme, "the root at \(point)")
        }
    }

    /// Unchanged: while waiting for the phone the overlay still covers the whole root.
    func testTheSyncOverlayStillCoversTheRoot() async throws {
        let model = model(alreadyComplete: false)
        model.resume()
        await model.pending?.value
        defer { model.stop() }
        XCTAssertTrue(model.isSyncing)

        let drawn = try render(model)

        try assertAll(
            corners, in: drawn, are: InitialSyncStyle.background, differFrom: MsgrColor.warn, "the sync overlay"
        )
    }
}
