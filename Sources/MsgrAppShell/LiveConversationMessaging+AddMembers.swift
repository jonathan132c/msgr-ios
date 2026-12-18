import Foundation
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrProtocol
import MsgrStorage

/// Add members' opaque handles (MSGR-6.5-IOS): one random handle per aci for the life of the messaging actor, so the
/// same person carries the same handle in Recent chats and Contacts while the screen never receives an aci. It also
/// holds, in memory only, the address-book name the last Contacts lookup joined to each matched aci. A CONFIRMED pick
/// counts as the user choosing that contact (MSGR-2.12-IOS), so only then is its name stored — locally, as
/// `peer_profiles.contact_name` — and nothing else from the lookup ever reaches the disk.
struct AddMemberHandles {
    private var byAci: [String: String] = [:]
    private var byHandle: [String: String] = [:]
    private var contactNames: [String: String] = [:]

    /// Remembers (in memory) `aci`'s address-book name from a Contacts lookup.
    mutating func remember(contactName: String, for aci: String) {
        contactNames[aci.lowercased()] = contactName
    }

    /// The address-book name a Contacts lookup joined to `aci`, or nil.
    func contactName(for aci: String) -> String? {
        contactNames[aci.lowercased()]
    }

    /// Registers `aci` as a candidate by making its opaque handle resolvable by the add action.
    mutating func handle(for aci: String) -> String {
        let key = aci.lowercased()
        if let existing = byAci[key] {
            return existing
        }
        let handle = UUID().uuidString.lowercased()
        byAci[key] = handle
        byHandle[handle] = key
        return handle
    }

    /// The aci behind `handle`, or nil for a handle this actor never minted.
    func aci(for handle: String) -> String? {
        byHandle[handle]
    }
}

/// Add members over the real pipeline (MSGR-6.5-IOS): Recent chats from `ConversationStore.recentDirectPeers`,
/// Contacts from MSGR-2.9-IOS's permission flow and lookup (the only place a match meets its address-book name — the
/// store keeps hashes and acis only), the roster from `GroupStore`, and the add as ONE `GroupManager.update` (one
/// PATCH, the key to each new member). Blocked peers, this account and Note to Self are never offered. Acis stay here;
/// each candidate carries only its locally stored username text for search (MSGR-6.6-IOS). Nothing here logs.
extension LiveConversationMessaging {
    func observeVerifiedMemberHandles(
        for ids: Set<String>,
        _ update: @MainActor @Sendable (Set<String>) -> Void
    ) async {
        let candidates = ids.compactMap { id in memberHandles.aci(for: id).map { (id: id, aci: $0) } }
        guard !candidates.isEmpty else {
            await update([])
            return
        }
        let addresses = Set(candidates.map(\.aci))
        var retryDelay = Duration.milliseconds(250)
        // A run of failed reads publishes the cleared state once, not once per retry.
        var cleared = false
        while !Task.isCancelled {
            do {
                let peers = try resolve().identities.verifiedContactACIs(in: addresses)
                for try await verified in peers {
                    guard !Task.isCancelled else { return }
                    let handles = Set(candidates.lazy.filter { verified.contains($0.aci) }.map(\.id))
                    await update(handles)
                    cleared = false
                    retryDelay = .milliseconds(250)
                }
                return
            } catch {
                guard !Task.isCancelled else { return }
                if !cleared {
                    await update([])
                    cleared = true
                }
                do {
                    try await Task.sleep(for: retryDelay)
                } catch { return }
                retryDelay = min(retryDelay * 2, .seconds(4))
            }
        }
    }

    /// MSGR-33.7-IOS: the candidates' stored "allows screenshots" flag, observed (`PeerProfileStore`), as handles.
    /// Unreadable reports none: no dot, never a guess.
    func observeScreenshotsAllowedHandles(
        for ids: Set<String>,
        _ update: @MainActor @Sendable (Set<String>) -> Void
    ) async {
        let candidates = ids.compactMap { id in memberHandles.aci(for: id).map { (id: id, aci: $0) } }
        guard !candidates.isEmpty else { return }
        do {
            for try await allowed in try resolve().peers.screenshotsAllowedAcisUpdates(candidates.map(\.aci)) {
                guard !Task.isCancelled else { return }
                await update(Set(candidates.lazy.filter { allowed.contains($0.aci) }.map(\.id)))
            }
        } catch {
            guard !Task.isCancelled else { return }
            await update([])
        }
    }

    func addMemberCandidates(conversationID: String) async throws -> AddMemberCandidates {
        let parts = try resolve()
        let context = try candidateContext(parts, conversationID: conversationID)
        let peers = try parts.conversations.recentDirectPeers(excludingAci: credential.aci)
            .filter { !context.blocked.contains($0.aci) }
        let usernames = (try? parts.peers.usernames(acis: peers.map(\.aci))) ?? [:]
        // MSGR-33.7-IOS: unreadable = no dot, never a guess.
        let allowed = (try? parts.peers.screenshotsAllowedAcis(peers.map(\.aci))) ?? []
        let recents = peers.map { peer in
            candidate(
                aci: peer.aci,
                name: peer.title ?? ConversationPresenter.unknownName,
                username: usernames[peer.aci.lowercased()],
                lastMessagedAt: peer.lastMessageAt,
                members: context.members,
                screenshotsAllowed: allowed.contains(peer.aci.lowercased())
            )
        }
        return await AddMemberCandidates(recents: recents, contacts: contactsWithoutLookup())
    }

    func requestContactsAccess(conversationID: String) async -> AddMemberContacts {
        guard let discovery = contactDiscovery else { return .denied }
        let access = await discovery.requestAccess()
        guard access == .authorized || access == .limited else { return Self.contacts(for: access, matched: []) }
        guard let parts = try? resolve(), let context = try? candidateContext(parts, conversationID: conversationID)
        else { return .unavailable }
        let found: [DiscoveredContact]
        do throws(ContactDiscoveryFailure) {
            found = try await discovery.discover()
        } catch .rateLimited {
            // The server's daily hash budget is spent: say so (Find contacts' wording), with no Try again.
            return .rateLimited
        } catch {
            // Offline is not "none of your contacts use msgr": the tab offers Try again.
            return .unavailable
        }
        let own = credential.aci.lowercased()
        var seen = Set<String>()
        let eligible = found.filter { contact in
            let aci = contact.aci.lowercased()
            return aci != own && !context.blocked.contains(aci) && seen.insert(aci).inserted
        }
        let usernames = (try? parts.peers.usernames(acis: eligible.map(\.aci))) ?? [:]
        let allowed = (try? parts.peers.screenshotsAllowedAcis(eligible.map(\.aci))) ?? []
        let matched = eligible.map { contact in
            let aci = contact.aci.lowercased()
            if let name = contact.contactName {
                memberHandles.remember(contactName: name, for: aci)
            }
            // The conversation's title (DisplayNameRule) when there is one, else the address-book name, else the
            // picker-only "Contact on msgr".
            let title = try? parts.conversations.directTitle(aci: aci)
            return candidate(
                aci: aci,
                name: title ?? contact.displayName,
                username: usernames[aci],
                members: context.members,
                screenshotsAllowed: allowed.contains(aci)
            )
        }
        return Self.contacts(for: access, matched: matched.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        })
    }

    func openContactsSettings() async {
        await openSettings()
    }

    func addMembers(_ memberIDs: [String], conversationID: String) async throws -> [String] {
        let parts = try resolve()
        guard let record = try parts.groups.group(conversationID: conversationID) else {
            throw GroupActionError.failed
        }
        let acis = try memberIDs.map { id in
            guard let aci = memberHandles.aci(for: id) else { throw GroupActionError.failed }
            return aci
        }
        guard !acis.isEmpty else { return [] }
        // A confirmed pick is the user choosing that contact (MSGR-2.12-IOS): its address-book name is stored, locally,
        // as the peer's last fallback name. It is stored BEFORE the PATCH because `GroupManager.update` writes the
        // "You added …" row inside the same call (`writeSystemRows` reads `GroupStore.memberName`).
        for aci in acis {
            guard let name = memberHandles.contactName(for: aci) else { continue }
            do {
                try parts.peers.rememberContactName(aci: aci, name: name)
            } catch {
                throw GroupActionError.failed
            }
        }
        do throws(GroupFailure) {
            try await parts.manager.update(groupID: record.id, GroupChange(addMembers: acis))
        } catch {
            // After a committed PATCH the people ARE members: whoever the key missed stays owed it and is re-sent it
            // before the next group send (GroupManager's pending recipients), so the add itself succeeded.
            guard case .distributionFailed = error else { throw Self.actionError(error) }
        }
        // The same reads the row was written with, so the done state reports exactly the row the group shows.
        return acis.map { aci in
            (try? parts.groups.memberName(groupID: record.id, aci: aci)) ?? ConversationPresenter.unknownName
        }
    }

    // MARK: - Helpers

    /// The roster (every aci on it, pending included) and the blocked peers.
    private struct CandidateContext {
        let members: Set<String>
        let blocked: Set<String>
    }

    private func candidateContext(_ parts: Parts, conversationID: String) throws -> CandidateContext {
        guard let record = try parts.groups.group(conversationID: conversationID) else {
            throw GroupActionError.failed
        }
        return try CandidateContext(
            members: Set(record.members.map { $0.aci.lowercased() }),
            blocked: parts.conversations.blockedDirectAcis()
        )
    }

    private func candidate(
        aci: String,
        name: String,
        username: String?,
        lastMessagedAt: Int64? = nil,
        members: Set<String>,
        screenshotsAllowed: Bool
    ) -> AddMemberCandidate {
        AddMemberCandidate(
            id: memberHandles.handle(for: aci),
            name: name,
            username: username,
            lastMessagedAt: lastMessagedAt,
            isMember: members.contains(aci.lowercased()),
            screenshotsAllowed: screenshotsAllowed
        )
    }

    /// The Contacts tab without prompting or looking anything up: `.searching` while access is granted (the screen
    /// then runs `requestContactsAccess`, which only looks up), else why there are no contacts.
    private func contactsWithoutLookup() async -> AddMemberContacts {
        guard let discovery = contactDiscovery else { return .denied }
        let access = await discovery.access()
        return access == .authorized || access == .limited ? .searching : Self.contacts(for: access, matched: [])
    }

    /// The Contacts tab for `access` and its matches.
    static func contacts(for access: ContactsAccess, matched: [AddMemberCandidate]) -> AddMemberContacts {
        switch access {
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        case .limited: matched.isEmpty ? .limitedNoMatches : .matched(matched)
        case .authorized: .matched(matched)
        }
    }
}
