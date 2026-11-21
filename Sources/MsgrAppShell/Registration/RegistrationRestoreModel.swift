import Foundation
import MsgrAPI
import MsgrCore
import MsgrProtocol
import Observation

/// Where the registration Restore from backup step is.
enum RegistrationRestorePhase: Equatable {
    /// Restore from backup, or skip it.
    case offer
    /// Typing the 64-character recovery key.
    case entering
    /// Downloading, verifying and importing.
    case restoring
    /// Imported; Continue finishes registration.
    case restored
}

/// The registration Restore from backup step (MSGR-9.6-IOS), shown after the device is registered and BEFORE the
/// shell installs its services (`ShellView.installRegistration` → `makePreKeySetup`), so a restored history is in the
/// store when the tabs first read it and the protocol material is made new by the existing prekey setup.
///
/// Invariants:
/// - The key is typed as 16 groups of 4: each group keeps only alphabet characters (case-insensitive, spaces ignored,
///   anything else refused), a full group moves focus to the next, and a pasted key spreads over the groups.
/// - The typed key lives only in this model's memory: never persisted, never logged (`RecoveryKey` is redacted), and
///   cleared on success, Skip and Continue.
/// - A failure leaves registration where it was: the user may fix the key, try again or skip. Skip and Continue both
///   finish with the registered credential, exactly once.
@MainActor
@Observable
final class RegistrationRestoreModel {
    private(set) var phase: RegistrationRestorePhase = .offer
    private(set) var groups = Array(repeating: "", count: RecoveryKey.groupCount)
    private(set) var failure: BackupRestoreFailure?
    /// The group field that should have focus.
    var focusedGroup: Int?

    @ObservationIgnored private let credential: DeviceCredential
    @ObservationIgnored private let restoring: any BackupRestoring
    @ObservationIgnored private let onFinished: @MainActor (DeviceCredential) -> Void
    private var media: BackupMediaRestore?
    @ObservationIgnored private var running: Task<Result<BackupMediaRestore?, BackupRestoreFailure>, Never>?
    @ObservationIgnored private var finished = false

    init(
        credential: DeviceCredential,
        restoring: any BackupRestoring,
        onFinished: @escaping @MainActor (DeviceCredential) -> Void
    ) {
        self.credential = credential
        self.restoring = restoring
        self.onFinished = onFinished
    }

    /// The typed key, once all 64 characters form one.
    var key: RecoveryKey? {
        RecoveryKey(groups.joined())
    }

    /// Whether Continue starts a media pass (the archive held attachment pointers).
    var restoresMedia: Bool {
        media != nil
    }

    var canRestore: Bool {
        phase == .entering && key != nil
    }

    func chooseRestore() {
        guard phase == .offer else { return }
        phase = .entering
        focusedGroup = 0
    }

    /// Stores what was typed into group `index`, keeping only alphabet characters; overflow (a pasted key) continues
    /// into the following EMPTY groups only, so a character inserted into a full group never overwrites the next one —
    /// what does not fit is dropped. Focus moves on once the group is full.
    func setGroup(_ index: Int, _ typed: String) {
        guard groups.indices.contains(index), phase == .entering else { return }
        let alphabet = Set(RecoveryKey.alphabet)
        var characters = Array(RecoveryKey.normalizedGroup(typed).filter { alphabet.contains($0) })
        var position = index
        repeat {
            let take = characters.prefix(RecoveryKey.groupLength)
            groups[position] = String(take)
            characters.removeFirst(take.count)
            position += 1
        } while !characters.isEmpty && position < groups.count && groups[position].isEmpty
        failure = nil
        let last = position - 1
        if groups[last].count == RecoveryKey.groupLength, last + 1 < groups.count {
            focusedGroup = last + 1
        }
    }

    /// Restores the backup the typed key opens. Returns once it ended (restored, failed or cancelled).
    func restore() async {
        guard canRestore, let key else { return }
        phase = .restoring
        failure = nil
        let restoring = restoring
        let task = Task { () async -> Result<BackupMediaRestore?, BackupRestoreFailure> in
            do throws(BackupRestoreFailure) {
                return try await .success(restoring.restore(key))
            } catch {
                return .failure(error)
            }
        }
        running = task
        let result = await task.value
        running = nil
        switch result {
        case let .success(media):
            self.media = media
            groups = Array(repeating: "", count: RecoveryKey.groupCount)
            phase = .restored
        case let .failure(error):
            failure = error
            phase = .entering
        }
    }

    /// Stops a running restore; it imports nothing and reports `.cancelled`.
    func cancel() {
        running?.cancel()
    }

    /// Skips restoring: registration continues with an empty history.
    func skip() {
        guard phase == .offer || phase == .entering else { return }
        finish()
    }

    /// After a restore: registration continues, and the restored media are fetched in the background.
    func continueAfterRestore() {
        guard phase == .restored else { return }
        if let media {
            Task.detached { await media.run() }
        }
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        groups = Array(repeating: "", count: RecoveryKey.groupCount)
        onFinished(credential)
    }
}
