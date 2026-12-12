import Foundation

/// The Privacy screen's network-backed row refreshes (moved out of PrivacySettingsModel.swift to keep it within
/// SwiftLint's file and type-body lengths).
public extension PrivacySettingsModel {
    /// Re-reads the device count from `GET /devices` for the Linked devices row; a failed read leaves the row as it
    /// was. MSGR-32.15-IOS: nothing is requested where `SettingsRowBuilder` says the row shows no count (a linked
    /// device).
    func refreshLinkedDevices() async {
        guard SettingsRowBuilder.readsAccountDeviceCount(in: accountMode),
              let deviceListing, let devices = try? await deviceListing.devices() else { return }
        setLinkedDevices(count: devices.count)
    }

    /// MSGR-9.7-IOS: re-reads `GET /backups/info` for the Secure backups row while backups are On; a failed read
    /// leaves the row as it was. The verified time only adds "· last backup <relative>"; it never changes the state.
    func refreshBackupInfo() async {
        guard let backupInfo, account.backupState == .on,
              let verified = await backupInfo.lastVerifiedBackup(), !Task.isCancelled else { return }
        backupLastVerified = verified
    }
}
