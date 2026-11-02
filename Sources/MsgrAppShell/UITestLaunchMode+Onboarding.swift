#if DEBUG
    import Foundation
    import MsgrCore
    import MsgrStorage

    /// DEBUG builds only: the UI-test onboarding seam (MSGR-4.19-IOS), split out of `UITestLaunchMode.swift` so that
    /// file stays under the SwiftLint file length. Compiled out of Release.
    extension UITestLaunchMode {
        /// `-msgr-ui-test-onboarding pending|pending-with-username`. Without it, every fresh UI-test store is marked
        /// onboarded, so every other registered-launch suite still lands on the tabs. `pending` leaves the store as a
        /// new registration has it (no username, onboarding not finished); `pending-with-username` stores the username
        /// `seededUsername` and leaves onboarding unfinished, proving a username alone skips onboarding.
        static let onboardingArgument = "-msgr-ui-test-onboarding"

        /// The username `pending-with-username` stores.
        static let seededUsername = "mara.42"

        /// What the launch asks onboarding to start as.
        enum OnboardingSeed: String {
            case pending
            case pendingWithUsername = "pending-with-username"
        }

        /// The onboarding seed the launch arguments ask for, or nil (onboarded).
        static func onboardingSeed(arguments: [String] = ProcessInfo.processInfo.arguments) -> OnboardingSeed? {
            guard let index = arguments.firstIndex(of: onboardingArgument), arguments.indices.contains(index + 1) else {
                return nil
            }
            return OnboardingSeed(rawValue: arguments[index + 1])
        }

        /// Seeds a FRESH UI-test store's onboarding state (a reopened pinned store keeps what it has, so a relaunch
        /// test reads what the first launch persisted).
        static func seedOnboarding(
            into database: MsgrDatabase,
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) throws(MsgrStorageError) {
            let preferences = PreferencesStore(database: database)
            switch onboardingSeed(arguments: arguments) {
            case nil:
                try preferences.writeOnboardingComplete(true)
            case .pending:
                break
            case .pendingWithUsername:
                guard let username = Username(seededUsername) else { throw .corruptRecord }
                try preferences.writeUsername(username)
            }
        }
    }
#endif
