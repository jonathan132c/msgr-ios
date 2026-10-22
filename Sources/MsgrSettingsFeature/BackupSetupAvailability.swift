import MsgrCore

/// New setup requires a positive unconfigured read. Locked, busy or inconsistent storage never authorizes a key.
public enum BackupSetupAvailability: Equatable, Sendable {
    case unconfigured
    case configured(BackupState)
    case unavailable
}
