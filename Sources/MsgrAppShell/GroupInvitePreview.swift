import Foundation
import MsgrAPI
import MsgrConversationFeature
import MsgrProtocol
import Observation

/// What a join through an invite link answered (MSGR-31.12-IOS), payload-free.
enum GroupInviteJoinResult: Equatable, Sendable {
    case joined
    /// "Waiting for an admin to approve".
    case pending
    /// The link was reset or turned off: `POST /groups/join/{linkId}` answered 410 (`GroupFailure.inviteExpired`).
    case expired
    case failed
}

/// The group preview's one network action (MSGR-31.12-IOS): the join lookup, `POST /groups/join/{linkId}`. Data only,
/// so the preview's states are pinned with a stub.
protocol GroupInviteJoining: Sendable {
    func join(linkId: String) async -> GroupInviteJoinResult
}

/// Production joins: MsgrProtocol's `GroupManager.join` over the shared database (the invite-link path ShellView's
/// universal links take), with the 410 kept apart as `.expired`. The messaging pipeline is built only when Join is
/// tapped, never by opening the camera.
struct LiveGroupInviteJoining: GroupInviteJoining {
    let environment: AppEnvironment
    let credential: DeviceCredential

    func join(linkId: String) async -> GroupInviteJoinResult {
        await environment.makeLiveMessaging(credential: credential).joinInvite(linkId: linkId)
    }
}

extension LiveConversationMessaging {
    /// MSGR-31.12-IOS: joins through an invite link scanned by the camera, telling an expired link (410) apart.
    func joinInvite(linkId: String) async -> GroupInviteJoinResult {
        do {
            let outcome = try await resolve().manager.join(linkId: linkId)
            return outcome.isPending ? .pending : .joined
        } catch GroupFailure.inviteExpired {
            return .expired
        } catch {
            return .failed
        }
    }
}

/// The group preview a scanned invite link opens (MSGR-31.12-IOS): the group's name with Join — or, once the join
/// lookup says the link is gone, "This invite has expired" and NO Join. The server has no non-joining lookup route, so
/// the 410 is only observable through the join POST itself; once it is seen, Join is dropped permanently.
///
/// Invariants:
/// - Nothing is sent until Join is tapped; exactly one join request per tap, never two at once.
/// - `.expired` is terminal: Join is gone and never comes back for this link.
/// - Nothing here logs the link id.
@MainActor
@Observable
final class GroupInvitePreviewModel: Identifiable {
    enum State: Equatable {
        /// Not joined yet: Join is offered.
        case ready
        case joining
        case joined
        case pending
        case expired
        /// The join did not go through (offline, unknown link): Join is offered again.
        case failed
    }

    static let expiredText = "This invite has expired"
    static let joinedText = "You joined the group"
    /// `.failed` covers being offline too, so it never claims the link is broken (the username path's wording).
    static let failedText = "Couldn't join the group. Check your connection and try again."
    /// Shown while a join is in flight, in place of the Join button.
    static let joiningText = "Joining the group…"
    static let joinTitle = "Join"

    let id = UUID()
    /// The heading: the group's name when known, else "Group".
    let name: String
    private(set) var state: State = .ready
    @ObservationIgnored private let linkId: String
    @ObservationIgnored private let joining: any GroupInviteJoining

    init(linkId: String, name: String?, joining: any GroupInviteJoining) {
        self.linkId = linkId
        self.name = name ?? "Group"
        self.joining = joining
    }

    /// Whether Join is offered: before a join and after one that failed — never once the invite expired.
    var showsJoin: Bool {
        state == .ready || state == .failed
    }

    /// The line under the name, or nil.
    var message: String? {
        switch state {
        case .ready: nil
        case .joining: Self.joiningText
        case .joined: Self.joinedText
        case .pending: GroupInfoPresenter.pendingText
        case .expired: Self.expiredText
        case .failed: Self.failedText
        }
    }

    /// Join: one join lookup; a 410 turns the preview into the expired state.
    func join() async {
        guard showsJoin else { return }
        state = .joining
        state = switch await joining.join(linkId: linkId) {
        case .joined: .joined
        case .pending: .pending
        case .expired: .expired
        case .failed: .failed
        }
    }
}
