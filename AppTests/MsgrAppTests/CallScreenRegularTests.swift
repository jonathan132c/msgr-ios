@testable import MsgrCallFeature
import MsgrCore
import MsgrDesign
import SwiftUI
import UIKit
import XCTest

/// MSGR-32.9-IOS AC1 + AC4's control case: the call screen hosted in a real window (the artboard's 1180 x 820) with a
/// horizontal size-class trait override, over a fake call session. It observes through the DEBUG `CallScreenProbe`
/// only: the layout that appeared, with the identity of the model it reads, and each tagged element's label, selected
/// state and measured frame, so every assertion is about where something LAID OUT, never about a view merely
/// existing. Every wait is on the probe's own signal, bounded. The size-class flip is CallScreenFlipTests.
@MainActor
final class CallScreenRegularTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        CallScreenProbe.onLayout = nil
        CallScreenProbe.onElement = nil
        CallScreenProbe.onElementGone = nil
        window?.isHidden = true
        window = nil
    }

    // MARK: - AC1

    func testRegularWidthVideoCallShowsHeaderTwoTilesAndTheFloatingBarWithTheListedLabels() async throws {
        let log = CallScreenProbeLog()
        let model = makeModel(renderers: CallScreenFakeRenderers())
        model.apply(.phase(.connected))
        model.apply(.transport(.relayed))
        model.apply(.camera(.on))
        let window = host(model, sizeClass: .regular)
        let ids = [
            "call-back-to-chat", "call-peer-name", "call-status", "call-controls", "call-mute", "call-camera",
            "call-more", "call-leave", "call-peer-tile", "call-self-tile", "call-self-video",
        ]
        await waitUntil("the regular call screen laid out", log) {
            log.layouts.last?.layout == .regular && log.has(ids)
        }

        let back = try log.element("call-back-to-chat")
        XCTAssertEqual(back.label, "Back to chat")
        XCTAssertEqual(back.frame.size, CGSize(width: 44, height: 44))
        XCTAssertEqual(try log.element("call-peer-name").label, "Mara Okafor")
        let status = try log.element("call-status").label
        XCTAssertNotNil(
            status.range(of: #"^End-to-end encrypted · \d+:\d\d$"#, options: .regularExpression),
            "unexpected status line: \(status)"
        )

        let bar = try log.element("call-controls")
        XCTAssertEqual(bar.label, "Call controls")
        XCTAssertEqual(bar.frame.midX, window.bounds.midX, accuracy: 0.5, "the bar is not centred")
        let tiles = try [log.element("call-peer-tile").frame, log.element("call-self-tile").frame]
        let tilesBottom = try XCTUnwrap(tiles.map(\.maxY).max())
        XCTAssertGreaterThanOrEqual(bar.frame.minY, tilesBottom, "the bar is not below the tiles")

        let controls = [
            (id: "call-mute", label: "Mute", size: CGSize(width: 56, height: 56)),
            (id: "call-camera", label: "Turn camera off", size: CGSize(width: 56, height: 56)),
            (id: "call-more", label: "More call options", size: CGSize(width: 56, height: 56)),
            (id: "call-leave", label: "Leave call", size: CGSize(width: 88, height: 56)),
        ]
        var previousMaxX = -CGFloat.infinity
        for control in controls {
            let element = try log.element(control.id)
            XCTAssertEqual(element.label, control.label, control.id)
            XCTAssertEqual(element.frame.width, control.size.width, accuracy: 0.5, control.id)
            XCTAssertEqual(element.frame.height, control.size.height, accuracy: 0.5, control.id)
            let barBounds = bar.frame.insetBy(dx: -0.5, dy: -0.5)
            XCTAssertTrue(barBounds.contains(element.frame), "\(control.id) is outside the bar")
            XCTAssertGreaterThan(element.frame.minX, previousMaxX, "\(control.id) is out of order")
            previousMaxX = element.frame.maxX
        }
        XCTAssertNil(log.elements["call-minimize"], "the compact Minimize call drew at regular width")
        XCTAssertNil(log.elements["call-end"], "the compact End drew at regular width")
    }

    func testTheTwoTilesAreEqualAndMyTileShowsInitialsWithMyCameraOff() async throws {
        let log = CallScreenProbeLog()
        let renderers = CallScreenFakeRenderers()
        let model = makeModel(renderers: renderers)
        model.apply(.phase(.connected))
        model.apply(.camera(.on))
        _ = host(model, sizeClass: .regular)
        await waitUntil("both tiles and my live video laid out", log) {
            log.has(["call-peer-tile", "call-self-tile", "call-self-video"])
        }

        let peer = try log.element("call-peer-tile").frame
        let mine = try log.element("call-self-tile").frame
        XCTAssertEqual(peer.width, mine.width, accuracy: 0.5)
        XCTAssertEqual(peer.height, mine.height, accuracy: 0.5)
        XCTAssertEqual(peer.minY, mine.minY, accuracy: 0.5)
        XCTAssertEqual(peer.maxX + 16, mine.minX, accuracy: 0.5, "the tiles are not 16 pt apart")

        let localRequests = renderers.count(of: .local)
        model.apply(.camera(.off))
        await waitUntil("my tile switched to my initials", log) {
            log.has(["call-self-initials"]) && !log.has(["call-self-video"])
        }
        XCTAssertEqual(try log.element("call-self-initials").label, "Y")
        XCTAssertEqual(renderers.count(of: .local), localRequests, "a local renderer was asked for with the camera off")

        model.apply(.camera(.on))
        await waitUntil("my live video is back", log) { log.has(["call-self-video"]) }
    }

    func testTheToggledControlsReadSelectedAndFlipTheirLabels() async throws {
        let log = CallScreenProbeLog()
        let model = makeModel(renderers: CallScreenFakeRenderers())
        model.apply(.phase(.connected))
        model.apply(.camera(.on))
        _ = host(model, sizeClass: .regular)
        await waitUntil("the controls laid out", log) { log.has(["call-mute", "call-camera"]) }
        XCTAssertFalse(try log.element("call-mute").selected)
        XCTAssertFalse(try log.element("call-camera").selected)

        model.apply(.muted(true))
        model.apply(.camera(.off))
        await waitUntil("the controls flipped", log) {
            log.elements["call-mute"]?.label == "Unmute" && log.elements["call-camera"]?.label == "Turn camera on"
        }
        XCTAssertTrue(try log.element("call-mute").selected, "a muted control is not toggled")
        XCTAssertTrue(try log.element("call-camera").selected, "an off camera is not toggled")
    }

    // MARK: - MSGR-11.249-IOS: only the running duration is mono

    /// The status line's measured width, per state, against the same text set in the face it should use. The real
    /// bundled fonts are needed (on the macOS host both faces fall back), so this is the app-hosted proof: a
    /// proportional "Connecting…" and a mono one are different widths, so a mono state shows as a width mismatch.
    func testOnlyTheRunningDurationIsSetInTheMonoFace() async throws {
        let lead = CallPresenter.encryptedPrefix + CallPresenter.statusSeparator
        let extra = CallStyle.Regular.lockSize + CallStyle.Regular.statusGap

        // The guard: the two faces really differ on this string here, so a font fallback cannot make the test vacuous.
        let sample = CallPresenter.regularStatus(state: "Connecting…")
        let proportional = width(of: Text(sample).font(CallStyle.Regular.statusFont))
        let monoState = Text("Connecting…").font(CallStyle.Regular.durationFont)
        let mixed = width(of: Text("\(lead)\(monoState)").font(CallStyle.Regular.statusFont))
        XCTAssertGreaterThan(abs(proportional - mixed), 1, "the body and mono faces measure alike: a vacuous proof")

        let phases: [(name: String, apply: (CallModel) -> Void)] = [
            ("outgoing ringing", { _ in }),
            ("connecting", { $0.apply(.phase(.connecting)) }),
            ("ended", { $0.apply(.ended) }),
            ("connected", { $0.apply(.phase(.connected)) }),
        ]
        for phase in phases {
            let log = CallScreenProbeLog()
            let model = makeModel(renderers: CallScreenFakeRenderers())
            phase.apply(model)
            _ = host(model, sizeClass: .regular)
            await waitUntil("the \(phase.name) status laid out", log) { log.has(["call-status"]) }
            let status = try log.element("call-status")
            XCTAssertTrue(status.label.hasPrefix(lead), "unexpected status line: \(status.label)")
            let state = String(status.label.dropFirst(lead.count))

            let text = if phase.name == "connected" {
                Text("\(lead)\(Text(state).font(CallStyle.Regular.durationFont))")
            } else {
                Text(status.label)
            }
            let expected = extra + width(of: text.font(CallStyle.Regular.statusFont))
            XCTAssertEqual(
                status.frame.width,
                expected,
                accuracy: 1,
                "\(phase.name): the status line is set in the wrong face"
            )
        }
    }

    private func width(of text: Text) -> CGFloat {
        UIHostingController(rootView: text.lineLimit(1))
            .sizeThatFits(in: CGSize(width: 4000, height: 200)).width
    }

    // MARK: - AC4 control case

    func testCompactWidthDrawsTheExistingCallScreen() async throws {
        let log = CallScreenProbeLog()
        let model = makeModel(renderers: CallScreenFakeRenderers())
        model.apply(.phase(.connected))
        _ = host(model, sizeClass: .compact)
        await waitUntil("the compact layout", log) {
            log.layouts.last?.layout == .compact && log.has(["call-minimize", "call-mute", "call-end"])
        }

        XCTAssertEqual(try log.element("call-minimize").label, "Minimize call")
        XCTAssertEqual(try log.element("call-mute").label, "Mute microphone")
        XCTAssertEqual(try log.element("call-end").label, "End")
        XCTAssertNil(log.elements["call-back-to-chat"])
        XCTAssertNil(log.elements["call-controls"])
    }

    // MARK: - Hosting

    private func makeModel(renderers: CallScreenFakeRenderers) -> CallModel {
        CallScreenHosting.makeModel(session: CountingCallSession(), renderers: renderers)
    }

    private func host(_ model: CallModel, sizeClass: UIUserInterfaceSizeClass) -> UIWindow {
        let window = CallScreenHosting.host(model, sizeClass: sizeClass, throughContainer: false)
        self.window = window
        return window
    }
}
