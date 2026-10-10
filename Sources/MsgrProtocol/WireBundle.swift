import Foundation
import LibSignalClient
import MsgrAPI

/// Turns a `GET /keys/{aci}/{device}` response into the LibSignalClient bundles a session starts from: EC keys are
/// their 33-byte serialization, Kyber keys the raw 1568 wire bytes (`KyberWireKey` prepends the 0x08 type byte); a
/// device whose one-time EC prekey ran out gets a bundle without one. Signatures are verified by
/// `processPreKeyBundle`, never here.
enum WireBundle {
    /// One LibSignalClient bundle per device in `bundle`, keyed by device id.
    static func bundles(from bundle: MsgrAPI.PreKeyBundle) throws(MessageSendFailure) -> [(
        UInt32,
        LibSignalClient.PreKeyBundle
    )] {
        let identity: IdentityKey
        do {
            identity = try IdentityKey(bytes: bundle.identityKey)
        } catch {
            throw .invalidBundle
        }
        return try bundle.devices.map { device throws(MessageSendFailure) in
            guard let deviceId = UInt32(exactly: device.deviceId),
                  let registrationId = UInt32(exactly: device.registrationId),
                  let signedId = UInt32(exactly: device.signedPreKey.keyId),
                  let kyberId = UInt32(exactly: device.pqPreKey.keyId)
            else { throw .invalidBundle }
            do {
                let kyberKey = try KyberWireKey.kemPublicKey(fromWire: device.pqPreKey.publicKey)
                let signedKey = try PublicKey(device.signedPreKey.publicKey)
                if let preKey = device.preKey {
                    guard let preKeyId = UInt32(exactly: preKey.keyId) else { throw MessageSendFailure.invalidBundle }
                    return try (deviceId, LibSignalClient.PreKeyBundle(
                        registrationId: registrationId,
                        deviceId: deviceId,
                        prekeyId: preKeyId,
                        prekey: PublicKey(preKey.publicKey),
                        signedPrekeyId: signedId,
                        signedPrekey: signedKey,
                        signedPrekeySignature: device.signedPreKey.signature,
                        identity: identity,
                        kyberPrekeyId: kyberId,
                        kyberPrekey: kyberKey,
                        kyberPrekeySignature: device.pqPreKey.signature
                    ))
                }
                return try (deviceId, LibSignalClient.PreKeyBundle(
                    registrationId: registrationId,
                    deviceId: deviceId,
                    signedPrekeyId: signedId,
                    signedPrekey: signedKey,
                    signedPrekeySignature: device.signedPreKey.signature,
                    identity: identity,
                    kyberPrekeyId: kyberId,
                    kyberPrekey: kyberKey,
                    kyberPrekeySignature: device.pqPreKey.signature
                ))
            } catch {
                throw .invalidBundle
            }
        }
    }
}
