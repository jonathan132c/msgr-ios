#if canImport(AppKit)
    import AppKit
    import Foundation
    @testable import MsgrConversationFeature
    import MsgrDesign
    import SwiftUI
    import XCTest

    /// MSGR-11.258-IOS: the iPad inspector's body while the group is not there yet, hosted in an AppKit window over a
    /// scripted `GroupManaging` (RecordingGroups). The group-info read here is a plain load: nothing is downloaded or
    /// decrypted, so nothing of that is claimed. Each case reads what the production view rendered (`MsgrTestProbe`
    /// values, frames and the buttons' own closures) and waits on the probe's change signal, never a sleep.
    @MainActor
    final class GroupInspectorLoadStateTests: XCTestCase {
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

        @discardableResult
        private func host(_ model: GroupInfoModel, tall: Bool = false, dark: Bool = false) -> NSHostingView<AnyView> {
            // 360 pt wide, the artboard's `aside`; `tall` keeps the whole loaded group, Leave group included, in view.
            let size = CGSize(width: 360, height: tall ? 1400 : 820)
            let scheme: ColorScheme = dark ? .dark : .light
            let root = NavigationStack {
                GroupInfoInspectorView(model: model, onClose: {}, onDisband: {}, onSeeAll: {})
            }
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, scheme)
            let hosting = NSHostingView(rootView: AnyView(root))
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.appearance = appearance
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            self.window = window
            return hosting
        }

        private func waitForProbe(_ description: String, _ condition: @escaping @MainActor () -> Bool) async {
            let expectation = expectation(description: description)
            let waiter = ProbeWaiter(condition: condition, expectation: expectation)
            MsgrTestProbe.onChange = { waiter.check() }
            waiter.check()
            await fulfillment(of: [expectation], timeout: 10)
            MsgrTestProbe.onChange = nil
        }

        private func model(_ groups: RecordingGroups) -> GroupInfoModel {
            GroupInfoModel(conversationID: "c", groups: groups, mute: .unused)
        }

        private var isLoading: Bool {
            MsgrTestProbe.values["group-inspector-loading"] == "loading"
        }

        private var showsFailure: Bool {
            MsgrTestProbe.values["group-inspector-load-failed"] != nil
                && MsgrTestProbe.actions["group-inspector-retry"] != nil
        }

        func testALoadInFlightShowsAProgressElementAndNoFailureLine() async {
            let groups = RecordingGroups(info: GroupInfoFixture.info)
            let gate = DisbandGate()
            groups.loadGate = gate
            host(model(groups))

            await gate.waitForArrival()
            await waitForProbe("the loading indicator is drawn") { self.isLoading }
            XCTAssertNil(MsgrTestProbe.values["group-inspector-load-failed"])
            XCTAssertNil(MsgrTestProbe.actions["group-inspector-retry"])

            await gate.release()
            await waitForProbe("the loaded group replaces it") {
                MsgrTestProbe.values["group-inspector-members"] != nil && !self.isLoading
            }
        }

        func testAFailedLoadShowsTheFailureLineAndAtLeast44PtRetry() async throws {
            let groups = RecordingGroups(info: GroupInfoFixture.info)
            groups.failLoads(1)
            host(model(groups))

            await waitForProbe("the failure line and Retry are drawn") { self.showsFailure }
            XCTAssertFalse(isLoading)
            let retry = try XCTUnwrap(MsgrTestProbe.frames["group-inspector-retry"])
            XCTAssertGreaterThanOrEqual(retry.height, 44)
            XCTAssertEqual(groups.loadCount, 1)
        }

        func testRetryReachesTheLoadedGroupWhenTheSeamNowSucceeds() async {
            let groups = RecordingGroups(info: GroupInfoFixture.info)
            groups.failLoads(1)
            host(model(groups))
            await waitForProbe("the failure line and Retry are drawn") { self.showsFailure }

            XCTAssertTrue(MsgrTestProbe.activate("group-inspector-retry"))
            await waitForProbe("the loaded group replaces the failure line") {
                MsgrTestProbe.values["group-inspector-members"] != nil
                    && MsgrTestProbe.values["group-inspector-load-failed"] == nil
            }
            XCTAssertEqual(groups.loadCount, 2)
        }

        func testARetryThatFailsAgainGoesLoadingThenBackToTheFailureLine() async {
            let groups = RecordingGroups(info: GroupInfoFixture.info)
            groups.failLoads(2)
            host(model(groups))
            await waitForProbe("the failure line and Retry are drawn") { self.showsFailure }

            let gate = DisbandGate()
            groups.loadGate = gate
            // Without a Retry button the retry never reaches the gate: fail here rather than wait for it.
            guard MsgrTestProbe.activate("group-inspector-retry") else { return XCTFail("no Retry button was drawn") }
            await gate.waitForArrival()
            await waitForProbe("the retry in flight reads as loading, not failed") {
                self.isLoading && MsgrTestProbe.values["group-inspector-load-failed"] == nil
            }

            await gate.release()
            await waitForProbe("the failure line and Retry return") { self.showsFailure && !self.isLoading }
            XCTAssertEqual(groups.loadCount, 2)
        }

        // MARK: Leave group pixel

        /// The sampled colour of `view` drawn through the same offscreen pipeline as the inspector: that rasterizer
        /// does not return a token's exact bytes (AccentRender, MsgrAppShellTests), so a pixel is compared with the
        /// token DRAWN, never with its hex.
        private func swatch(_ token: Color) throws -> [CGFloat] {
            let size = CGSize(width: 40, height: 40)
            let hosting = NSHostingView(
                rootView: Rectangle().fill(token).frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, .dark)
            )
            let appearance = NSAppearance(named: .darkAqua)
            hosting.appearance = appearance
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            defer { window.close() }
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            return try pixel(of: hosting, at: CGPoint(x: 20, y: 20))
        }

        private func pixel(of hosting: NSView, at point: CGPoint) throws -> [CGFloat] {
            hosting.display()
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds), "nothing drew")
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / hosting.bounds.width
            let color = try XCTUnwrap(
                bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
            )
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }

        private func distance(_ lhs: [CGFloat], _ rhs: [CGFloat]) -> CGFloat {
            zip(lhs, rhs).map { abs($0 - $1) }.max() ?? 1
        }

        /// MSGR-11.258-IOS AC1: the hosted inspector's Leave group fills with `warnSoft` (dark: #3A1A1C), not the
        /// artboard's `warnTint` (#2A1517). Light mode is skipped: the two sit under 10/255 apart there, and the
        /// style tests carry that value.
        func testTheInspectorsLeaveGroupIsDrawnOnWarnSoftInDarkMode() async throws {
            let groups = RecordingGroups(info: GroupInfoFixture.info)
            let hosting = host(model(groups), tall: true, dark: true)
            await waitForProbe("the leave button is drawn") { MsgrTestProbe.frames["group-inspector-leave"] != nil }
            let leave = try XCTUnwrap(MsgrTestProbe.frames["group-inspector-leave"])
            XCTAssertGreaterThanOrEqual(leave.height, 48)

            // An interior point left of the centred label, inside the button's rounded fill.
            let sample = try pixel(of: hosting, at: CGPoint(x: leave.minX + 14, y: leave.midY))
            let soft = try swatch(MsgrColor.warnSoft)
            let tint = try swatch(MsgrColor.warnTint)
            XCTAssertGreaterThan(distance(soft, tint), 8.0 / 255, "the swatches cannot tell the two fills apart")
            XCTAssertLessThanOrEqual(distance(sample, soft), 3.0 / 255, "Leave group is not on warnSoft")
            XCTAssertGreaterThan(distance(sample, tint), 3.0 / 255, "Leave group is on warnTint")
        }
    }
#endif
