/// MSGR-32.8-IOS: the "Unlink this iPad" copy. Static strings only: nothing here can carry a name, id or key.
public extension LinkedDevicesPresenter {
    /// The row's label.
    static let unlinkThisDeviceRow = "Unlink this iPad"

    /// The confirmation's title.
    static let unlinkThisDeviceTitle = "Unlink this iPad?"

    /// The confirmation's message: what is erased here, and what is not.
    static let unlinkThisDeviceMessage =
        "This iPad's messages, attachments and keys are erased. Your phone keeps everything."

    /// The confirmation's destructive action.
    static let unlinkThisDeviceConfirm = "Unlink"

    /// The confirmation's cancel action.
    static let unlinkThisDeviceCancel = "Cancel"

    /// Shown beside a spinner while the confirmed unlink's server call and erase run.
    static let unlinkingThisDeviceText = "Unlinking this iPad…"

    /// Shown when the server did not accept the unlink; nothing was erased.
    static let couldNotUnlinkThisDeviceText = "Couldn't unlink this iPad. Try again."
}
