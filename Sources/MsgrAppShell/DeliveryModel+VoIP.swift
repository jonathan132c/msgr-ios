import Foundation
import MsgrAPI

/// MSGR-8.5-IOS: the PushKit VoIP token's registration. It is the APNs token's twin on its own platform: hex-encoded on
/// `PUT /accounts/push` with `platform: "apns-voip"` (the route MSGR-8.1-SERVER extended; no new route), transient
/// failures retried on the same 1 / 2 / 4 / 8 s schedule (`uploadPushToken`), and a token the server has not confirmed
/// sent again on the next foreground. Never logged; no error carries it.
extension DeliveryModel {
    /// Registers the PushKit VoIP `token` (`VoIPPushCoordinator`'s `didUpdate` callback; every launch and change).
    @discardableResult
    func registerVoIPPushToken(_ token: Data) -> Task<Bool, Never> {
        voipToken = token
        voipUpload?.cancel()
        let upload = Task { [weak self] in
            guard let self else { return false }
            let confirmed = await uploadPushToken(token, platform: PushTokenRequest.apnsVoIP)
            voipUpload = nil
            return confirmed
        }
        voipUpload = upload
        return upload
    }

    /// The VoIP token upload in flight (a foreground re-send included), for callers that must wait for it.
    var pendingVoIPUpload: Task<Bool, Never>? {
        voipUpload
    }

    /// The foreground's re-send of a VoIP token the server never confirmed.
    func resendUnconfirmedVoIPToken() {
        guard let voipToken, voipToken != confirmedVoIPToken, voipUpload == nil else { return }
        registerVoIPPushToken(voipToken)
    }
}
