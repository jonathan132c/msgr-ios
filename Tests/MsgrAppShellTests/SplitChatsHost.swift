import AppKit
import Foundation
@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import Observation
import SwiftUI
import XCTest

/// MSGR-32.12-IOS: the registered shell's REGULAR layout (`SplitShellView`) hosted in a 1180 × 820 AppKit window — the
/// artboard's size — over a real encrypted temp database seeded with the split view artboard (`seedSplitView`), a real
/// `ChatListModel` and a real `ConversationModel` per chosen chat (over `MessageStore`, with a messaging seam that
/// sends nothing). The tests drive it through `MsgrTestProbe`: they run the EXACT closure a button holds and read the
/// values and measured frames the views rendered, so what they assert is the production views' own output
/// (AccentRender's hosting technique: an `NSHostingView` in a window).
@MainActor
final class SplitChatsHost {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    static let now = ChatListFixture.artboardNow(calendar: calendar)

    let state = ShellState()
    let chatList: ChatListModel
    let log = ConversationModelLog()
    private let directory: URL
    private let window: NSWindow
    private let hosting: NSHostingView<AnyView>
    private let adaptive: Bool
    private let size: CGSize
    private let destinations: ShellDestinations

    /// Seeds a database, builds the models and hosts `SplitShellView`; `accountMode` stands in for the idiom.
    /// MSGR-32.5-IOS: `adaptive` hosts `AdaptiveShellView` instead, whose size class the test flips with `flip(to:)`
    /// (the SwiftUI-level equivalent of a trait override: the shell reads `\.horizontalSizeClass`, never the device).
    /// MSGR-32.3-IOS: `hardwareKeyboard` stands in for the attached-keyboard signal.
    init(
        accountMode: AccountMode? = nil,
        hardwareKeyboard: HardwareKeyboardMonitor? = nil,
        size: CGSize = CGSize(width: 1180, height: 820),
        adaptive: Bool = false
    ) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplitChatsHost-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        try ChatListFixture.seedSplitView(
            into: ConversationStore(database: database), now: Self.now, calendar: Self.calendar
        )
        let now = Self.now
        let calendar = Self.calendar
        let locale = Locale(identifier: "en_US_POSIX")
        chatList = ChatListModel(
            makeStore: { ConversationStore(database: database) }, now: { now }, calendar: calendar, locale: locale,
            sleep: { _ in }
        )
        let log = log
        let destinations = ShellDestinations(
            chatList: chatList,
            makeConversation: { conversationID in
                log.record(
                    ConversationModel(
                        conversationID: conversationID, makeStore: { MessageStore(database: database) },
                        messaging: NoopConversationMessaging(), now: { now }, calendar: calendar, locale: locale
                    )
                )
            },
            accountMode: accountMode,
            hardwareKeyboard: hardwareKeyboard
        )
        self.destinations = destinations
        self.size = size
        self.adaptive = adaptive
        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = true
        let host = NSHostingView(rootView: Self.root(
            adaptive: adaptive, state: state, destinations: destinations, size: size, sizeClass: .regular
        ))
        hosting = host
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    private static func root(
        adaptive: Bool, state: ShellState, destinations: ShellDestinations, size: CGSize,
        sizeClass: UserInterfaceSizeClass
    ) -> AnyView {
        if adaptive {
            return AnyView(
                AdaptiveShellView(state: state, destinations: destinations, routesExternalEvents: false)
                    .environment(\.horizontalSizeClass, sizeClass)
                    .environment(\.msgrBlockScreenshots, false)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
            )
        }
        return AnyView(
            SplitShellView(state: state, destinations: destinations)
                .environment(state)
                .environment(\.msgrBlockScreenshots, false)
                .frame(width: size.width, height: size.height)
        )
    }

    /// Flips the hosted `AdaptiveShellView`'s size class in place (the window and every model stay).
    func flip(to sizeClass: UserInterfaceSizeClass) {
        hosting.rootView = Self.root(
            adaptive: adaptive, state: state, destinations: destinations, size: size, sizeClass: sizeClass
        )
        hosting.layoutSubtreeIfNeeded()
    }

    /// Ends the hosted session: the probe off and empty, the window closed, the models stopped, the files removed.
    func tearDown() {
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
        MsgrTestProbe.reset()
        chatList.stop()
        for model in log.models {
            model.stop()
        }
        window.close()
        try? FileManager.default.removeItem(at: directory)
    }

    /// The conversation screen of `conversationID` that is on screen and is not one of `seen` (a chat chosen again
    /// builds a NEW screen and model).
    func shown(_ conversationID: String, excluding seen: [ConversationModel] = []) -> ConversationModel? {
        log.models.first { model in
            model.conversationID == conversationID && model.isVisible && !seen.contains { $0 === model }
        }
    }

    /// The chat list model's row for `conversationID`.
    func row(_ conversationID: String) -> ChatRow? {
        chatList.rows.first { $0.id == conversationID }
    }
}

/// Every conversation model the hosted shell's factory built, observable so a wait can follow new screens.
@MainActor @Observable
final class ConversationModelLog {
    private(set) var models: [ConversationModel] = []

    func record(_ model: ConversationModel) -> ConversationModel {
        models.append(model)
        return model
    }
}

/// Re-evaluates a condition on every change of the observable state it reads AND on every `MsgrTestProbe` change, until
/// it holds: tests wait on the effect's own signal, bounded, never on a sleep.
@MainActor
final class SplitWaiter {
    private let condition: @MainActor () -> Bool
    private let expectation: XCTestExpectation
    private var done = false

    init(condition: @escaping @MainActor () -> Bool, expectation: XCTestExpectation) {
        self.condition = condition
        self.expectation = expectation
    }

    func arm() {
        guard !done else { return }
        let holds = withObservationTracking {
            condition()
        } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
        if holds {
            done = true
            expectation.fulfill()
        }
    }
}

@MainActor
extension XCTestCase {
    /// Waits (at most `timeout`) until `condition` holds, re-evaluated on every observed change and probe change.
    func waitForSplit(
        _ description: String,
        timeout: TimeInterval = 10,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        let expectation = expectation(description: description)
        let waiter = SplitWaiter(condition: condition, expectation: expectation)
        MsgrTestProbe.onChange = { waiter.arm() }
        waiter.arm()
        await fulfillment(of: [expectation], timeout: timeout)
        MsgrTestProbe.onChange = nil
    }
}
