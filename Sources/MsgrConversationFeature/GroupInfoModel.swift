import Foundation
import MsgrCore
import MsgrStorage
import Observation

/// The Group info screen's state (MSGR-6.3-IOS): the group's `GroupInfo` from the `GroupManaging` seam, reloaded after
/// every action, plus the sheets (Edit, invite link, Mentions / Search) and the last failure.
///
/// Invariants:
/// - Every action goes through the seam and is followed by a reload, so the screen always shows what was stored; an
///   action that throws sets `failureText` ("Could not update the group. Try again." / the conflict text) until the
///   next action.
/// - Permission pickers, Approve / Reject and the invite link's switches act only for admins (`info.isAdmin`); Edit
/// only
///   while `info.canEditInfo`.
/// - Nothing here reaches the network or logs; no aci ever arrives (members are opaque handles).
@Observable
@MainActor
public final class GroupInfoModel {
    public enum Phase: Equatable, Sendable {
        case loading
        case ready
        case failed
    }

    /// Which message list the Mentions / Search sheet shows.
    public enum MatchList: Equatable, Sendable, Identifiable {
        case mentions
        case search

        public var id: Self {
            self
        }
    }

    public let conversationID: String
    /// Index into `MsgrColor.avatarTints`, the same as the conversation's header and chat-list row.
    public let tintIndex: Int
    public private(set) var phase: Phase = .loading
    public private(set) var info: GroupInfo?
    /// Shown under the screen's content after an action threw; cleared by the next action.
    public internal(set) var failureText: String?
    public var isEditing = false
    public var isShowingInviteLink = false
    public var isConfirmingLeave = false
    /// MSGR-33.4-IOS: the "Disband <name>?" alert is up (GroupInfoModel+Disband.swift).
    public var isConfirmingDisband = false
    /// MSGR-33.4-IOS: the disband is running (the screen shows progress).
    public internal(set) var isDisbanding = false
    /// MSGR-33.4-IOS: set once Disband succeeded: the group is gone and the screen returns to the chat list.
    public internal(set) var didDisband = false
    public var matchList: MatchList?
    public var searchQuery = ""
    public private(set) var matches: [GroupMessageMatch] = []
    /// Set once Leave group succeeded: the screen pops.
    public private(set) var didLeave = false
    /// MSGR-33.10-IOS: the "Require screenshot blocking" value an in-flight change asked for (nil = the stored one).
    public internal(set) var screenshotOverride: Bool?
    /// MSGR-32.5-IOS: the last Mute write threw (GroupInfoModel+Mute.swift); cleared by the next one.
    public internal(set) var muteFailed = false

    @ObservationIgnored let groups: any GroupManaging
    /// MSGR-32.5-IOS: the group's Mute notifications flag and its write (the inspector's Mute tile).
    @ObservationIgnored let mute: GroupInfoMute
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let calendar: Calendar

    /// `now` and `calendar` judge Add members' "Messaged today / yesterday" lines (MSGR-6.5-IOS). `mute` has no default
    /// (MSGR-32.5-IOS): a screen that built a model without one would show a Mute tile that does nothing.
    public init(
        conversationID: String,
        groups: any GroupManaging,
        mute: GroupInfoMute,
        tintIndex: Int = 0,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.conversationID = conversationID
        self.groups = groups
        self.mute = mute
        self.tintIndex = tintIndex
        self.now = now
        self.calendar = calendar
    }

    // MARK: - Derived

    public var name: String {
        info.map { ConversationPresenter.name($0.name) } ?? ""
    }

    public var initials: String {
        AvatarMonogram.initials(for: name)
    }

    /// MSGR-6.16-IOS: the group photo the header draws (nil = the initials).
    public var picture: Data? {
        info?.picture
    }

    public var memberLine: String {
        info.map { GroupInfoPresenter.memberLine(count: $0.memberCount, description: $0.description) } ?? ""
    }

    public var permissionRows: [GroupPermissionRow] {
        info.map(GroupInfoPresenter.permissionRows) ?? []
    }

    public var inviteLinkValue: String {
        info.map(GroupInfoPresenter.inviteLinkValue) ?? ""
    }

    public var timerValue: String {
        info.map(GroupInfoPresenter.timerValue) ?? ""
    }

    // MARK: - Loading

    /// Loads (or reloads) the group. Returns once the screen shows the result.
    public func load() async {
        do {
            info = try await groups.groupInfo(conversationID: conversationID)
            phase = .ready
        } catch {
            if info == nil {
                phase = .failed
            }
        }
    }

    /// Keeps the shown group equal to the stored one while the screen is up (MSGR-33.7-IOS): a profile fetch that
    /// changes a member's screenshot flag redraws that row's dot without reopening the screen. Runs until the calling
    /// task (the screen's `.task`) is cancelled.
    public func observe() async {
        await groups.observeGroupInfo(conversationID: conversationID) { [weak self] stored in
            self?.info = stored
            self?.phase = .ready
        }
    }

    // MARK: - Actions

    /// Sets one permission (admins only; a no-op otherwise or when unchanged).
    @discardableResult
    public func setPermission(_ kind: GroupPermissionKind, to access: GroupAccess) -> Task<Void, Never>? {
        guard let info, info.isAdmin, info.access(kind) != access else { return nil }
        return perform { groups, id in try await groups.setPermission(kind, to: access, conversationID: id) }
    }

    /// The invite link's on / off switch (admins only).
    @discardableResult
    public func setInviteLink(enabled: Bool) -> Task<Void, Never>? {
        guard info?.isAdmin == true else { return nil }
        return perform { groups, id in try await groups.setInviteLink(enabled: enabled, conversationID: id) }
    }

    /// The invite link's Admin approval switch (admins only).
    @discardableResult
    public func setInviteApproval(_ required: Bool) -> Task<Void, Never>? {
        guard info?.isAdmin == true else { return nil }
        return perform { groups, id in try await groups.setInviteApproval(required, conversationID: id) }
    }

    @discardableResult
    public func approve(_ member: GroupInfoMember) -> Task<Void, Never>? {
        guard info?.isAdmin == true else { return nil }
        return perform { groups, id in try await groups.approve(memberID: member.id, conversationID: id) }
    }

    @discardableResult
    public func reject(_ member: GroupInfoMember) -> Task<Void, Never>? {
        guard info?.isAdmin == true else { return nil }
        return perform { groups, id in try await groups.reject(memberID: member.id, conversationID: id) }
    }

    /// Edit's Save: a new name (blank names are refused) and description.
    @discardableResult
    public func saveEdit(name: String, description: String) -> Task<Void, Never>? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard info?.canEditInfo == true, !trimmed.isEmpty else { return nil }
        isEditing = false
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return perform { groups, id in try await groups.rename(name: trimmed, description: text, conversationID: id) }
    }

    /// Leave group (after the confirmation): `didLeave` turns on once the seam succeeded.
    @discardableResult
    public func leave() -> Task<Void, Never> {
        isConfirmingLeave = false
        return perform { [weak self] groups, id in
            try await groups.leave(conversationID: id)
            await MainActor.run { self?.didLeave = true }
        }
    }

    /// The Disappearing messages screen (MSGR-5.3-IOS's list) for this group: a pick is written into the group state.
    public func makeTimerModel() -> TimerModel {
        let groups = groups
        let id = conversationID
        return TimerModel(selectedSeconds: info?.timerSeconds, backLabel: "Back to group info") { [weak self] seconds in
            try await groups.setTimer(seconds: seconds, conversationID: id)
            await self?.load()
        }
    }

    /// Add members (MSGR-6.5-IOS) for this group, or nil while this account may not add people (`canAddMembers`).
    public func makeAddMembersModel() -> AddMembersModel? {
        guard let info, info.canAddMembers else { return nil }
        return AddMembersModel(
            conversationID: conversationID,
            groupName: name,
            memberCount: info.memberCount,
            groups: groups,
            now: now,
            calendar: calendar
        )
    }

    /// Mentions: the messages mentioning this account.
    @discardableResult
    public func showMentions() -> Task<Void, Never> {
        matches = []
        matchList = .mentions
        let groups = groups
        let id = conversationID
        return Task { [weak self] in
            let found = await (try? groups.mentions(conversationID: id)) ?? []
            self?.matches = found
        }
    }

    /// Search: opens the list; `runSearch` fills it.
    public func showSearch() {
        matches = []
        searchQuery = ""
        matchList = .search
    }

    @discardableResult
    public func runSearch() -> Task<Void, Never>? {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            matches = []
            return nil
        }
        let groups = groups
        let id = conversationID
        return Task { [weak self] in
            let found = await (try? groups.search(conversationID: id, query: query)) ?? []
            self?.matches = found
        }
    }

    /// Runs one seam call, then reloads; a throw sets `failureText`.
    private func perform(
        _ action: @escaping @Sendable (any GroupManaging, String) async throws -> Void
    ) -> Task<Void, Never> {
        failureText = nil
        let groups = groups
        let id = conversationID
        return Task { [weak self] in
            do {
                try await action(groups, id)
            } catch {
                self?.failureText = GroupInfoPresenter.failureText(error)
            }
            await self?.load()
        }
    }
}
