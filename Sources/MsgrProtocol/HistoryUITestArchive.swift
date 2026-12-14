#if DEBUG
    import CryptoKit
    import Foundation
    import LibSignalClient
    import MsgrAPI
    import MsgrCore

    /// DEBUG builds only (MSGR-32.14-IOS): the in-process "phone" of the history-import UI tests. It builds a real
    /// archive with the PUBLISHED contract primitives (`HistoryArchiver.partKey`, `AttachmentCipher.seal`, the
    /// canonical manifest / index encoders, the production `HistoryTransferEnvelope.seal`), sealed to the contract
    /// vector's link-session key (32 × 0x11), so the shell's coordinator, importer and store run unchanged over it.
    /// Nothing here is reachable from a Release build.
    public enum HistoryUITestArchive {
        /// The contract vector's link-session private key (32 × 0x11).
        public static let newDevicePrivateKey = Data(repeating: 0x11, count: 32)
        public static let archiveId = "00000000-0000-4000-8000-0000000000a1"
        public static let indexAttachmentId = "00000000-0000-4000-8000-0000000000b1"
        public static let manifestAttachmentId = "00000000-0000-4000-8000-0000000000c0"

        /// What one scripted phone produced.
        public struct Built: @unchecked Sendable {
            /// The decision envelope, sealed to the vector's link-session public key.
            public let decision: ProvisioningEnvelopeBody
            /// The same key the iPad's link flow would have retained (`HistoryDecisionKey`).
            public let key: HistoryDecisionKey
            /// The ciphertext of each relay attachment, by id.
            public let parts: [String: Data]
        }

        /// A transfer of `messages` in `conversations` for `binding`; `corrupt` flips one ciphertext byte of part 0
        /// AFTER its digest went into the index, so the importer must refuse it. Nil only if a primitive fails.
        public static func transfer(
            binding: HistoryTransferEnvelope.Binding,
            conversations: [HistoryArchiveManifest.Conversation],
            messages: [HistoryArchiveManifest.Message],
            now: Int64,
            corrupt: Bool
        ) -> Built? {
            let archiveKey = Data(repeating: 0x44, count: HistoryTransferRules.archiveKeyBytes)
            let manifest = HistoryArchiveManifest(
                archiveId: archiveId,
                aci: binding.aci,
                deviceId: binding.deviceId,
                createdAt: now,
                mediaCutoff: HistoryTransferRules.mediaCutoff(linkSessionStart: now),
                conversations: conversations,
                messages: messages,
                media: []
            )
            guard var part0 = seal(manifest.encoded(), index: 0, archiveKey: archiveKey) else { return nil }
            let index = HistoryArchiveIndex(
                archiveId: archiveId,
                parts: [
                    .init(
                        index: 0, attachmentId: manifestAttachmentId, size: Int64(part0.count),
                        digest: Data(SHA256.hash(data: part0))
                    ),
                ]
            )
            guard let indexPart = seal(index.encoded(), index: HistoryArchiver.indexPart, archiveKey: archiveKey),
                  let privateKey = try? PrivateKey(newDevicePrivateKey),
                  let sealed = try? HistoryTransferEnvelope.seal(
                      HistoryTransferEnvelope.Plaintext(
                          binding: binding,
                          archive: HistoryTransferEnvelope.Archive(
                              archiveId: archiveId,
                              archiveKey: archiveKey,
                              indexAttachmentId: indexAttachmentId,
                              indexDigest: Data(SHA256.hash(data: indexPart)),
                              expiresAt: manifest.expiresAt
                          )
                      ).encoded(),
                      to: privateKey.publicKey.serialize()
                  )
            else { return nil }
            if corrupt, !part0.isEmpty {
                part0[part0.count - 1] ^= 0xFF
            }
            return Built(
                decision: sealed,
                key: HistoryDecisionKey(privateKey),
                parts: [manifestAttachmentId: part0, indexAttachmentId: indexPart]
            )
        }

        /// A Start fresh decision for `binding`, sealed to the same key.
        public static func startFresh(binding: HistoryTransferEnvelope.Binding) -> Built? {
            guard let privateKey = try? PrivateKey(newDevicePrivateKey),
                  let sealed = try? HistoryTransferEnvelope.seal(
                      HistoryTransferEnvelope.Plaintext(startFreshFor: binding).encoded(),
                      to: privateKey.publicKey.serialize()
                  )
            else { return nil }
            return Built(decision: sealed, key: HistoryDecisionKey(privateKey), parts: [:])
        }

        private static func seal(_ plaintext: Data, index: UInt32, archiveKey: Data) -> Data? {
            guard let key = try? HistoryArchiver.partKey(archiveKey: archiveKey, index: index) else { return nil }
            return try? AttachmentCipher.seal(plaintext, key: key, nonce: HistoryArchiver.partNonce)
        }
    }
#endif
