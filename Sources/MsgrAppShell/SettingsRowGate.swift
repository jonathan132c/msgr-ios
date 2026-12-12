/// MSGR-32.8-IOS: which account-level Settings rows a device shows, decided ONLY by its account mode (MSGR-32.2-IOS's
/// `AccountMode`) — never by width, size class or the device idiom, so a compact and a regular Settings, an iPad in
/// Split View and an iPhone Duo all get the same answer for the same mode.
///
/// This is the stand-in for the settings row builder's account-mode gate ("piece 0", MSGR-32.15-IOS), which had not
/// landed when this ticket did. It deliberately holds the one decision this ticket needs; MSGR-32.15-IOS owns the
/// full gate and absorbs this function into it.
enum SettingsRowGate {
    /// "Unlink this iPad" (Settings › Linked devices): a linked iPad only. A phone unlinks OTHER devices, never itself.
    static func showsUnlinkThisDevice(for mode: AccountMode) -> Bool {
        mode == .pad
    }
}
