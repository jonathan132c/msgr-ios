import Foundation
import MsgrAPI
import MsgrChatsFeature
import MsgrCore
import MsgrSettingsFeature
import Observation

/// The post-registration onboarding (MSGR-4.19-IOS): username entry, then profile setup, then find contacts, in that
/// order. macOS-buildable so every behaviour is pinned by `swift test`.
///
/// Invariants:
/// - The username step cannot be skipped (`canSkip` is false there) and its Next stays disabled until the entered
///   nickname is confirmed AVAILABLE: the server reserved `nickname.NN` for it (`UsernameManaging.reserve` — the relay
///   has no check-only route). A refused name, no free number or an unreachable server keeps Next disabled with a
///   static message; editing the field drops the reservation and disables Next again. A late answer for an entry the
///   user has since changed is ignored.
/// - Next on the username step confirms the reservation (2xx) and stores the username on this device BEFORE moving
///   on; a failed local save stays on the step (Next retries the save, not the server).
/// - Profile setup and find contacts each have a Back to the previous step (writing nothing) and an explicit Skip.
///   Skipping writes nothing for that step, so skipping both completes onboarding with only the username set.
/// - Finishing (skip or fill-in) runs `markComplete` (the persisted `onboarding_complete` flag) before `onFinished`;
///   a failed write is reported and onboarding stays up, so a relaunch can never silently re-show or skip it.
/// - Every message is static: the typed name is never interpolated into one, and nothing here logs.
@MainActor
@Observable
final class OnboardingModel {
    /// The steps, in order.
    enum Step: Equatable, Sendable {
        case username
        case profile
        case findContacts
        case done
    }

    /// What the username step or a failed finish says. Static per case: never interpolates the name.
    enum Failure: Equatable, Sendable {
        case invalidNickname
        case nameNotAllowed
        case unavailable
        case expired
        case couldNotReach
        case couldNotSave
        case couldNotFinish

        var message: String {
            switch self {
            case .invalidNickname: "Use 3 to 32 letters, numbers or _, not starting with a number."
            case .nameNotAllowed: "That name can't be used"
            case .unavailable: "That username isn't available, try another"
            case .expired: "That reservation expired. Try again."
            case .couldNotReach: "Could not reach the server. Try again."
            case .couldNotSave: "Could not save your username. Try again."
            case .couldNotFinish: "Could not finish setting up. Try again."
            }
        }
    }

    /// How long typing must pause before the entry is checked.
    static let availabilityPause: Duration = .milliseconds(400)

    private(set) var step: Step = .username
    /// The username field: the nickname without its digits.
    var nicknameEntry = "" {
        didSet {
            guard nicknameEntry != oldValue else { return }
            if let pending, pending.username.nickname.value != Nickname(nicknameEntry)?.value {
                self.pending = nil
            }
            checkGeneration += 1
            isChecking = false
            failure = nil
        }
    }

    /// The reservation the current entry holds: the server's "available".
    private(set) var pending: UsernameReservation?
    /// The username the server confirmed on Next (kept while a failed local save is retried).
    private(set) var confirmed: Username?
    private(set) var failure: Failure?
    /// Whether the current entry is being checked.
    private(set) var isChecking = false
    /// Whether Next's request is in flight.
    private(set) var isWorking = false

    /// The profile setup step's model (the Profile screen's own, MsgrSettingsFeature).
    let profile: ProfileModel
    /// The find contacts step's model (New message's own, MsgrChatsFeature); nil where this launch has no discovery.
    let findContacts: FindContactsModel?

    @ObservationIgnored private var checkGeneration = 0
    @ObservationIgnored private let manager: any UsernameManaging
    @ObservationIgnored private let store: any UsernameStoring
    @ObservationIgnored private let markComplete: @MainActor () throws -> Void
    @ObservationIgnored private let onUsernameChanged: @MainActor (Username) -> Void
    @ObservationIgnored private let onFinished: @MainActor () -> Void
    @ObservationIgnored private let pause: @Sendable (Duration) async throws -> Void

    /// `markComplete` persists the completion flag; `onUsernameChanged` tells the Privacy screen's Username row;
    /// `onFinished` hands the shell back to the tabs. `pause` is the typing debounce's sleeper.
    init(
        manager: any UsernameManaging,
        store: any UsernameStoring,
        profile: ProfileModel,
        findContacts: FindContactsModel?,
        markComplete: @escaping @MainActor () throws -> Void,
        onUsernameChanged: @escaping @MainActor (Username) -> Void = { _ in },
        onFinished: @escaping @MainActor () -> Void,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.manager = manager
        self.store = store
        self.profile = profile
        self.findContacts = findContacts
        self.markComplete = markComplete
        self.onUsernameChanged = onUsernameChanged
        self.onFinished = onFinished
        self.pause = pause
    }

    /// The step's position, 1-based, for "Step n of 3".
    var stepNumber: Int {
        switch step {
        case .username: 1
        case .profile: 2
        case .findContacts, .done: 3
        }
    }

    /// The read-only `.NN` after the field: the confirmed or reserved username's digits; empty otherwise.
    var suffix: String {
        (confirmed ?? pending?.username)?.suffix ?? ""
    }

    /// Whether the entry is confirmed available (the server holds `nickname.NN` for it).
    var isAvailable: Bool {
        confirmed != nil || pending != nil
    }

    /// Whether Next is enabled. On the username step only once the entry is available.
    var canAdvance: Bool {
        switch step {
        case .username: isAvailable && !isWorking && !isChecking
        case .profile: profile.phase == .ready && !isWorking
        case .findContacts: !isWorking
        case .done: false
        }
    }

    /// Whether the step offers Skip: never on the username step.
    var canSkip: Bool {
        (step == .profile || step == .findContacts) && !isWorking
    }

    /// Whether the step offers Back to the previous one (the design's chevron): profile setup and find contacts only.
    var canGoBack: Bool {
        (step == .profile || step == .findContacts) && !isWorking
    }

    /// Back: find contacts returns to profile setup, profile setup to the username step. Nothing is written or undone:
    /// a confirmed username stays confirmed (its field stays locked and Next only moves on again), and an unsaved
    /// profile edit stays in the profile model.
    func back() {
        guard canGoBack else { return }
        switch step {
        case .findContacts:
            step = .profile
        case .profile:
            step = .username
        case .username, .done:
            return
        }
        failure = nil
    }

    /// Profile setup's load (the step's `.task`): reads the stored profile only the FIRST time the step appears, so
    /// coming back to it (Skip, then Back) keeps what the user typed instead of reloading over it.
    func loadProfile() async {
        guard profile.phase == .loading else { return }
        await profile.load()
    }

    /// The field's debounced check: waits for typing to pause, then checks. A cancelled wait (the entry changed again)
    /// checks nothing.
    func checkAvailabilityAfterPause() async {
        do {
            try await pause(Self.availabilityPause)
        } catch {
            return
        }
        await checkAvailability()
    }

    /// Asks the server to reserve the entry. An empty entry checks nothing; one the server's rule refuses never leaves
    /// the device. While a check is in flight (always for the current entry: an edit clears `isChecking`), a second
    /// one — Return pressed inside the typing pause, then the debounce waking — sends nothing, so one entry is never
    /// reserved twice.
    func checkAvailability() async {
        guard step == .username, confirmed == nil, !isChecking, !nicknameEntry.isEmpty else { return }
        guard let nickname = Nickname(nicknameEntry) else {
            failure = .invalidNickname
            return
        }
        if let pending, pending.username.nickname.value == nickname.value {
            return
        }
        checkGeneration += 1
        let generation = checkGeneration
        isChecking = true
        do {
            let reservation = try await manager.reserve(nickname)
            guard generation == checkGeneration else { return }
            pending = reservation
            failure = nil
        } catch {
            guard generation == checkGeneration else { return }
            failure = Self.failure(error)
        }
        isChecking = false
    }

    /// Next: confirms and stores the username, saves a changed profile, or finishes.
    func next() async {
        guard canAdvance else { return }
        switch step {
        case .username:
            await confirmUsername()
        case .profile:
            await saveProfile()
        case .findContacts:
            finish()
        case .done:
            break
        }
    }

    /// Skip: moves past profile setup or find contacts without writing anything for it.
    func skip() {
        guard canSkip else { return }
        switch step {
        case .profile:
            step = .findContacts
        case .findContacts:
            finish()
        case .username, .done:
            break
        }
    }

    /// A contact chosen in find contacts opened its conversation: onboarding is done.
    func contactOpened() {
        guard step == .findContacts else { return }
        finish()
    }

    private func confirmUsername() async {
        isWorking = true
        defer { isWorking = false }
        let username: Username
        if let confirmed {
            username = confirmed
        } else {
            guard let reservation = pending else { return }
            do {
                username = try await manager.confirm(reservation)
            } catch {
                if error == .reservationExpired {
                    pending = nil
                }
                failure = Self.failure(error)
                return
            }
            pending = nil
            confirmed = username
            onUsernameChanged(username)
        }
        do {
            try store.saveUsername(username)
        } catch {
            failure = .couldNotSave
            return
        }
        failure = nil
        step = .profile
    }

    private func saveProfile() async {
        if profile.hasChanges {
            isWorking = true
            await profile.save()
            isWorking = false
            // "Saved on this phone" is not a failure: the shell uploads it later.
            guard !profile.messageIsFailure else { return }
        }
        step = .findContacts
    }

    private func finish() {
        do {
            try markComplete()
        } catch {
            failure = .couldNotFinish
            return
        }
        failure = nil
        step = .done
        onFinished()
    }

    private static func failure(_ error: UsernameFailure) -> Failure {
        switch error {
        case .nameNotAllowed: .nameNotAllowed
        case .noFreeDiscriminator: .unavailable
        case .reservationExpired: .expired
        case .malformedResponse, .request: .couldNotReach
        }
    }
}
