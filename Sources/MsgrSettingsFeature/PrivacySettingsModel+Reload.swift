public extension PrivacySettingsModel {
    /// MSGR-32.13-IOS: re-reads the stored preferences after a linked device's initial import wrote them behind this
    /// model's back, so the next toggle saves the imported values rather than the stale ones in memory. An unreadable
    /// store changes nothing.
    func reload() {
        guard let loaded = try? store.load(), let choice = try? store.loadDiscoverabilityChoice() else { return }
        preferences = loaded
        hasDiscoverabilityChoice = choice != nil
        loadFailed = false
        if failure == .couldNotLoad {
            failure = nil
        }
    }
}
