import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrRegistration
import MsgrStorage

/// What a run opens before it drains (MSGR-4.21-IOS): the container, the registration, the relay client and the
/// shared database, opened `openExisting` only.
struct OpenedRunStore {
    let root: URL
    let credential: DeviceCredential
    let client: MsgrClient
    let database: MsgrDatabase
}

/// MSGR-4.32-IOS: the steps of a run that answer `.failed` before any rewrite, each recording its fixed cause in
/// `failure` (first cause wins), so the original alert's reason can be told apart in Console.app.
extension ExtensionDelivery {
    /// Why `run` answered `.failed` (the original alert): `.drainExpired` when it ended stopped by expiry; otherwise
    /// the first recorded cause, or `.storeFailed` for a store read / mark that failed after the drain.
    public func failureReason() -> NotificationBodyReason {
        failure ?? NotificationBodyReason(.storeFailed)
    }

    func failed(_ reason: NotificationBodyReason) -> ExtensionOutcome {
        failure = failure ?? reason
        return .failed
    }

    /// Resumes storage and opens what the run needs, in the order the original single guard checked it: container,
    /// registration, client, database. Nil (cause recorded) when stopped or anything is missing.
    func openForRun() -> OpenedRunStore? {
        guard !stopped else { return nil }
        environment.resumeDatabase()
        guard !stopped else { return nil }
        let root: URL
        do {
            root = try environment.containerRoot()
        } catch {
            return record(NotificationBodyReason(.storeOpenFailed, error: error))
        }
        let launch = CredentialStore(keychain: environment.keychain).inspectLaunch()
        guard case let .registered(credential) = launch.state else {
            return record(NotificationBodyReason(.keychainUnavailable, errorType: launch.reason.rawValue))
        }
        guard let client = environment.makeClient(credential) else {
            return record(NotificationBodyReason(.clientUnavailable))
        }
        do {
            let database = try MsgrDatabase.openExisting(
                at: SharedContainer.databaseURL(in: root),
                keychain: environment.keychain
            )
            return OpenedRunStore(root: root, credential: credential, client: client, database: database)
        } catch {
            return record(NotificationBodyReason(.storeOpenFailed, error: error))
        }
    }

    /// The drain, accepted only when it stored new text or completed with nothing unannounced; nil (cause recorded)
    /// for a stopped run, a thrown drain, an incomplete drain or one that stored something no text announces.
    func drainForRun(_ coordinator: DeliveryCoordinator) async -> DrainResult? {
        guard !stopped else { return nil }
        let drained: DrainResult
        do {
            drained = try await coordinator.drain(budget: environment.drainBudget)
        } catch {
            return record(NotificationBodyReason(.drainFailed, error: error))
        }
        guard !stopped else { return nil }
        guard !drained.newTexts.isEmpty || (drained.completed && !drained.storedUnannounced) else {
            return record(NotificationBodyReason(drained.completed ? .storedUnannounced : .drainIncomplete))
        }
        return drained
    }

    private func record<Value>(_ reason: NotificationBodyReason) -> Value? {
        failure = failure ?? reason
        return nil
    }
}
