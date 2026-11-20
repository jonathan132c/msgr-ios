import Foundation
import MsgrCore
import Observation

/// Secure-backup setup's state (MSGR-9.3-IOS), macOS-buildable so every behaviour is pinned by `swift test`.
///
/// Three steps, reached from the Privacy row Secure backups (design/msgr/Backups.dc.html draws step 2):
/// 1. `explain` — what a secure backup is; Continue makes the recovery key on this device.
/// 2. `saveKey` — the key in 16 groups with Copy, Password manager and Print or write down, the tier cards and the
///    acknowledgment. Turn on backups is enabled ONLY while the acknowledgment is checked.
/// 3. `confirm` — four randomly chosen groups must be re-typed; only an exact (case-insensitive, spaces ignored) match
///    of all four calls `BackupEnrolling`. Success is `done`: the Privacy row reads "Pending first backup" — never a
///    completed backup or a timestamp (MSGR-9.4-IOS uploads; only it may report On).
///
/// Invariants:
/// - The recovery key lives only in this model's memory: it is handed only to `BackupEnrolling` (which derives from
///   it and stores none of it), and it is dropped once setup succeeds or the flow is left (`discardKey()`). Copy puts
///   it on the pasteboard for 60 s, local-only.
/// - A failed confirmation or a failed enrollment never calls `onStateChanged`, so the Privacy row keeps its value.
/// - Every failure message is static; nothing here logs.
@MainActor
@Observable
public final class BackupSetupModel {
    /// The flow's steps, in order.
    public enum Step: Equatable, Sendable {
        case explain
        case saveKey
        case confirm
        case done
    }

    /// What a failed action says. Static per case: never interpolates the key.
    public enum Failure: Equatable, Sendable {
        case keyUnavailable
        case confirmationMismatch
        case couldNotTurnOn
        case configurationUnavailable
        case couldNotChangeTier

        public var message: String {
            switch self {
            case .keyUnavailable: "Could not make a recovery key on this phone. Try again."
            case .confirmationMismatch: "Those groups don't match your recovery key. Check it and try again."
            case .configurationUnavailable: "Backup settings are unavailable. Unlock this phone and try again."
            case .couldNotTurnOn: "Could not turn on backups. Check your connection and try again."
            case .couldNotChangeTier:
                "Could not change your backup tier. Your previous tier is still selected. Try again."
            }
        }
    }

    /// How many groups step 3 asks for.
    public static let confirmationCount = 4
    /// How long a copied key stays on the pasteboard.
    public static let copyExpiry: TimeInterval = 60

    /// Picks the group indexes step 3 asks for: `confirmationCount` distinct indexes in 0..<16.
    public typealias GroupPicker = @MainActor () -> [Int]

    /// Four distinct random group indexes, in ascending order.
    public static func randomGroups() -> [Int] {
        var generator = SystemRandomNumberGenerator()
        return randomGroups(using: &generator)
    }

    /// Four distinct group indexes drawn with `generator`, in ascending order.
    public static func randomGroups(using generator: inout some RandomNumberGenerator) -> [Int] {
        Array(Array(0 ..< RecoveryKey.groupCount).shuffled(using: &generator).prefix(confirmationCount)).sorted()
    }

    private final class WeakSetup {
        weak var model: BackupSetupModel?
        init(_ model: BackupSetupModel) {
            self.model = model
        }
    }

    private static var openSetups: [WeakSetup] = []

    /// Enrollment in any shell flow invalidates every other already-generated setup key immediately.
    public static func configurationChanged() {
        openSetups.removeAll { $0.model == nil }
        for setup in openSetups where setup.model?.isWorking == false {
            _ = setup.model?.refreshConfiguration()
        }
    }

    public private(set) var step: Step = .explain
    /// The configured backup's honest status. No new recovery key is shown for an existing backup.
    public private(set) var configuredState: BackupState = .off
    /// The key shown on step 2; nil before step 1's Continue and after setup.
    public private(set) var recoveryKey: RecoveryKey?
    /// The tier card picked on step 2 (Free unless the user picks the paid card); stored as an intent only.
    public var tier: BackupTier = .free
    /// Confirmed provider, independent of the tier card's pending selection.
    public private(set) var activeTier: BackupTier?
    /// "I understand that if I lose this key…": gates Turn on backups.
    public var acknowledged = false
    /// The group indexes step 3 asks for.
    public private(set) var confirmationIndexes: [Int] = []
    /// What the user typed for each asked group, in `confirmationIndexes` order.
    public var confirmationEntries: [String] = []
    /// The last failed action.
    public private(set) var failure: Failure?
    /// Whether enrollment is in flight.
    public private(set) var isWorking = false
    /// Whether the Password manager share sheet is up.
    public var isSharing = false

    @ObservationIgnored private let enroller: any BackupEnrolling
    @ObservationIgnored private let pasteboard: any RecoveryKeyPasteboard
    @ObservationIgnored private let printer: any RecoveryKeyPrinting
    @ObservationIgnored private let makeKey: () throws -> RecoveryKey
    @ObservationIgnored private let pickGroups: GroupPicker
    @ObservationIgnored private let readState: @MainActor () -> BackupSetupAvailability
    @ObservationIgnored private let onStateChanged: @MainActor (BackupState) -> Void
    @ObservationIgnored private let tierChanging: (any BackupTierChanging)?
    @ObservationIgnored private let readActiveTier: @MainActor () -> BackupTier?
    @ObservationIgnored private let readTierIntent: @MainActor () -> BackupTier?
    /// Back up now on the configured screen (MSGR-9.4-IOS); nil where no runner is wired (it is then not shown).
    @ObservationIgnored public let backupNow: BackupNowModel?
    /// Turn off on the configured screen (MSGR-9.7-IOS); nil where no lifecycle is wired (it is then not shown).
    @ObservationIgnored public let backupOff: BackupOffModel?
    /// Backups were just turned off on this screen: the first step says the stored copy was deleted.
    public private(set) var turnedOff = false

    /// `makeKey` is `RecoveryKey.generate()` in production; `pickGroups` draws step 3's groups; `onStateChanged` tells
    /// the Privacy row once setup succeeded (with `.pendingFirstBackup`) and once a Back up now upload succeeded
    /// (`.on`, MSGR-9.4-IOS — the only path to On).
    public init(
        enroller: any BackupEnrolling,
        pasteboard: any RecoveryKeyPasteboard,
        printer: any RecoveryKeyPrinting,
        makeKey: @escaping () throws -> RecoveryKey = { try RecoveryKey.generate() },
        pickGroups: @escaping GroupPicker = { BackupSetupModel.randomGroups() },
        readState: @escaping @MainActor () -> BackupSetupAvailability = { .unconfigured },
        backupNow: BackupNowModel? = nil,
        tierChanging: (any BackupTierChanging)? = nil,
        readActiveTier: @escaping @MainActor () -> BackupTier? = { nil },
        readTierIntent: @escaping @MainActor () -> BackupTier? = { nil },
        backupOff: BackupOffModel? = nil,
        onStateChanged: @escaping @MainActor (BackupState) -> Void
    ) {
        self.enroller = enroller
        self.pasteboard = pasteboard
        self.printer = printer
        self.makeKey = makeKey
        self.pickGroups = pickGroups
        self.onStateChanged = onStateChanged
        self.readState = readState
        self.backupNow = backupNow
        self.tierChanging = tierChanging
        self.readActiveTier = readActiveTier
        self.readTierIntent = readTierIntent
        self.backupOff = backupOff
        Self.openSetups.removeAll { $0.model == nil }
        Self.openSetups.append(WeakSetup(self))
        backupNow?.onSucceeded = { [weak self] in self?.backupSucceeded() }
        backupOff?.onTurnedOff = { [weak self] in self?.backupsTurnedOff() }
        _ = refreshConfiguration()
    }

    /// Whether the configured screen offers Turn off: a lifecycle is wired and backups are set up.
    public var showsTurnOff: Bool {
        backupOff != nil && step == .done && configuredState != .off
    }

    /// Turn off succeeded (the stored backup is deleted and the keys are gone): Off, back to the first step, and the
    /// Privacy row says so.
    func backupsTurnedOff() {
        configuredState = .off
        activeTier = nil
        failure = nil
        step = .explain
        turnedOff = true
        onStateChanged(.off)
    }

    /// Whether the configured screen offers Back up now: a runner is wired and backups are set up.
    public var showsBackupNow: Bool {
        backupNow != nil && step == .done && configuredState != .off
    }

    /// A Back up now upload succeeded: backups are On (the runner recorded it), and the Privacy row says so.
    func backupSucceeded() {
        configuredState = .on
        onStateChanged(.on)
    }

    // MARK: Gating

    /// Step 2's Turn on backups: only with a key, the acknowledgment checked and nothing in flight.
    public var turnOnEnabled: Bool {
        recoveryKey != nil && acknowledged && !isWorking
    }

    /// Whether every asked group matches the key (case-insensitive, spaces ignored).
    public var isConfirmed: Bool {
        guard let recoveryKey,
              confirmationIndexes.count == Self.confirmationCount,
              confirmationEntries.count == confirmationIndexes.count
        else { return false }
        return zip(confirmationIndexes, confirmationEntries).allSatisfy { index, typed in
            recoveryKey.matches(group: index, typed: typed)
        }
    }

    /// Step 3's Confirm: every field holds something and nothing is in flight.
    public var canSubmitConfirmation: Bool {
        !isWorking && confirmationEntries.count == Self.confirmationCount
            && confirmationEntries.allSatisfy { !RecoveryKey.normalizedGroup($0).isEmpty }
    }

    // MARK: Steps

    /// Step 1's Continue: makes the key (once per flow) and shows it.
    public func beginSaveKey() {
        guard !isWorking, step != .done, refreshConfiguration() else { return }
        if recoveryKey == nil {
            do {
                recoveryKey = try makeKey()
            } catch {
                failure = .keyUnavailable
                return
            }
        }
        failure = nil
        step = .saveKey
    }

    /// Step 2's Turn on backups: draws four groups and asks for them. Does nothing until acknowledged.
    public func continueToConfirmation() {
        guard refreshConfiguration(), turnOnEnabled else { return }
        let picked = pickGroups()
        guard picked.count == Self.confirmationCount,
              Set(picked).count == Self.confirmationCount,
              picked.allSatisfy({ (0 ..< RecoveryKey.groupCount).contains($0) })
        else { return }
        confirmationIndexes = picked
        confirmationEntries = Array(repeating: "", count: Self.confirmationCount)
        failure = nil
        step = .confirm
    }

    /// Step 3's Back: the key again, the acknowledgment kept.
    public func backToKey() {
        guard step == .confirm, !isWorking, refreshConfiguration() else { return }
        failure = nil
        step = .saveKey
    }

    /// Step 3's Confirm: a mismatch says so and enables nothing; a match enrolls, and only a successful enrollment
    /// reports `.pendingFirstBackup` and drops the key.
    @discardableResult
    public func confirm() async -> Bool {
        guard !isWorking, step == .confirm, refreshConfiguration(), let key = recoveryKey else { return false }
        guard isConfirmed else {
            failure = .confirmationMismatch
            return false
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try await enroller.enroll(key, tier: tier)
        } catch {
            failure = .couldNotTurnOn
            return false
        }
        failure = nil
        activeTier = readActiveTier()
        if let activeTier {
            tier = activeTier
        }
        configuredState = .pendingFirstBackup
        step = .done
        discardKey()
        onStateChanged(.pendingFirstBackup)
        return true
    }

    /// Reconcile before displaying/exporting a key and before enrollment. An unreadable or busy
    /// configuration is never evidence of a fresh installation.
    @discardableResult
    public func refreshConfiguration() -> Bool {
        guard !isWorking else { return false }
        switch readState() {
        case .unconfigured:
            if failure == .configurationUnavailable {
                failure = nil
            }
            return configuredState == .off && step != .done
        case let .configured(state):
            configuredState = state
            activeTier = readActiveTier()
            tier = activeTier ?? readTierIntent() ?? tier
            step = .done
            failure = nil
            discardKey()
            onStateChanged(state)
            return false
        case .unavailable:
            discardKey()
            step = .explain
            failure = .configurationUnavailable
            return false
        }
    }

    // MARK: Key actions (step 2)

    /// Copy recovery key: the grouped key on the pasteboard for `copyExpiry` seconds, never synced to other devices.
    public func copyKey() {
        guard !isWorking, refreshConfiguration(), let recoveryKey else { return }
        pasteboard.copy(recoveryKey.grouped, expiresAfter: Self.copyExpiry, localOnly: true)
    }

    /// Password manager: opens the share sheet with the grouped key.
    public func shareToPasswordManager() {
        guard !isWorking, refreshConfiguration(), recoveryKey != nil else { return }
        isSharing = true
    }

    /// Print or write down: opens the system print panel with the grouped key.
    public func printKey() {
        guard !isWorking, refreshConfiguration(), let recoveryKey else { return }
        printer.printPage(BackupSetupPresenter.printText(recoveryKey))
    }

    /// Revoke exports when the owning sensitive screen disappears or the app stops being active.
    public func cancelPendingExports() {
        printer.cancelPrinting()
        isSharing = false
    }

    /// The flow was left (or finished): the key and every typed group are dropped from memory.
    public func discardKey() {
        cancelPendingExports()
        recoveryKey = nil
        isSharing = false
        confirmationEntries = Array(repeating: "", count: confirmationEntries.count)
    }
}

public extension BackupSetupModel {
    /// An unactivated legacy intent can also explicitly choose and activate a provider.
    var showsTierSelection: Bool {
        tierChanging != nil && step == .done
    }

    /// The configured screen can explicitly apply a new selection. It never starts a backup as a side effect.
    var canChangeTier: Bool {
        showsTierSelection && !isWorking && backupNow?.isWorking != true
    }

    @discardableResult
    func applyTierSelection() async -> Bool {
        guard canChangeTier, let tierChanging else { return false }
        let selected = tier
        isWorking = true
        defer { isWorking = false }
        do {
            let granted = try await tierChanging.changeTier(to: selected)
            activeTier = granted
            tier = granted
            failure = nil
            await backupNow?.load()
            return true
        } catch {
            if let activeTier {
                tier = activeTier
            }
            failure = .couldNotChangeTier
            return false
        }
    }
}
