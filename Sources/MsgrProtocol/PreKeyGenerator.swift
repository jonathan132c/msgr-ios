import Foundation
import LibSignalClient
import MsgrAPI

/// Builds prekey records and their wire form through LibSignalClient only. Pure functions of their inputs (plus fresh
/// randomness); `PreKeyManager` decides ids, timestamps and when to store and upload.
enum PreKeyGenerator {
    /// One-time EC prekeys, one per id.
    static func oneTimeRecords(ids: [UInt32]) throws(PreKeyFailure) -> [PreKeyRecord] {
        do {
            return try ids.map { try PreKeyRecord(id: $0, privateKey: PrivateKey.generate()) }
        } catch {
            throw .keyGenerationFailed
        }
    }

    /// A Kyber-1024 record, signed by the identity key over its 1569-byte serialized public key (0x08 || key).
    static func kyberRecord(
        id: UInt32,
        at timestamp: UInt64,
        identity: IdentityKeyPair
    ) throws(PreKeyFailure) -> KyberPreKeyRecord {
        let keyPair = KEMKeyPair.generate()
        let signature = identity.privateKey.generateSignature(message: keyPair.publicKey.serialize())
        do {
            return try KyberPreKeyRecord(id: id, timestamp: timestamp, keyPair: keyPair, signature: signature)
        } catch {
            throw .keyGenerationFailed
        }
    }

    /// An EC signed prekey, signed by the identity key over its 33-byte serialized public key.
    static func signedPreKeyRecord(
        id: UInt32,
        at timestamp: UInt64,
        identity: IdentityKeyPair
    ) throws(PreKeyFailure) -> SignedPreKeyRecord {
        let privateKey = PrivateKey.generate()
        let signature = identity.privateKey.generateSignature(message: privateKey.publicKey.serialize())
        do {
            return try SignedPreKeyRecord(id: id, timestamp: timestamp, privateKey: privateKey, signature: signature)
        } catch {
            throw .keyGenerationFailed
        }
    }

    /// The `PUT /keys` body: the 33-byte identity key, EC keys as their 33-byte serialization, Kyber keys as the raw
    /// 1568 bytes (`KyberWireKey`), each with the signature stored in its record.
    static func upload(
        identity: IdentityKeyPair,
        signed: SignedPreKeyRecord,
        lastResort: KyberPreKeyRecord,
        preKeys: [PreKeyRecord],
        kyberPreKeys: [KyberPreKeyRecord]
    ) throws(PreKeyFailure) -> PreKeyUpload {
        do {
            return try PreKeyUpload(
                identityKey: identity.publicKey.serialize(),
                signedPreKey: SignedPreKey(
                    keyId: Int(signed.id),
                    publicKey: signed.publicKey().serialize(),
                    signature: signed.signature
                ),
                pqLastResortPreKey: wireKyber(lastResort),
                oneTimePreKeys: preKeys.map { try PreKey(keyId: Int($0.id), publicKey: $0.publicKey().serialize()) },
                pqOneTimePreKeys: kyberPreKeys.map { try wireKyber($0) }
            )
        } catch let failure as PreKeyFailure {
            throw failure
        } catch {
            throw .keyGenerationFailed
        }
    }

    private static func wireKyber(_ record: KyberPreKeyRecord) throws -> SignedPreKey {
        try SignedPreKey(
            keyId: Int(record.id),
            publicKey: KyberWireKey.wireBytes(record.publicKey()),
            signature: record.signature
        )
    }
}
