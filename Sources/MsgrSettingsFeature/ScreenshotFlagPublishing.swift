/// The data-only seam through which the Privacy screen tells the shell that Block screenshots changed (MSGR-33.7-IOS).
///
/// The shell's implementation re-reads the STORED setting and publishes the account's screenshot flag to the relay when
/// this device is the primary; this module knows nothing of the profile cipher, the wire or the device id.
/// `PrivacySettingsModel.setBlockScreenshots` calls it only after the new value was stored. Never throws and never
/// blocks: publishing is best effort, and a failure is retried at the next launch or foreground.
public protocol ScreenshotFlagPublishing: Sendable {
    /// The stored Block screenshots setting changed; publish the flag (a no-op on a linked device).
    func publish()
}
