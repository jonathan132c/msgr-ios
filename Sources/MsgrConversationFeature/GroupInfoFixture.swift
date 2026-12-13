#if DEBUG
    import Foundation
    import MsgrStorage

    /// DEBUG builds only: the Group artboard (design/msgr/Group.dc.html) as seed data — the "Tenants Union" group
    /// conversation written through `GroupStore` / `MessageStore` like any other writer, and the info screen's
    /// `GroupInfo` (248 members, the four permissions, invite link with admin approval, 4 weeks, You and Ines Vidal as
    /// admins). Shared by the XCTests and the `-msgr-ui-test-chats group` UI-test launch. Compiled out of Release.
    public enum GroupInfoFixture {
        /// Chosen so its avatar tint is the artboard's `#3A2A1C` / `#FFB199` (`MsgrColor.avatarTints[2]`).
        public static let conversationID = "tenants-union-group"
        public static let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"
        public static let name = "Tenants Union"
        public static let description = "Building updates and meeting notes"
        /// The artboard's member count; the seeded roster holds only the members the artboard lists.
        public static let memberCount = 248
        /// 4 weeks.
        public static let timerSeconds = 2_419_200
        /// The UI-test registration's aci (`UITestLaunchMode`), so the seeded roster marks "You".
        public static let ownAci = "00000000-0000-4000-8000-000000000001"
        /// Ines's (made-up) aci; it never reaches the screen.
        public static let inesAci = "1c9d2e3f-4a5b-4c6d-8e7f-0a1b2c3d4e5f"
        /// Chosen so Ines's tile is the artboard's `#1C2F3A` / `#9BD3F5` (`MsgrColor.avatarTints[3]`).
        public static let inesMemberID = "ines-vidal"
        public static let inviteLink = URL(string: "https://msgr.example/g/0123456789abcdef0123456789abcdef")

        /// The artboard's permissions: Edit group info and Pin messages admins only, the rest all members.
        public static let permissions = GroupPermissions(
            addMembers: .members,
            sendMessages: .members,
            editInfo: .admins,
            pinMessages: .admins
        )

        /// What the info screen shows for the artboard group.
        public static var info: GroupInfo {
            GroupInfo(
                name: name,
                description: description,
                memberCount: memberCount,
                permissions: permissions,
                inviteLink: inviteLink,
                inviteLinkApproval: true,
                timerSeconds: timerSeconds,
                members: [
                    GroupInfoMember(
                        id: "you",
                        name: GroupInfoPresenter.you,
                        label: "Floor 3 rep",
                        isAdmin: true,
                        isSelf: true,
                        allowsScreenshots: false
                    ),
                    GroupInfoMember(
                        id: inesMemberID,
                        name: "Ines Vidal",
                        label: "Treasurer",
                        isAdmin: true,
                        isSelf: false,
                        allowsScreenshots: false
                    ),
                ],
                requests: [],
                isAdmin: true,
                isPending: false
            )
        }

        /// Writes the artboard group conversation into a database: the group (key-less: the fixture never sends) and
        /// three rows — "Ines added Priya", Ines's "Meeting moved to Thursday at 7" and "You changed the group name".
        public static func seed(
            groups: GroupStore,
            conversations: ConversationStore,
            now: Date
        ) throws(MsgrStorageError) {
            let conversation = try groups.save(
                GroupRecord(
                    id: groupID,
                    key: nil,
                    revision: 1,
                    name: name,
                    description: description,
                    timerSeconds: timerSeconds,
                    permissions: permissions,
                    inviteLinkApproval: true,
                    members: [
                        GroupMember(aci: ownAci, role: .admin, label: "Floor 3 rep"),
                        GroupMember(aci: inesAci, role: .admin, displayName: "Ines Vidal", label: "Treasurer"),
                    ],
                    senderKeyDistributed: true
                ),
                conversationID: conversationID
            )
            let base = Int64((now.timeIntervalSince1970 * 1000).rounded())
            let rows = [
                NewMessage(
                    id: "group-system-added",
                    conversationID: conversation,
                    timestamp: base - 300_000,
                    body: "Ines added Priya",
                    kind: .system,
                    senderAci: inesAci
                ),
                NewMessage(
                    id: "group-ines-meeting",
                    conversationID: conversation,
                    timestamp: base - 240_000,
                    body: "Meeting moved to Thursday at 7",
                    senderAci: inesAci,
                    status: .read
                ),
                NewMessage(
                    id: "group-system-renamed",
                    conversationID: conversation,
                    timestamp: base - 180_000,
                    body: "You changed the group name",
                    kind: .system,
                    direction: .outgoing,
                    status: .sent
                ),
            ]
            for row in rows {
                try conversations.insertMessage(row)
            }
        }
    }

    /// DEBUG builds only: group management over the artboard's `GroupInfo`, in memory, for previews and the UI-test
    /// launch (which must never reach a server). Actions change the in-memory info the way the live seam would.
    public actor FixtureGroupManaging: GroupManaging {
        var info: GroupInfo
        /// Add members' scripted people and outcome (MSGR-6.5-IOS, GroupInfoFixture+AddMembers.swift).
        let addFixture: AddMembersFixture
        /// Handles a successful scripted add put in the group.
        var addedIDs: Set<String> = []
        /// What Find contacts' Continue granted.
        var grantedContacts: AddMemberContacts?
        /// MSGR-11.232-IOS: how long `disband` stays in flight (nil = it returns at once), so a UI test can act on the
        /// screen while the disband runs.
        let disbandHold: Duration?
        /// MSGR-33.10-IOS: when set, `setBlockScreenshotters` throws it instead of applying the switch.
        let screenshotOutcome: GroupActionError?

        public init(
            info: GroupInfo = GroupInfoFixture.info,
            addMembers: AddMembersFixture = AddMembersFixture(),
            disbandHold: Duration? = nil,
            screenshotOutcome: GroupActionError? = nil
        ) {
            self.screenshotOutcome = screenshotOutcome
            self.info = info
            addFixture = addMembers
            self.disbandHold = disbandHold
        }

        public func groupInfo(conversationID _: String) async throws -> GroupInfo {
            info
        }

        public func setPermission(_ kind: GroupPermissionKind, to access: GroupAccess, conversationID _: String) {
            switch kind {
            case .editInfo: info.permissions.editInfo = access
            case .addMembers: info.permissions.addMembers = access
            case .sendMessages: info.permissions.sendMessages = access
            case .pinMessages: info.permissions.pinMessages = access
            }
        }

        public func setInviteLink(enabled: Bool, conversationID _: String) {
            info.inviteLink = enabled ? GroupInfoFixture.inviteLink : nil
        }

        public func setInviteApproval(_ required: Bool, conversationID _: String) {
            info.inviteLinkApproval = required
        }

        /// MSGR-33.10-IOS: applies the switch unless `screenshotOutcome` scripts a failure (a 403 as `.notAllowed`).
        public func setBlockScreenshotters(_ on: Bool, conversationID _: String) async throws {
            if let screenshotOutcome {
                throw screenshotOutcome
            }
            info.blockScreenshotters = on
        }

        public func approve(memberID: String, conversationID _: String) {
            guard let index = info.requests.firstIndex(where: { $0.id == memberID }) else { return }
            info.members.append(info.requests.remove(at: index))
            info.memberCount += 1
        }

        public func reject(memberID: String, conversationID _: String) {
            info.requests.removeAll { $0.id == memberID }
        }

        public func setTimer(seconds: Int, conversationID _: String) {
            info.timerSeconds = seconds
        }

        public func rename(name: String, description: String, conversationID _: String) {
            info.name = name
            info.description = description
        }

        public func leave(conversationID _: String) {}

        /// MSGR-33.4-IOS: succeeds without a server (the UI-test launch never reaches one), after `disbandHold` if set.
        public func disband(conversationID _: String) async {
            if let disbandHold {
                try? await Task.sleep(for: disbandHold)
            }
        }

        public func memberNames(conversationID _: String) -> [String] {
            info.members.filter { !$0.isSelf }.map(\.name)
        }

        public func search(conversationID _: String, query _: String) -> [GroupMessageMatch] {
            []
        }

        public func mentions(conversationID _: String) -> [GroupMessageMatch] {
            []
        }
    }
#endif
