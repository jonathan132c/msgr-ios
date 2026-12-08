@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import Observation
import SwiftUI
import UIKit
import XCTest

/// MSGR-32.1-IOS AC2 + AC3: the registered shell's adaptive root hosted in a real window with a horizontal size-class
/// trait override. AC2 MEASURES which container laid out (the sidebar column's and rows' frames at regular, the
/// UITabBar at compact), never mere element presence; AC3 drives one hosted shell compact → regular → compact with an
/// open conversation and a draft and checks the same conversation, the byte-identical draft and the same shell state
/// instance each time. Every wait is on the effect's own signal (the layout probe, an observed property), bounded.
@MainActor
final class AdaptiveShellTests: XCTestCase {
    private static let conversationID = "adaptive-shell-conversation"
    /// Exactly as typed: inner double space, a trailing space and a line break must come back unchanged.
    private static let draft = "Meet at 7  — bring the sign-in sheet \nand the keys "

    private var window: UIWindow?

    override func tearDown() async throws {
        AdaptiveShellProbe.onLayout = nil
        AdaptiveShellProbe.onSidebarFrame = nil
        AdaptiveShellProbe.onSidebarRow = nil
        window?.isHidden = true
        window = nil
    }

    // MARK: - AC2

    func testRegularShowsTheSplitViewWithA248PointSidebarAndTheFourDestinations() async throws {
        let probe = LayoutProbe()
        let rows = ["sidebar-chats", "sidebar-calls", "sidebar-stories", "sidebar-settings"]
        let laidOut = expectation(description: "the sidebar and its four rows laid out")
        probe.onChange = {
            if probe.sidebar.map({ $0.width > 0 }) == true, rows.allSatisfy({ probe.rows[$0]?.isEmpty == false }) {
                probe.onChange = nil
                laidOut.fulfill()
            }
        }
        let state = ShellState()
        let window = try host(state: state, sizeClass: .regular)
        await fulfillment(of: [laidOut], timeout: 10)

        XCTAssertEqual(probe.layouts.last?.layout, .regular)
        let sidebar = try XCTUnwrap(probe.sidebar)
        XCTAssertEqual(sidebar.width, MsgrMetric.sidebarWidth, accuracy: 0.5, "the sidebar is not 248 pt wide")
        XCTAssertEqual(sidebar.width, 248, accuracy: 0.5)
        let frames = try rows.map { try XCTUnwrap(probe.rows[$0], $0) }
        for (row, frame) in zip(rows, frames) {
            XCTAssertGreaterThanOrEqual(frame.height, 44, "\(row) is under the 44 pt target")
            XCTAssertTrue(sidebar.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(row) is outside the sidebar")
        }
        XCTAssertEqual(frames.map(\.minY), frames.map(\.minY).sorted(), "the rows are out of design order")
        XCTAssertNil(visibleTabBar(in: window), "a tab bar laid out at regular width")
    }

    func testCompactShowsTheFourTabBarAndNoSidebar() async throws {
        let probe = LayoutProbe()
        let compact = expectation(description: "the compact layout appeared")
        probe.onChange = {
            if probe.layouts.contains(where: { $0.layout == .compact }) {
                probe.onChange = nil
                compact.fulfill()
            }
        }
        let window = try host(state: ShellState(), sizeClass: .compact)
        await fulfillment(of: [compact], timeout: 10)
        // The tab view appeared, so its UITabBarController is in the hierarchy: one synchronous layout pass sizes it.
        window.layoutIfNeeded()
        let tabBar = try XCTUnwrap(visibleTabBar(in: window), "no tab bar laid out at compact width")

        XCTAssertGreaterThan(tabBar.frame.height, 0)
        XCTAssertEqual(tabBar.items?.map(\.title), ["Chats", "Calls", "Stories", "Settings"])
        XCTAssertNil(probe.sidebar, "a sidebar laid out at compact width")
        XCTAssertTrue(probe.rows.isEmpty, "sidebar rows laid out at compact width")
    }

    // MARK: - AC3

    func testFlippingCompactRegularCompactKeepsTheConversationTheDraftAndTheStateInstance() async throws {
        let probe = LayoutProbe()
        let models = ModelRecorder()
        let state = ShellState()
        state.openConversation(Self.conversationID)
        let window = try host(state: state, sizeClass: .compact, makeConversation: models.make)

        let first = try await shown(models, excluding: [])
        first.draft = Self.draft
        await waitUntil("the shell mirrors the typed draft") { state.draft(for: Self.conversationID) == Self.draft }

        window.traitOverrides.horizontalSizeClass = .regular
        let regular = try await shown(models, excluding: [first])
        XCTAssertEqual(regular.conversationID, Self.conversationID)
        XCTAssertEqual(regular.draft, Self.draft, "the regular layout lost the draft")
        XCTAssertEqual(Array(regular.draft.utf8), Array(Self.draft.utf8))

        window.traitOverrides.horizontalSizeClass = .compact
        let compact = try await shown(models, excluding: [first, regular])
        XCTAssertEqual(compact.conversationID, Self.conversationID)
        XCTAssertEqual(compact.draft, Self.draft, "flipping back to compact lost the draft")
        XCTAssertEqual(state.chatPath, [.conversation(Self.conversationID)])
        XCTAssertEqual(state.openConversationID, Self.conversationID)

        let order = probe.layouts.map(\.layout)
        XCTAssertEqual(order.first, .compact)
        XCTAssertTrue(order.contains(.regular), "the regular layout never appeared")
        XCTAssertEqual(order.last, .compact)
        XCTAssertEqual(
            Set(probe.layouts.map(\.state)), [ObjectIdentifier(state)],
            "a layout read a shell state other than the one instance"
        )
    }

    // MARK: - Hosting

    /// The shell's adaptive root in an iPad-sized window (the artboard's 1180 × 820) with the size class overridden.
    /// External routes are off: the layout under test never reaches the host app's store.
    private func host(
        state: ShellState,
        sizeClass: UIUserInterfaceSizeClass,
        makeConversation: ConversationFactory? = nil
    ) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1180, height: 820)
        window.traitOverrides.horizontalSizeClass = sizeClass
        let destinations = ShellDestinations(makeConversation: makeConversation)
        window.rootViewController = UIHostingController(rootView: AdaptiveShellView(
            state: state, destinations: destinations, routesExternalEvents: false
        ))
        window.makeKeyAndVisible()
        self.window = window
        return window
    }

    /// The conversation screen the current layout shows: a model of the open conversation, on screen, other than the
    /// earlier layouts' (a flip builds the screen anew).
    private func shown(_ models: ModelRecorder, excluding seen: [ConversationModel]) async throws -> ConversationModel {
        let visible = { models.models.first { model in
            model.isVisible && !seen.contains { $0 === model }
        } }
        await waitUntil("the layout's conversation screen appears") { visible() != nil }
        return try XCTUnwrap(visible())
    }

    /// Waits until `condition` (over observable state) holds, re-checking on each observed change.
    private func waitUntil(_ description: String, _ condition: @escaping @MainActor () -> Bool) async {
        guard !condition() else { return }
        let met = expectation(description: description)
        let watcher = ObservationWatcher(condition: condition) { met.fulfill() }
        watcher.track()
        await fulfillment(of: [met], timeout: 10)
        watcher.cancel()
    }
}

/// The first laid-out, visible UITabBar under `view`, if any.
@MainActor
private func visibleTabBar(in view: UIView) -> UITabBar? {
    if let bar = view as? UITabBar, !bar.isHidden, bar.alpha > 0, bar.frame.height > 0, bar.window != nil {
        return bar
    }
    for subview in view.subviews {
        if let bar = visibleTabBar(in: subview) {
            return bar
        }
    }
    return nil
}

/// Collects `AdaptiveShellProbe`'s reports for one test.
@MainActor
private final class LayoutProbe {
    var layouts: [(layout: AdaptiveShellProbe.Layout, state: ObjectIdentifier)] = []
    var sidebar: CGRect?
    var rows: [String: CGRect] = [:]
    var onChange: (() -> Void)?

    init() {
        AdaptiveShellProbe.onLayout = { [weak self] layout, state in
            self?.layouts.append((layout, ObjectIdentifier(state)))
            self?.onChange?()
        }
        AdaptiveShellProbe.onSidebarFrame = { [weak self] frame in
            self?.sidebar = frame
            self?.onChange?()
        }
        AdaptiveShellProbe.onSidebarRow = { [weak self] identifier, frame in
            self?.rows[identifier] = frame
            self?.onChange?()
        }
    }
}

/// Every conversation model the hosted shell's factory built, observable so a wait can follow new screens.
@MainActor @Observable
private final class ModelRecorder {
    var models: [ConversationModel] = []

    /// A model whose store never opens (no database in the host app): the screen's composer, draft and visibility
    /// still behave as in the app, which is all the layout switch touches.
    func make(_ conversationID: String) -> ConversationModel {
        let model = ConversationModel(
            conversationID: conversationID,
            makeStore: { () throws(MsgrStorageError) -> MessageStore in throw .couldNotOpenDatabase },
            messaging: NoopConversationMessaging()
        )
        models.append(model)
        return model
    }
}

/// Re-evaluates a condition over observable state on every change it read, until it holds or is cancelled.
@MainActor
private final class ObservationWatcher {
    private let condition: @MainActor () -> Bool
    private let met: @MainActor () -> Void
    private var done = false

    init(condition: @escaping @MainActor () -> Bool, met: @escaping @MainActor () -> Void) {
        self.condition = condition
        self.met = met
    }

    func track() {
        guard !done else { return }
        let holds = withObservationTracking {
            condition()
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        if holds {
            done = true
            met()
        }
    }

    func cancel() {
        done = true
    }
}
