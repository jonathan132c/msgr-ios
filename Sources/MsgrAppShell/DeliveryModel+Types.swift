extension DeliveryModel {
    enum State: Equatable {
        /// Connected, connecting or backing off; nothing to show.
        case live
        /// The server closed with 4409: this account is connected on another device. Shown as a banner.
        case signedInElsewhere
    }
}
