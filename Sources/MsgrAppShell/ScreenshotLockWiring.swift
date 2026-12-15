import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrStorage

extension AppEnvironment {
    /// The ONE lock-feedback reporter of a registered account (MSGR-33.16-IOS, docs/content-schema.md "Lock feedback"):
    /// it watches the shared database for chats whose lock state on this device changed and sends each peer its
    /// `screenshotLock` through ONE lazily built `MessageSender` (`storyMessageSender`: the same database, keychain and
    /// credential). Nil in a DEBUG UI-test launch (no network) and without a credential. Only the app builds one — the
    /// Notification Service Extension never does — and the shell activates it with the other foreground services.
    /// `client` replaces the authenticated relay client (tests).
    func makeScreenshotLockReporter(
        credential: DeviceCredential?,
        client: MsgrClient? = nil
    ) -> ScreenshotLockReporter? {
        guard let makeSender = storyMessageSender(credential: credential, client: client) else { return nil }
        let database = database
        return ScreenshotLockReporter(
            makeStore: { try MessageStore(database: database.database()) },
            makeSender: makeSender
        )
    }
}
