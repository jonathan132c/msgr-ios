import XCTest

/// MSGR-4.23-IOS AC1, on a simulator against a LOCAL relay: a freshly registered account opens the pinned Note to Self
/// conversation from the chat list, sends a text, sees it with a Sent status, still sees it after the app is
/// terminated and relaunched, and the chat-list row titled Note to Self previews it.
///
/// Opt-in like `LiveMessagingUITests`: it runs only under `scripts/note-to-self-evidence.sh`, which boots msgr-server
/// on 127.0.0.1 behind TLS the simulator trusts, builds the app with `MSGR_BASE_URL` pointing at it and hands the test
/// runner `MSGR_NTS_RELAY` (the producer's https helper that serves the relay-logged verification code),
/// `MSGR_NTS_NUMBER` and `MSGR_NTS_BODY`. Without them it skips, so `make uitest` stays green on a machine without
/// the relay. No fixture launch argument is passed: the real Keychain, the real SQLCipher store and the live send path
/// (`LiveConversationMessaging` → `MessageSender`) are exercised.
///
/// The producer builds with the team's `AppIdentifierPrefix` so the app's `keychain-access-groups` entitlement names
/// `MsgrKeychain.sharedAccessGroup`; without it the real Keychain refuses the credential write on a simulator.
final class NoteToSelfLiveUITests: XCTestCase {
    /// The producer passes the text (`MSGR_NTS_BODY`) so it can scan the relay log for it afterwards.
    private static let body = ProcessInfo.processInfo.environment["MSGR_NTS_BODY"]
        ?? "Note to self \(UUID().uuidString.prefix(8))"
    private static let liveWait: TimeInterval = 60

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testANoteToSelfTextIsSentPersistsAcrossARelaunchAndPreviewsInTheChatList() throws {
        let env = ProcessInfo.processInfo.environment
        guard let helper = env["MSGR_NTS_RELAY"].flatMap(URL.init(string:)),
              let number = env["MSGR_NTS_NUMBER"]
        else {
            throw XCTSkip("Run scripts/note-to-self-evidence.sh: it sets MSGR_NTS_RELAY and MSGR_NTS_NUMBER")
        }
        let app = XCUIApplication()
        app.launch()

        try register(app, number: number, helper: helper)
        completeOnboarding(app)

        let row = app.buttons["chat-row-note-to-self"]
        XCTAssertTrue(row.waitForExistence(timeout: Self.liveWait), "the pinned Note to Self row never appeared")
        XCTAssertTrue(row.label.contains("Note to Self"), "the row is not titled Note to Self: \(row.label)")
        row.tap()

        let composer = Self.composer(in: app)
        XCTAssertTrue(composer.waitForExistence(timeout: UIWait.standard), "the conversation never opened")
        composer.tap()
        composer.typeText(Self.body)
        app.buttons["conversation-send"].tap()

        // Sent: the outgoing bubble shows the body and its status line reads "<time> · Sent".
        let messageID = try XCTUnwrap(sentMessageID(in: app), "the sent text never appeared in the conversation")
        assertSentStatus(app, messageID: messageID, "after sending")

        // Persists across an app restart: a real terminate + launch reopens the same encrypted store.
        app.terminate()
        app.launch()
        dismissSystemAlerts()
        let relaunchedRow = app.buttons["chat-row-note-to-self"]
        XCTAssertTrue(relaunchedRow.waitForExistence(timeout: Self.liveWait), "no Note to Self row after the relaunch")
        relaunchedRow.tap()
        XCTAssertTrue(
            app.staticTexts["message-body-\(messageID)"].waitForExistence(timeout: UIWait.standard),
            "the Note to Self text was gone after the relaunch"
        )
        assertSentStatus(app, messageID: messageID, "after the relaunch")

        // The chat-list row previews it.
        app.buttons["conversation-back"].tap()
        let previewed = NSPredicate(format: "value CONTAINS %@", Self.body)
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: previewed, object: relaunchedRow)],
                timeout: UIWait.standard
            ),
            .completed,
            "the Note to Self row never previewed the text (value: \(String(describing: relaunchedRow.value)))"
        )
    }

    // MARK: - Steps

    /// Registers through the real number and code screens; the code comes from the producer's helper, which reads
    /// the local relay's log sender.
    @MainActor
    private func register(_ app: XCUIApplication, number: String, helper: URL) throws {
        let field = app.textFields["registration-number-field"]
        XCTAssertTrue(field.waitForExistence(timeout: Self.liveWait), "registration never showed (a stale account?)")
        field.tap()
        field.typeText(number)
        let continueButton = app.buttons["registration-continue"]
        XCTAssertTrue(Self.waitUntilEnabled(continueButton), "Continue stayed disabled for \(number)")
        continueButton.tap()

        let codeField = app.textFields["registration-code-field"]
        XCTAssertTrue(codeField.waitForExistence(timeout: Self.liveWait), "the code screen never showed")
        let code = try Self.verificationCode(from: helper, number: number)
        codeField.tap()
        codeField.typeText(code)
        let verify = app.buttons["registration-verify"]
        XCTAssertTrue(Self.waitUntilEnabled(verify), "Verify stayed disabled")
        verify.tap()
    }

    /// The MSGR-4.19-IOS onboarding against the relay: reserve + confirm a username, skip profile and find contacts.
    @MainActor
    private func completeOnboarding(_ app: XCUIApplication) {
        let field = app.textFields["onboarding-username-field"]
        XCTAssertTrue(field.waitForExistence(timeout: Self.liveWait), "onboarding never showed after registration")
        dismissSystemAlerts()
        field.tap()
        field.typeText("nts\(UUID().uuidString.prefix(6).lowercased().filter(\.isLetter))proof")
        let next = app.buttons["onboarding-next"]
        XCTAssertTrue(Self.waitUntilEnabled(next, timeout: Self.liveWait), "the relay never reserved the username")
        next.tap()
        for step in ["onboarding-step-profile", "onboarding-step-find-contacts"] {
            XCTAssertTrue(app.staticTexts[step].waitForExistence(timeout: Self.liveWait), "no \(step)")
            dismissSystemAlerts()
            app.buttons["onboarding-skip"].tap()
        }
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: Self.liveWait), "onboarding never finished")
        dismissSystemAlerts()
    }

    /// The id of the outgoing bubble whose body is exactly the sent text (`message-body-<id>`).
    @MainActor
    private func sentMessageID(in app: XCUIApplication) -> String? {
        let prefix = "message-body-"
        let match = NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", prefix, Self.body)
        let bodyText = app.staticTexts.matching(match).firstMatch
        guard bodyText.waitForExistence(timeout: UIWait.standard) else { return nil }
        return String(bodyText.identifier.dropFirst(prefix.count))
    }

    /// Waits on the bubble's own status line until it reads "· Sent" (or later: Delivered / Read never apply here).
    @MainActor
    private func assertSentStatus(_ app: XCUIApplication, messageID: String, _ note: String) {
        let status = app.staticTexts["message-status-\(messageID)"]
        let sent = NSPredicate(format: "label ENDSWITH %@", "· Sent")
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: sent, object: status)], timeout: Self.liveWait),
            .completed,
            "\(note): the status line never read Sent (exists: \(status.exists), label: \(status.label))"
        )
    }

    // MARK: - Helpers

    /// Answers a system permission alert (notifications) if one is up, so it never covers the app.
    @MainActor
    private func dismissSystemAlerts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        guard alert.waitForExistence(timeout: 2) else { return }
        for title in ["Allow", "Don’t Allow", "Don't Allow", "OK"] where alert.buttons[title].exists {
            alert.buttons[title].tap()
            return
        }
    }

    @MainActor
    private static func composer(in app: XCUIApplication) -> XCUIElement {
        app.textViews["conversation-composer"].exists
            ? app.textViews["conversation-composer"]
            : app.textFields["conversation-composer"]
    }

    /// `GET <helper>/code?number=…`: blocks (bounded) until the relay has logged a code for `number`.
    private static func verificationCode(from helper: URL, number: String) throws -> String {
        var components = try XCTUnwrap(URLComponents(url: helper, resolvingAgainstBaseURL: false))
        components.path = "/code"
        components.queryItems = [URLQueryItem(name: "number", value: number)]
        let url = try XCTUnwrap(components.url)
        let done = DispatchSemaphore(value: 0)
        let box = CodeBox()
        let task = URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: liveWait)) { data, _, _ in
            box.code = data.flatMap { String(data: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            done.signal()
        }
        task.resume()
        XCTAssertEqual(done.wait(timeout: .now() + liveWait + 5), .success, "the code helper never answered")
        let code = try XCTUnwrap(box.code, "the code helper returned nothing")
        XCTAssertEqual(code.count, 6, "the code helper returned \(code.count) characters")
        return code
    }

    @MainActor
    private static func waitUntilEnabled(_ element: XCUIElement, timeout: TimeInterval = UIWait.standard) -> Bool {
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: element)
        return XCTWaiter().wait(for: [enabled], timeout: timeout) == .completed
    }
}

/// The helper's answer, written once by the data task before the semaphore is signalled.
private final class CodeBox: @unchecked Sendable {
    var code: String?
}
