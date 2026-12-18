import Foundation
import MsgrCore
import Observation

/// One row of Add members' list as drawn.
public struct AddMembersRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    /// "Messaged today", "In your contacts", "Already in this group".
    public let line: String
    /// Checked: picked, or already a member.
    public let isChecked: Bool
    /// Already a member: checked, disabled, dimmed.
    public let isMember: Bool
    public let isVerified: Bool
    /// MSGR-33.7-IOS: the person's published "allows screenshots" flag; the avatar draws the warning dot from it.
    public let screenshotsAllowed: Bool

    public var initials: String {
        AvatarMonogram.initials(for: name)
    }
}

/// Add members' state (MSGR-6.5-IOS, design/msgr/AddMembers.dc.html), macOS-buildable so every path is `swift test`ed.
///
/// Invariants:
/// - ONE selection, keyed by the candidates' opaque handles, shared by Recent chats and Contacts: a person picked in
///   one list is picked in the other. Members already in the group can never be picked.
/// - Search filters both lists in memory; typing never reaches the seam (or the network).
/// - Contacts is asked for only from Find contacts' Continue (`continueWithContacts`), never on open.
/// - At most ONE Contacts lookup per screen, never two at once: a re-entered `load()` keeps the running (or finished)
///   lookup's result, Add more people reuses it (the people just added flagged as members locally), and only a failed
///   lookup's Try again looks up again.
/// - Add confirms first; the confirmed add is ONE seam call. A 403 shows "Only admins can add members now", any other
///   failure offers Retry — both keep the selection. Success shows the done state.
/// - No aci, key or number ever arrives here; nothing here logs.
@Observable
@MainActor
public final class AddMembersModel {
    public enum Tab: Equatable, Sendable {
        case recent
        case contacts
    }

    public enum Phase: Equatable, Sendable {
        case loading
        case ready
        case failed
    }

    /// Why the last add failed.
    public enum Failure: Equatable, Sendable {
        /// The server refused this account's role (403).
        case notAllowed
        /// Offline or anything else: Retry.
        case failed
    }

    public let conversationID: String
    public let groupName: String
    /// Grows by each successful add, so the subtitle after Add more people counts the people just added.
    public private(set) var memberCount: Int
    public private(set) var phase: Phase = .loading
    public var tab: Tab = .recent
    public var query = ""
    public private(set) var recents: [AddMemberCandidate] = []
    public private(set) var contacts: AddMemberContacts = .notDetermined
    private(set) var verificationCandidateIDs: Set<String> = []
    /// The picked handles, in the order they were picked (the chip row's order).
    public private(set) var selection: [String] = []
    public var isConfirming = false
    public private(set) var isAdding = false
    public private(set) var failure: Failure?
    /// The names just added: the done state shows while this is set.
    public private(set) var added: [String]?

    /// Set once this screen started its Contacts lookup: `load()` never starts (or overwrites) another.
    @ObservationIgnored private var lookupStarted = false
    /// Everyone this screen added: a list read or looked up LATER (a slow lookup, a re-entered load) still shows them
    /// as
    /// members, since the seam built it from the roster it read before the add.
    @ObservationIgnored private var joinedIDs: Set<String> = []
    @ObservationIgnored let groups: any GroupManaging
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let calendar: Calendar

    public init(
        conversationID: String,
        groupName: String,
        memberCount: Int,
        groups: any GroupManaging,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.conversationID = conversationID
        self.groupName = groupName
        self.memberCount = memberCount
        self.groups = groups
        self.now = now
        self.calendar = calendar
    }

    private var verifiedHandles: Set<String> = []
    @ObservationIgnored private var verificationObservationID: UUID?

    private func refreshVerificationCandidateIDs() {
        let ids = Set(recents.lazy.map(\.id)).union(matchedContacts.lazy.map(\.id))
        guard ids != verificationCandidateIDs else { return }
        // SwiftUI replaces the observation after this change. Retire its snapshot before exposing the new rows.
        verificationObservationID = nil
        verifiedHandles = []
        screenshotObservationID = nil
        screenshotHandles = nil
        verificationCandidateIDs = ids
    }

    func observeVerification(for ids: Set<String>) async {
        guard !Task.isCancelled, ids == verificationCandidateIDs else { return }
        let observationID = UUID()
        verificationObservationID = observationID
        verifiedHandles = []
        await groups.observeVerifiedMemberHandles(for: ids) { handles in
            guard !Task.isCancelled, self.verificationObservationID == observationID else { return }
            self.verifiedHandles = handles
        }
    }

    /// MSGR-33.7-IOS: the candidates whose stored "allows screenshots" flag is true as last observed; nil until the
    /// observation answers, so each candidate's flag as read stands until then (AddMembersModel+ScreenshotDot).
    var screenshotHandles: Set<String>?
    @ObservationIgnored var screenshotObservationID: UUID?

    // MARK: - Derived

    public var subtitle: String {
        AddMembersPresenter.subtitle(groupName: groupName, memberCount: memberCount)
    }

    /// The current tab's rows, filtered locally by name or locally known username (case-insensitive).
    public var rows: [AddMembersRow] {
        let picked = Set(selection)
        let source: [(AddMemberCandidate, String)] = switch tab {
        case .recent:
            recents.map { ($0, $0.isMember ? AddMembersPresenter.alreadyMember : recency($0)) }
        case .contacts:
            matchedContacts.map {
                ($0, $0.isMember ? AddMembersPresenter.alreadyMember : AddMembersPresenter.inYourContacts)
            }
        }
        return source.filter { matches($0.0) }.map { candidate, line in
            AddMembersRow(
                id: candidate.id,
                name: candidate.name,
                line: line,
                isChecked: candidate.isMember || picked.contains(candidate.id),
                isMember: candidate.isMember,
                isVerified: verifiedHandles.contains(candidate.id),
                screenshotsAllowed: allowsScreenshots(candidate)
            )
        }
    }

    /// The Contacts tab shows Find contacts instead of rows (not determined, denied, limited with no matches).
    public var showsFindContacts: Bool {
        tab == .contacts && AddMembersPresenter.findContactsText(contacts) != nil
    }

    /// `No one matches "q"` when a search left nothing (outside Find contacts).
    public var emptyText: String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .ready, !trimmed.isEmpty, !showsFindContacts, rows.isEmpty else { return nil }
        return AddMembersPresenter.noMatches(query: trimmed)
    }

    /// The picked people, in pick order.
    public var selectedPeople: [AddMemberCandidate] {
        selection.compactMap { id in known[id] }
    }

    public var addLabel: String {
        AddMembersPresenter.addLabel(count: selection.count)
    }

    public var canAdd: Bool {
        !selection.isEmpty && !isAdding
    }

    public var confirmTitle: String {
        AddMembersPresenter.confirmTitle(names: selectedPeople.map(\.name), groupName: groupName)
    }

    public var failureText: String? {
        failure.map { $0 == .notAllowed ? AddMembersPresenter.notAllowed : AddMembersPresenter.failed }
    }

    // MARK: - Loading

    /// Reads both lists (the screen's `.task`), then — with Contacts already granted — runs the lookup that names the
    /// matches while Recent chats is already shown. Never prompts for Contacts, and once this screen has looked its
    /// contacts up, a later call keeps that result instead of starting another lookup.
    public func load() async {
        do {
            let candidates = try await groups.addMemberCandidates(conversationID: conversationID)
            recents = candidates.recents.map(markJoined)
            if !lookupStarted {
                contacts = candidates.contacts
            }
            refreshVerificationCandidateIDs()
            phase = .ready
        } catch {
            phase = .failed
            return
        }
        if contacts == .searching, !lookupStarted {
            await lookUpContacts()
        }
    }

    // MARK: - Selection

    public func isSelected(_ id: String) -> Bool {
        selection.contains(id)
    }

    /// Picks or unpicks `id` (a row tap, a chip's Remove). A member, or an unknown handle, is ignored.
    public func toggle(_ id: String) {
        guard let candidate = known[id], !candidate.isMember, !isAdding else { return }
        if let index = selection.firstIndex(of: id) {
            selection.remove(at: index)
        } else {
            selection.append(id)
        }
    }

    // MARK: - Contacts

    /// Find contacts' Continue (the in-context prompt, only while not determined) and, after a failed lookup, its
    /// Try again; then the matches. A second tap while the lookup runs does nothing, and a spent daily lookup budget
    /// (`.rateLimited`) offers no Try again.
    public func continueWithContacts() async {
        guard contacts == .notDetermined || contacts == .unavailable else { return }
        await lookUpContacts()
    }

    /// The one Contacts lookup (`.searching` while it runs, so nothing starts a second one meanwhile).
    private func lookUpContacts() async {
        lookupStarted = true
        contacts = .searching
        let found = await groups.requestContactsAccess(conversationID: conversationID)
        if case let .matched(matches) = found {
            contacts = .matched(matches.map(markJoined))
            refreshVerificationCandidateIDs()
        } else {
            contacts = found
        }
    }

    /// Find contacts' Open Settings.
    @discardableResult
    public func openSettings() -> Task<Void, Never> {
        let groups = groups
        return Task { await groups.openContactsSettings() }
    }

    // MARK: - Adding

    /// The bottom button: opens the confirmation sheet when someone is picked.
    public func requestAdd() {
        guard canAdd else { return }
        isConfirming = true
    }

    /// The sheet's Add to group, and Retry after a failure: ONE seam call for the whole selection. The selection is
    /// kept on failure.
    @discardableResult
    public func confirm() -> Task<Void, Never>? {
        isConfirming = false
        guard canAdd else { return nil }
        let ids = selection
        let groups = groups
        let id = conversationID
        failure = nil
        isAdding = true
        return Task { [weak self] in
            do {
                // The names the group's row was written with, so the done state never reports another row.
                let names = try await groups.addMembers(ids, conversationID: id)
                self?.finish(ids: ids, names: names)
            } catch {
                self?.fail((error as? GroupActionError) == .notAllowed ? .notAllowed : .failed)
            }
        }
    }

    /// The sheet's Cancel.
    public func cancelConfirm() {
        isConfirming = false
    }

    /// The done state's Add more people: a fresh, empty selection over the same lists — no new Contacts lookup; the
    /// people just added already read "Already in this group" (`finish`).
    public func addMore() {
        added = nil
        selection = []
        query = ""
    }

    // MARK: - Private

    private var matchedContacts: [AddMemberCandidate] {
        if case let .matched(found) = contacts {
            return found
        }
        return []
    }

    /// Every candidate by handle (recents first: the same person carries the same handle in both lists).
    private var known: [String: AddMemberCandidate] {
        var all: [String: AddMemberCandidate] = [:]
        for candidate in recents + matchedContacts where all[candidate.id] == nil {
            all[candidate.id] = candidate
        }
        return all
    }

    private func matches(_ candidate: AddMemberCandidate) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || candidate.name.localizedCaseInsensitiveContains(trimmed)
            || candidate.username?.localizedCaseInsensitiveContains(trimmed) == true
    }

    private func recency(_ candidate: AddMemberCandidate) -> String {
        guard let at = candidate.lastMessagedAt else { return AddMembersPresenter.inYourContacts }
        return AddMembersPresenter.recency(lastMessagedAt: at, now: now(), calendar: calendar)
    }

    /// A committed add: the done state, the count, and the people added flagged as members in both lists.
    private func finish(ids: [String], names: [String]) {
        isAdding = false
        added = names
        memberCount += names.count
        joinedIDs.formUnion(ids)
        recents = recents.map(markJoined)
        if case let .matched(found) = contacts {
            contacts = .matched(found.map(markJoined))
        }
    }

    private func markJoined(_ candidate: AddMemberCandidate) -> AddMemberCandidate {
        guard joinedIDs.contains(candidate.id), !candidate.isMember else { return candidate }
        return AddMemberCandidate(
            id: candidate.id,
            name: candidate.name,
            username: candidate.username,
            lastMessagedAt: candidate.lastMessagedAt,
            isMember: true,
            screenshotsAllowed: candidate.screenshotsAllowed
        )
    }

    private func fail(_ reason: Failure) {
        isAdding = false
        failure = reason
    }
}
