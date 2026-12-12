import MsgrCore

public extension PrivacySettingsModel {
    /// MSGR-32.13-IOS: re-reads the stored preferences after a linked device's initial import wrote them behind this
    /// model's back, so the next toggle saves the imported values rather than the stale ones in memory. An unreadable
    /// store changes nothing; a store with no discoverability choice yet (nil) still reloads.
    func reload() {
        let loaded: PrivacyPreferences
        let choice: FindByNumber?
        do {
            loaded = try store.load()
            choice = try store.loadDiscoverabilityChoice()
        } catch {
            return
        }
        preferences = loaded
        hasDiscoverabilityChoice = choice != nil
        loadFailed = false
        if failure == .couldNotLoad {
            failure = nil
        }
    }
}
