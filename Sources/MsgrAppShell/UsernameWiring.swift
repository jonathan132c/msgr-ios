import Foundation
import MsgrAPI
import MsgrChatsFeature
import MsgrCore
import MsgrSettingsFeature
import MsgrStorage

/// The Username screen's storage (MSGR-4.9-IOS): the `preferences.username` column of the one shared database, through
/// `PreferencesStore`. Opening the database lazily, like every other consumer of `LaunchDatabase`.
struct UsernamePreferenceStore: UsernameStoring {
    let database: LaunchDatabase

    func loadUsername() throws -> Username? {
        try PreferencesStore(database: database.database()).readUsername()
    }

    func saveUsername(_ username: Username?) throws {
        try PreferencesStore(database: database.database()).writeUsername(username)
    }
}

/// New message's username lookup over MsgrAPI (MSGR-4.9-IOS): `UsernameManager.lookup` sends only the SHA-256 of the
/// canonical name. A 404 is `.notFound`; any failure is `.failed`. Nothing here logs the name or the aci.
struct LiveUsernameResolver: UsernameResolving {
    let manager: any UsernameManaging

    func aci(for username: Username) async -> UsernameResolution {
        do {
            guard let aci = try await manager.lookup(username) else { return .notFound }
            return .found(aci: aci)
        } catch {
            return .failed
        }
    }
}

extension AppEnvironment {
    /// The Username screen's model (MSGR-4.9-IOS) for the registered `credential`: reserve / confirm / delete through
    /// an authenticated `MsgrClient`, the confirmed name stored in the shared database, Copy on the system pasteboard
    /// and the share link under `MSGR_BASE_URL` (the same root the API uses). It starts from, and keeps updating,
    /// `privacy`'s Username row, and reads its Who can see my number for the Nobody warning. A DEBUG UI-test launch
    /// reserves and confirms without a server (`UITestLaunchMode.UsernameService`).
    @MainActor
    func makeUsername(credential: DeviceCredential, privacy: PrivacySettingsModel) -> UsernameModel {
        UsernameModel(
            manager: makeUsernameManager(credential: credential),
            store: UsernamePreferenceStore(database: database),
            pasteboard: Self.makePasteboard(),
            linkBase: baseURL,
            initial: privacy.account.username.flatMap(Username.init),
            numberVisibility: { [weak privacy] in privacy?.preferences.numberVisibility ?? .nobody },
            onUsernameChanged: { [weak privacy] username in privacy?.setUsername(username) }
        )
    }

    /// The username routes for `credential`; a DEBUG UI-test launch's stub never reaches a server.
    func makeUsernameManager(credential: DeviceCredential) -> any UsernameManaging {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return UITestLaunchMode.UsernameService()
            }
        #endif
        return UsernameManager(client: MsgrClient(baseURL: baseURL, credential: credential))
    }

    /// The system pasteboard (also the camera's Copy, MSGR-31.12-IOS); none on the macOS package build.
    static func makePasteboard() -> any UsernamePasteboard {
        #if canImport(UIKit)
            SystemUsernamePasteboard()
        #else
            NoUsernamePasteboard()
        #endif
    }
}

#if !canImport(UIKit)
    /// Where UIKit does not exist (the macOS package build) there is no system pasteboard to copy to.
    private struct NoUsernamePasteboard: UsernamePasteboard {
        func copy(_: String, expiresAfter _: TimeInterval, localOnly _: Bool) {}
    }
#endif
