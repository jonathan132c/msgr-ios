extension DeliveryModel {
    enum State: Equatable {
        /// Connected, connecting or backing off; nothing to show.
        case live
        /// The server closed with 4409: this account is connected on another device. Shown as a banner.
        case signedInElsewhere
        /// MSGR-32.8-IOS: the server closed with 4403: this device was unlinked. Never shown as a banner — the one
        /// `DeviceUnlink` erases the device and shows the link screen.
        case unlinked
    }
}
