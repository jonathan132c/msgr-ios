import Foundation
import MsgrAPI
import MsgrChatsFeature
import MsgrCore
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

/// The registered shell's onboarding gate (MSGR-4.19-IOS): while `blocksTabs` the shell shows onboarding (or, for
/// the moment the stored row is read, an empty screen) INSTEAD of the tabs, so the tabs are never the first screen of
/// an account without a username. Built with the rest of a registered device's services, in both of `ShellView`'s
/// construction paths.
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

    @ObservationIgnored private let readStatus: @Sendable () async -> OnboardingStatus
    @ObservationIgnored private let makeModel: @MainActor (_ onFinished: @escaping @MainActor () -> Void)
        -> OnboardingModel

    /// `readStatus` reads the stored decision (off the main actor); `makeModel` builds the flow, whose finish calls
    /// the closure it is handed.
    init(
        readStatus: @escaping @Sendable () async -> OnboardingStatus,
        makeModel: @escaping @MainActor (_ onFinished: @escaping @MainActor () -> Void) -> OnboardingModel
    ) {
        self.readStatus = readStatus
        self.makeModel = makeModel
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
            phase = .finished
            return
        }
        phase = .onboarding(makeModel { [weak self] in self?.phase = .finished })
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
            readStatus: {
                await Task.detached(priority: .userInitiated) { OnboardingStatus.read(from: launchDatabase) }.value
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
