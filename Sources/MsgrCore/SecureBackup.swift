/// The secure-backup tier the user picked at setup (MSGR-9.3-IOS). It is stored as an intent only: paid-tier
/// activation (billing, media upload) belongs to MSGR-9.5-IOS, so picking `paid` here never charges or uploads
/// anything. The raw value is the stored (and archive-header) form.
public enum BackupTier: String, CaseIterable, Sendable {
    /// All text, plus the last 45 days of media while the relay still holds it.
    case free
    /// All media, full history, up to 100 GB (US$1.99 a month).
    case paid
}

/// Where secure backups stand on this device, as the Privacy row reports it (MSGR-9.3-IOS).
///
/// Invariant: the state is honest. Recovery-key setup ends at `pendingFirstBackup` — the keys are derived, the auth
/// key is registered and stored, but nothing has been uploaded — and only a successful first upload (MSGR-9.4-IOS)
/// may move it to `on`. No state carries or implies a last-success timestamp. The raw value is the stored form.
public enum BackupState: String, CaseIterable, Sendable {
    /// Not configured (or a setup that failed): the row reads "Off".
    case off
    /// Configured, waiting for the first upload: the row reads "Pending first backup".
    case pendingFirstBackup
    /// At least one backup was uploaded (set only by MSGR-9.4-IOS).
    case on

    /// The Privacy row's value.
    public var displayName: String {
        switch self {
        case .off: "Off"
        case .pendingFirstBackup: "Pending first backup"
        case .on: "On"
        }
    }
}
