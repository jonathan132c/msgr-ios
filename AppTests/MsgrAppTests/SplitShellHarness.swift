@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import Observation
import SwiftUI
import UIKit
import XCTest

/// MSGR-32.12-IOS: the registered shell's adaptive root (`AdaptiveShellView`) hosted in a real 1180 × 820 `UIWindow`
/// with the horizontal size class overridden to `.regular` — the literal regular width, not a macOS stand-in — over a
/// real encrypted temp database seeded with the split view artboard (`ChatListFixture.seedSplitView`), a real
/// `ChatListModel` and a real `ConversationModel` per chosen chat. External routes are off, so nothing reaches the host
/// app's store. Tests drive it through `MsgrTestProbe` (the exact closure a button holds; the values and measured
/// frames the views rendered) and wait on the effect's own signal, bounded — an observed property or a probe change.
@MainActor
final class SplitShellHarness {
    let state = ShellState()
    let chatList: ChatListModel
    let window: UIWindow
    private let directory: URL

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// `accountMode` stands in for the device idiom (nil: the device's own).
    init(accountMode: AccountMode? = nil) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplitShellHarness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        let calendar = Self.calendar
        let now = ChatListFixture.artboardNow(calendar: calendar)
        try ChatListFixture.seedSplitView(into: ConversationStore(database: database), now: now, calendar: calendar)
        let locale = Locale(identifier: "en_US_POSIX")
        let chatList = ChatListModel(
            makeStore: { ConversationStore(database: database) }, now: { now }, calendar: calendar, locale: locale,
            sleep: { _ in }
        )
        self.chatList = chatList
        let destinations = ShellDestinations(
            chatList: chatList,
            makeConversation: { conversationID in
                ConversationModel(
                    conversationID: conversationID, makeStore: { MessageStore(database: database) },
                    messaging: NoopConversationMessaging(), now: { now }, calendar: calendar, locale: locale
                )
            },
            accountMode: accountMode
        )
        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1180, height: 820)
        window.traitOverrides.horizontalSizeClass = .regular
        window.rootViewController = UIHostingController(rootView: AdaptiveShellView(
            state: state, destinations: destinations, routesExternalEvents: false
        ))
        window.makeKeyAndVisible()
        self.window = window
    }

    /// Ends the session: the probe off and empty, the window hidden, the models stopped, the files removed.
    func tearDown() {
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
        MsgrTestProbe.reset()
        chatList.stop()
        window.isHidden = true
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Re-evaluates a condition on every change of the observable state it reads AND on every `MsgrTestProbe` change, until
/// it holds.
@MainActor
final class SplitProbeWatcher {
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
}

@MainActor
extension XCTestCase {
    /// Waits (at most 10 s) until `condition` holds, re-evaluated on every observed change and probe change.
    func waitForProbe(_ description: String, _ condition: @escaping @MainActor () -> Bool) async {
        guard !condition() else { return }
        let met = expectation(description: description)
        let watcher = SplitProbeWatcher(condition: condition) { met.fulfill() }
        MsgrTestProbe.onChange = { watcher.track() }
        watcher.track()
        await fulfillment(of: [met], timeout: 10)
        MsgrTestProbe.onChange = nil
    }
}
