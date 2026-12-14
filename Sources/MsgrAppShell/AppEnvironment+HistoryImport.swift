import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrRegistration
import MsgrStorage

/// The linked device's history-import wiring (MSGR-32.14-IOS, docs/history-transfer.md "Consumer").
@MainActor
extension AppEnvironment {
    /// The coordinator of this linked iPad's history import, or nil: the primary has no history to receive, and a
    /// launch with no hand-off (a relaunch, an iPad linked before this build) has no socket or key to wait with. It
    /// takes the link flow's hand-off from the process-wide slot, builds the live fetcher over the device-authenticated
    /// client and the attachment object transport, and reads/writes the ONE shared database and attachment store.
    /// A DEBUG UI-test launch gets `UITestHistoryImport`'s scripted stand-in instead (never the network).
    func makeHistoryImport(credential: DeviceCredential) -> HistoryImportCoordinator? {
        guard credential.deviceId >= DeviceLinkExchange.minimumLinkedDeviceId else { return nil }
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return UITestHistoryImport.makeCoordinator(database: database, attachments: attachmentStore)
            }
        #endif
        guard let handoff = Self.historyHandoffs.take() else { return nil }
        let launchDatabase = database
        let fetcher = LiveHistoryArchiveFetcher(
            client: MsgrClient(baseURL: baseURL, credential: credential), transport: attachmentTransport
        )
        let attachments = attachmentStore
        let coordinator = HistoryImportCoordinator(handoff: handoff) { linkStartedAt in
            guard let opened = try? launchDatabase.database() else { return nil }
            return HistoryImporter(
                fetcher: fetcher,
                attachments: attachments,
                store: HistoryImportStore(database: opened),
                now: { Int64(Date().timeIntervalSince1970 * 1000) },
                linkStartedAt: linkStartedAt
            )
        }
        coordinator.start()
        return coordinator
    }
}
