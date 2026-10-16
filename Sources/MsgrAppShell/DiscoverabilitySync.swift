import MsgrAPI
import MsgrSettingsFeature
import MsgrStorage

/// The account's ONE discoverability writer. Both foreground retry and Privacy settings join the same drain.
/// The retained task prevents actor reentrancy from overlapping PUTs. Only persisted, explicit choices are sent.
actor DiscoverabilitySync {
    private let preferences: PreferencesStore
    private let client: MsgrClient
    private var inFlight: Task<Bool, Never>?

    init(preferences: PreferencesStore, client: MsgrClient) {
        self.preferences = preferences
        self.client = client
    }

    /// True only when the latest stored intent has been acknowledged, or no local choice is known.
    @discardableResult
    func syncIfNeeded() async -> Bool {
        while true {
            let task: Task<Bool, Never>
            if let inFlight {
                task = inFlight
            } else {
                task = Task { await self.drain() }
                inFlight = task
            }
            guard await task.value else { return false }
            // A choice may have been saved after drain's last read. A completed task cannot strand it.
            do {
                if try preferences.pendingDiscoverability() == nil {
                    return true
                }
            } catch { return false }
        }
    }

    private func drain() async -> Bool {
        // Only this task clears its slot, synchronously before completion; an old waiter never clears a new drain.
        defer { inFlight = nil }
        do {
            while let pending = try preferences.pendingDiscoverability() {
                try await client.setDiscoverability(byNumber: pending.isDiscoverable)
                try preferences.markDiscoverabilitySynced(pending)
            }
            return true
        } catch { return false }
    }
}

/// Resolve through the same account hub as foreground delivery, including when building the hub initially fails.
struct LiveDiscoverability: DiscoverabilitySetting {
    let hub: ProfileHub
    let credential: DeviceCredential

    func set(byNumber _: Bool) async throws {
        let sync = try hub.parts(for: credential).discoverability
        guard await sync.syncIfNeeded() else { throw DiscoverabilityPending() }
    }
}

private struct DiscoverabilityPending: Error {}
