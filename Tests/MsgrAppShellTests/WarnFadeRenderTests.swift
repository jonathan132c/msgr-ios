import Foundation
@testable import MsgrCallFeature
@testable import MsgrChatsFeature
import MsgrCore
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// Does nothing; the render tests only draw.
private struct InertCallControls: CallSessionControlling {
    func setMuted(_: Bool) async {}
    func end() async {}
    func accept() async {}
    func setCameraEnabled(_: Bool) async {}
    func flipCamera() async {}
}

/// MSGR-27.8-IOS AC1: the production call End / Decline control and the Delete folder confirmation are DRAWN with the
/// shared warn fade (Main.dc.html `--warn-fade`: `#DE2D35` top-leading → `#B01820` bottom-trailing) under white
/// (`onWarn`) text, in both host appearances, measured in the rendered pixels: sampled just inside each rounded corner
/// against the `warn1` / `warn2` tokens as the same pipeline draws them (`AccentRender.swatch`), and the label's
/// brightest glyph core against `onWarn`. The former flat `warn` fill fails the corner assertions.
@MainActor
final class WarnFadeRenderTests: XCTestCase {
    private static let schemes: [ColorScheme] = [.light, .dark]
    private static let screen = CGSize(width: 390, height: 844)

    func testTheCallEndControlFadesFromWarn1ToWarn2UnderWhiteText() throws {
        try assertCallControl(direction: .outgoing, label: CallPresenter.endLabel)
    }

    func testTheIncomingCallDeclineControlFadesFromWarn1ToWarn2UnderWhiteText() throws {
        try assertCallControl(direction: .incoming, label: CallPresenter.declineLabel)
    }

    func testTheDeleteFolderConfirmationFadesFromWarn1ToWarn2UnderWhiteText() throws {
        let sheet = DeleteFolderSheet(
            folder: ChatFolder(id: "w", name: "Work", position: 0), onConfirm: {}, onCancel: {}
        )
        for scheme in Self.schemes {
            let render = try AccentRender.draw(sheet, size: Self.screen, scheme: scheme)
            // The confirmation is the sheet's only saturated surface (the scrim, Cancel and the copy are greys).
            let half = Self.screen.height / 2
            let region = CGRect(x: 0, y: half, width: Self.screen.width, height: half)
            let fill = try XCTUnwrap(render.fillBounds(in: region), "no Delete folder confirmation drawn (\(scheme))")
            XCTAssertEqual(
                fill.height, ChatListStyle.foldersSheetButtonHeight, accuracy: AccentRender.slack,
                "the saturated region is not the 52 pt confirmation (\(scheme)): \(fill)"
            )
            try assertWarnFade(
                render, in: fill, radius: ChatListStyle.foldersSheetButtonCornerRadius, "Delete folder", scheme
            )
        }
    }

    // MARK: Helpers

    private func assertCallControl(direction: CallDirection, label: String, line: UInt = #line) throws {
        let model = CallModel(
            callId: "call-1", peerName: "Mara Okafor", tintIndex: 3, direction: direction,
            controls: InertCallControls(), now: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
        XCTAssertEqual(model.canAccept, direction == .incoming, line: line)
        for scheme in Self.schemes {
            let render = try AccentRender.draw(CallScreenView(model: model) {}, size: Self.screen, scheme: scheme)
            // End / Decline is the control bar's trailing control; Mute and Accept lead the bar.
            let region = CGRect(
                x: Self.screen.width / 2, y: Self.screen.height - 140, width: Self.screen.width / 2, height: 140
            )
            let fill = try XCTUnwrap(render.fillBounds(in: region), "no \(label) control drawn (\(scheme))", line: line)
            XCTAssertEqual(
                fill.height, CallStyle.controlSize, accuracy: AccentRender.slack,
                "the saturated region is not the \(label) control (\(scheme)): \(fill)", line: line
            )
            try assertWarnFade(render, in: fill, radius: CallStyle.controlCornerRadius, label, scheme, line: line)
        }
    }

    /// Inside `fill`'s top-leading and bottom-trailing corners: the 135° warn fade's colour there (each nearer its own
    /// end tone), and the label inside it white.
    private func assertWarnFade(
        _ render: AccentRender,
        in fill: CGRect,
        radius: CGFloat,
        _ what: String,
        _ scheme: ColorScheme,
        line: UInt = #line
    ) throws {
        let warn1 = try AccentRender.swatch(MsgrColor.warn1, scheme)
        let warn2 = try AccentRender.swatch(MsgrColor.warn2, scheme)
        let flat = try AccentRender.swatch(MsgrColor.warn, scheme)
        let inset = radius * (1 - 1 / 2.squareRoot()) + 1.5
        // A linear gradient from (0, 0) to (w, h) reaches (d, d) at d(w + h) / (w² + h²) of the way.
        let share = Double(inset * (fill.width + fill.height) / (fill.width * fill.width + fill.height * fill.height))
        let topLeading = try XCTUnwrap(render.rgb(at: CGPoint(x: fill.minX + inset, y: fill.minY + inset)), line: line)
        let bottomTrailing = try XCTUnwrap(
            render.rgb(at: CGPoint(x: fill.maxX - inset, y: fill.maxY - inset)), line: line
        )
        let label = "\(what) in \(scheme)"
        let expectedStart = warn1.mixed(with: warn2, share: share)
        let expectedEnd = warn1.mixed(with: warn2, share: 1 - share)
        XCTAssertLessThan(
            topLeading.distance(to: expectedStart), AccentRender.tolerance,
            "\(label): top-leading \(topLeading), want ~\(expectedStart) (warn1 \(warn1), flat warn \(flat))",
            line: line
        )
        XCTAssertLessThan(
            bottomTrailing.distance(to: expectedEnd), AccentRender.tolerance,
            "\(label): bottom-trailing \(bottomTrailing), want ~\(expectedEnd) (warn2 \(warn2))", line: line
        )
        XCTAssertLessThan(
            topLeading.distance(to: warn1), topLeading.distance(to: warn2),
            "\(label): the top-leading corner is not the warn1 end", line: line
        )
        XCTAssertLessThan(
            bottomTrailing.distance(to: warn2), bottomTrailing.distance(to: warn1),
            "\(label): the bottom-trailing corner is not the warn2 end", line: line
        )
        // The label sits clear of the rounded corners; on the fade its brightest pixel is the white glyph core.
        let text = fill.insetBy(dx: radius, dy: fill.height / 4)
        try AccentRender.assertSample(
            render.brightest(in: text), is: MsgrColor.onWarn, scheme, "\(what) text", line: line
        )
    }
}
