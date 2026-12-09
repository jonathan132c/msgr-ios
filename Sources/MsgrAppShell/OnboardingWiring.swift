import Foundation
import MsgrAPI
import MsgrChatsFeature
import MsgrCore
import MsgrRegistration
import MsgrSettingsFeature
import MsgrStorage
import Observation

/// Whether a registered launch shows onboarding (MSGR-4.19-IOS), decided from the stored `preferences` row.
enum OnboardingStatus: Equatable, Sendable {
    /// No username and onboarding never finished: onboarding is the first screen.
    case needed
    /// A username is set, or onboarding finished before: straight to the tabs.
    case notNeeded
    /// The row could not be read. The tabs show (their own screens report the unreadable store) rather than a flow
    /// that could not save anything either.
    case unreadable

    /// The routing rule: a confirmed username alone is enough to skip onboarding, as is a finished one.
    static func decide(username: Username?, onboardingComplete: Bool) -> OnboardingStatus {
        username == nil && !onboardingComplete ? .needed : .notNeeded
    }

    /// Reads the decision from `database`. Blocking: call it off the main actor.
    static func read(from database: LaunchDatabase) -> OnboardingStatus {
        do {
            let store = try PreferencesStore(database: database.database())
            return try decide(username: store.readUsername(), onboardingComplete: store.readOnboardingComplete())
        } catch {
            return .unreadable
        }
    }
}

/// This install's memo that onboarding is settled for the current registration (MSGR-4.19-IOS): set once the stored
/// row said "not needed" or onboarding finished, both of which never revert for an account (the username upsert never
/// clears it and `onboarding_complete` is never reset). With it set, a launch shows the tabs at once instead of
/// waiting for the encrypted database's open (SQLCipher, the expiry purge and the orphan sweep) just to re-read the
/// row. It holds one boolean and nothing about the account; a new registration clears it.
protocol OnboardingLaunchMemo: Sendable {
    var isSettled: Bool { get }
    func markSettled()
    func clear()
}

/// The production memo: one boolean in the app's standard defaults (deleted with the app, so a reinstall re-reads
/// the row once).
struct DefaultsOnboardingLaunchMemo: OnboardingLaunchMemo {
    static let key = "msgr.onboarding.settled"

    var isSettled: Bool {
        UserDefaults.standard.bool(forKey: Self.key)
    }

    func markSettled() {
        UserDefaults.standard.set(true, forKey: Self.key)
    }

    func clear() {
        UserDefaults.standard.removeObject(forKey: Self.key)
    }
}

/// The registered shell's onboarding gate (MSGR-4.19-IOS): while `blocksTabs` the shell shows onboarding (or, for
/// the moment the stored row is read, an empty screen) INSTEAD of the tabs, so the tabs are never the first screen of
/// an account without a username. Built with the rest of a registered device's services, in both of `ShellView`'s
/// construction paths. A settled `memo` opens the tabs at once, without reading the row.
@MainActor
@Observable
final class OnboardingGate {
    enum Phase {
        /// Reading the stored row.
        case checking
        case onboarding(OnboardingModel)
        /// Not needed, or completed: the tabs show.
        case finished
    }

    private(set) var phase: Phase = .checking

    @ObservationIgnored private let memo: (any OnboardingLaunchMemo)?
    @ObservationIgnored private let readStatus: @Sendable () async -> OnboardingStatus
    @ObservationIgnored private let makeModel: @MainActor (_ onFinished: @escaping @MainActor () -> Void)
        -> OnboardingModel

    /// `memo` remembers a settled decision across launches (nil: always read the row); `readStatus` reads the stored
    /// decision (off the main actor); `makeModel` builds the flow, whose finish calls the closure it is handed.
    init(
        memo: (any OnboardingLaunchMemo)? = nil,
        readStatus: @escaping @Sendable () async -> OnboardingStatus,
        makeModel: @escaping @MainActor (_ onFinished: @escaping @MainActor () -> Void) -> OnboardingModel
    ) {
        self.memo = memo
        self.readStatus = readStatus
        self.makeModel = makeModel
        if memo?.isSettled == true {
            phase = .finished
        }
    }

    /// Whether the tabs must stay hidden.
    var blocksTabs: Bool {
        if case .finished = phase {
            return false
        }
        return true
    }

    /// Reads the stored decision once and opens onboarding or the tabs.
    func resolve() async {
        guard case .checking = phase else { return }
        let status = await readStatus()
        guard case .checking = phase else { return }
        guard status == .needed else {
            // An unreadable row settles nothing: the next launch reads it again.
            if status == .notNeeded {
                memo?.markSettled()
            }
            phase = .finished
            return
        }
        let memo = memo
        phase = .onboarding(makeModel { [weak self] in
            memo?.markSettled()
            self?.phase = .finished
        })
    }
}

@MainActor
extension AppEnvironment {
    /// The onboarding gate for `credential` (MSGR-4.19-IOS): the decision is read from the shared database off the
    /// main actor; the flow reserves and confirms through `makeUsernameManager` (a DEBUG UI-test launch's stub never
    /// reaches a server), stores the username like the Username screen, edits the profile through `makeProfile`,
    /// finds contacts through `makeContactDiscovery` and persists completion with
    /// `PreferencesStore.writeOnboardingComplete`. `privacy`'s Username row hears the confirmed name.
    func makeOnboarding(credential: DeviceCredential, privacy: PrivacySettingsModel?) -> OnboardingGate {
        let launchDatabase = database
        return OnboardingGate(
            memo: onboardingLaunchMemo,
            readStatus: {
                // MSGR-32.2-IOS: a linked iPad (deviceId >= 2) never claims a username; the phone owns it.
                guard credential.deviceId < DeviceLinkExchange.minimumLinkedDeviceId else { return .notNeeded }
                let read = Task.detached(priority: .userInitiated) { OnboardingStatus.read(from: launchDatabase) }
                return await read.value
            },
            makeModel: { onFinished in
                OnboardingModel(
                    manager: makeUsernameManager(credential: credential),
                    store: UsernamePreferenceStore(database: launchDatabase),
                    profile: makeProfile(credential: credential),
                    findContacts: makeOnboardingFindContacts(credential: credential),
                    markComplete: {
                        try PreferencesStore(database: launchDatabase.database()).writeOnboardingComplete(true)
                    },
                    onUsernameChanged: { [weak privacy] username in privacy?.setUsername(username) },
                    onFinished: onFinished
                )
            }
        )
    }

    /// The launch memo, or nil in a DEBUG UI-test launch: each UI test's throwaway store decides its own route, so a
    /// memo left by an earlier run never skips the onboarding a test seeded.
    var onboardingLaunchMemo: (any OnboardingLaunchMemo)? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        return DefaultsOnboardingLaunchMemo()
    }

    /// Forgets the memo: a new registration (or a re-register) is a new account, whose row must be read again.
    func forgetOnboardingSettled() {
        onboardingLaunchMemo?.clear()
    }

    /// Find contacts for the onboarding step, or nil where this launch has no discovery. Choosing a contact opens
    /// (creating when needed) its direct conversation in the shared database, remembering its address-book name like
    /// New message's Find contacts (MSGR-2.12-IOS).
    private func makeOnboardingFindContacts(credential: DeviceCredential) -> FindContactsModel? {
        guard let discovering = makeContactDiscovery(credential: credential) else { return nil }
        let launchDatabase = database
        return FindContactsModel(
            discovering: discovering,
            openSettings: { Self.openSystemSettings() },
            open: { aci, contactName in
                try? ConversationStore(database: launchDatabase.database())
                    .openOrCreateDirectConversation(aci: aci, knownContactName: contactName)
            }
        )
    }
}
