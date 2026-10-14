import Foundation
import MsgrAPI
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import SwiftUI

/// Invite links (MSGR-6.3-IOS): `<MSGR_BASE_URL>/g/<linkId>`, registered as a universal link
/// (`com.apple.developer.associated-domains` in project.yml) and opened by `ShellView`'s `onOpenURL`.
enum GroupInviteLink {
    /// The link id `url` carries — 32 hex characters after `/g/` on the base URL's host (lowercased) — or nil for any
    /// other URL, so a stray link can never reach `POST /groups/join`.
    static func linkId(from url: URL, base: URL) -> String? {
        guard url.scheme?.lowercased() == "https",
              let host = url.host()?.lowercased(), host == base.host()?.lowercased()
        else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2, parts[0] == "g" else { return nil }
        let id = parts[1].lowercased()
        guard id.count == 32, id.allSatisfy(\.isHexDigit) else { return nil }
        return id
    }
}

/// What opening an invite link did, as the shell shows it.
enum GroupJoinState: Equatable {
    case joining
    /// "Waiting for an admin to approve".
    case pending
    case joined
    case failed
}

extension AppEnvironment {
    /// Joins the group behind invite link `linkId` for the registered `credential` (`GroupManager.join` over the shared
    /// database). A DEBUG UI-test launch never reaches a server: it answers `.pending`.
    func joinGroup(linkId: String, credential: DeviceCredential) async -> GroupJoinState {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return .pending
            }
        #endif
        let live = LiveConversationMessaging(
            database: database,
            keychain: keychain,
            baseURL: baseURL,
            credential: credential,
            preferences: { [preferences] in preferences.current() }
        )
        guard let outcome = try? await live.join(linkId: linkId) else { return .failed }
        return outcome.isPending ? .pending : .joined
    }
}

/// New group for the Chats tab (MSGR-6.3-IOS): a `LiveConversationMessaging` built on first use.
struct LiveGroupCreator: GroupCreating {
    let messaging: LiveConversationMessaging

    func createGroup(name: String, inviteApproval: Bool) async throws -> String {
        try await messaging.createGroup(name: name, inviteApproval: inviteApproval)
    }
}

/// The non-blocking banner over the tabs while an invite link is joined: "Waiting for an admin to approve" for a
/// pending join. Tapping it dismisses it.
struct GroupJoinBanner: View {
    let state: GroupJoinState
    let onDismiss: () -> Void

    var body: some View {
        Button(action: onDismiss) {
            Text(Self.text(state))
                .font(MsgrFont.scaled(MsgrFont.bodyMedium, size: MsgrMetric.bodySize))
                .foregroundStyle(MsgrColor.text)
                .padding(.horizontal, MsgrMetric.screenPadding)
                .frame(maxWidth: .infinity, minHeight: MsgrMetric.minHitTarget)
                .background(
                    MsgrColor.surface,
                    in: RoundedRectangle(cornerRadius: MsgrMetric.groupCardCornerRadius, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, MsgrMetric.requestRowInset)
        .accessibilityIdentifier("group-join-banner")
    }

    static func text(_ state: GroupJoinState) -> String {
        switch state {
        case .joining: "Joining the group…"
        case .pending: GroupInfoPresenter.pendingText
        case .joined: "You joined the group"
        case .failed: "This invite link does not work."
        }
    }
}
