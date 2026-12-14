import Foundation
import MsgrStorage

/// Sends the account-state changes that never pass through `MessageSender` (MSGR-7.5-IOS,
/// docs/linked-account-state.md) — Delete for me, the chat folders, the account-wide privacy toggles and
/// (MSGR-18.5-IOS)
/// the private contact nicknames, queued by
/// MsgrStorage's `AccountStateStore` — to this account's other devices, through the same own-device fan-out as every
/// sync (`syncAccountState`). The
/// feature modules that make those writes (MsgrConversationFeature, MsgrChatsFeature, MsgrSettingsFeature) never link
/// MsgrProtocol: they only write the encrypted store, and this publisher, installed by the shell, picks the change up.
///
/// Invariants:
/// - A queued publication is dropped only after it was sent (or there was no other device to send it to); a failed
///   send keeps it and every later one, in order, for the next run — so an offline spell or a crash loses nothing.
/// - It publishes only what `AccountStateStore` queued: account-wide changes. A local-only conversation deletion, a
///   per-device setting or a message expiring never reaches it.
/// - An actor; nothing here logs.
public actor AccountStatePublisher {
    let sender: any AccountStateSyncing
    let store: AccountStateStore
    let clock: PreKeyClock
    private var observation: Task<Void, Never>?

    public init(sender: any AccountStateSyncing, store: AccountStateStore, clock: PreKeyClock = .system) {
        self.sender = sender
        self.store = store
        self.clock = clock
    }

    /// Queues any local folder / privacy change and sends every queued publication, oldest first, stopping at the
    /// first failed send. Returns how many were completed.
    @discardableResult
    public func publishPending() async -> Int {
        guard let pending = try? store.pendingPublications(now: Int64(clamping: clock.nowMilliseconds)) else {
            return 0
        }
        var completed = 0
        for publication in pending {
            guard let (outboxID, state) = await document(for: publication) else { continue }
            switch await sender.syncAccountState(state) {
            case .sent, .notNeeded:
                guard (try? store.complete(outboxID: outboxID)) != nil else { return completed }
                completed += 1
            case .failed:
                return completed
            }
        }
        return completed
    }

    /// Publishes now and after every local change `AccountStateStore` observes, until `stop()`. Idempotent.
    public func start() {
        guard observation == nil else { return }
        let changes = store.localChanges()
        observation = Task { [weak self] in
            do {
                for try await _ in changes {
                    guard let self else { return }
                    await publishPending()
                }
            } catch {
                // The observation's read failed; the next start (a new delivery build) observes again.
            }
        }
    }

    /// Whether `start()` ran (and `stop()` has not): the signal that the channel's start gate opened.
    public var isStarted: Bool {
        observation != nil
    }

    /// Stops observing.
    public func stop() {
        observation?.cancel()
        observation = nil
    }

    /// `stop()`, returning only once the observation has ended: no read of the store is left in flight (a test about
    /// to remove the database's directory waits on this signal instead of racing the cancellation).
    func stopAndWait() async {
        let ending = observation
        stop()
        await ending?.value
    }

    /// One publication's queue id and the document it sends.
    private typealias Outgoing = (outboxID: Int64, state: ContentDocument.AccountState)

    /// The document one publication sends, with its queue id. A deletion of this account's own message names this
    /// account's aci as the author; without a credential nothing can be sent.
    private func document(for publication: AccountStateStore.Publication) async -> Outgoing? {
        switch publication {
        case let .delete(outboxID, targetTimestamp, targetAuthorAci):
            let ownAci = await sender.ownAci()
            guard let author = targetAuthorAci ?? ownAci else { return nil }
            let timestamp = await sender.accountStateTimestamp()
            return (
                outboxID,
                .deleteSync(
                    timestamp: timestamp,
                    target: ContentDocument.Target(timestamp: targetTimestamp, authorAci: author.lowercased())
                )
            )
        case let .folders(outboxID, folders, timestamp):
            return (outboxID, .folderSync(timestamp: timestamp, folders: folders))
        case let .privacy(outboxID, privacy, timestamp):
            return (outboxID, .privacySync(timestamp: timestamp, privacy: privacy))
        case let .nickname(outboxID, peerAci, nickname, timestamp):
            // MSGR-18.5-IOS: own devices only (`syncAccountState`), never the peer.
            return (outboxID, .nicknameSync(timestamp: timestamp, peerAci: peerAci.lowercased(), nickname: nickname))
        }
    }
}
