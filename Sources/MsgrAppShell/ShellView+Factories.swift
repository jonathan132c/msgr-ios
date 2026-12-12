import MsgrAPI
import MsgrChatsFeature
import MsgrProtocol
import MsgrRegistration
import MsgrSettingsFeature
import SwiftUI

/// The registered screens' factories, kept outside the struct body so it stays within SwiftLint's type_body_length
/// (and, since MSGR-32.13-IOS, within its file_length).
extension ShellView {
    /// Invite links (MSGR-6.3-IOS): `<base>/g/<linkId>` joins the group (`POST /groups/join/{linkId}`) for the
    /// registered credential; a pending answer shows "Waiting for an admin to approve". Other URLs are ignored.
    func openInviteLink(_ url: URL) {
        let environment = AppEnvironment.launch
        guard case let .registered(credential) = route,
              let linkId = GroupInviteLink.linkId(from: url, base: environment.baseURL)
        else { return }
        groupJoin = .joining
        Task {
            groupJoin = await environment.joinGroup(linkId: linkId, credential: credential)
        }
    }

    /// The Username screen (MSGR-4.9-IOS) for the registered credential, tied to the Privacy screen's model so its
    /// Username row follows; nil before registration.
    private var usernameFactory: UsernameFactory? {
        guard case let .registered(credential) = route, let privacy else { return nil }
        return {
            AppEnvironment.launch.makeUsername(credential: credential, privacy: privacy)
        }
    }

    /// The Profile screen (MSGR-2.9-IOS) for the registered credential; nil before registration.
    private var profileFactory: ProfileFactory? {
        guard case let .registered(credential) = route else { return nil }
        return { AppEnvironment.launch.makeProfile(credential: credential) }
    }

    /// The Notifications screen (MSGR-2.9-IOS); nil before registration.
    private var notificationsFactory: NotificationsFactory? {
        guard case .registered = route else { return nil }
        return { AppEnvironment.launch.makeNotificationSetup() }
    }

    /// The Linked devices screen (MSGR-7.3-IOS) for the registered credential, tied to the Privacy screen's model so
    /// its Linked devices row follows the count; nil before registration.
    private var linkedDevicesFactory: LinkedDevicesFactory? {
        guard case let .registered(credential) = route, let privacy else { return nil }
        return {
            AppEnvironment.launch.makeLinkedDevices(credential: credential, privacy: privacy)
        }
    }

    /// Secure-backup setup (MSGR-9.3-IOS), tied to the Privacy screen's model so its Secure backups row follows; nil
    /// before registration. Enrollment and Back up now carry no device credential (a backup belongs to the recovery
    /// key); the account's aci only names this device's own messages inside the encrypted archive (MSGR-9.4-IOS).
    private var secureBackupsFactory: SecureBackupsFactory? {
        guard case let .registered(credential) = route, let privacy else { return nil }
        return {
            AppEnvironment.launch.makeBackupSetup(privacy: privacy, localAci: credential.aci, credential: credential)
        }
    }

    var destinations: ShellDestinations { // MSGR-32.1-IOS: one set of destinations for both layouts.
        ShellDestinations(
            chatList: chatList, makeConversation: conversationFactory, privacy: privacy, makeUsername: usernameFactory,
            makeProfile: profileFactory, makeNotifications: notificationsFactory,
            makeLinkedDevices: linkedDevicesFactory, makeSecureBackups: secureBackupsFactory, callHistory: callHistory,
            stories: stories, cameraQR: route.cameraQR(chatList, linkedDevicesFactory, conversationFactory)
        )
    }

    /// The conversation screens for the registered credential (MSGR-4.6-IOS), or nil before registration.
    private var conversationFactory: ConversationFactory? {
        guard case let .registered(credential) = route else { return nil }
        return { conversationID in
            AppEnvironment.launch.makeConversation(conversationID: conversationID, credential: credential)
        }
    }
}
