import Foundation
import MsgrCore
import MsgrStorage

/// The checks the importer makes on the decrypted index and manifest before anything is written (MSGR-32.14-IOS). All
/// of them are structural: an archive that fails one is `malformed`, never partly imported.
enum HistoryImportValidation {
    /// The most ciphertext the importer reads into memory for the index or the manifest (16 MiB); a larger part is
    /// refused as malformed instead of blowing up memory.
    static let maxDocumentBytes = 16 * 1024 * 1024
    /// Allowed clock skew between the phone's media cutoff and this iPad's own link start.
    static let skewMilliseconds: Int64 = 3_600_000

    /// The index by part number: unique part numbers, part 0 present, never the index part's own number, every
    /// attachment id a lowercase UUID. Nil when any of it is off.
    static func parts(of index: HistoryArchiveIndex) -> [UInt32: HistoryArchiveIndex.Part]? {
        var parts: [UInt32: HistoryArchiveIndex.Part] = [:]
        for part in index.parts {
            guard part.index != HistoryArchiver.indexPart, parts[part.index] == nil,
                  isLowercaseUUID(part.attachmentId), part.digest.count == HistoryTransferEnvelope.digestLength
            else { return nil }
            parts[part.index] = part
        }
        return parts[0] == nil ? nil : parts
    }

    /// Whether the manifest is the one the decision names and is internally consistent.
    static func isConsistent(
        _ manifest: HistoryArchiveManifest,
        decision: HistoryImportDecision,
        parts: [UInt32: HistoryArchiveIndex.Part]
    ) -> Bool {
        guard manifest.archiveId == decision.archiveId, manifest.aci.lowercased() == decision.binding.aci.lowercased(),
              manifest.deviceId == decision.binding.deviceId, manifest.expiresAt == decision.expiresAt,
              manifest.mediaCutoff <= manifest.createdAt
        else { return false }
        var conversations = Set<String>()
        for conversation in manifest.conversations {
            guard ConversationKind(rawValue: conversation.kind) != nil, conversations.insert(conversation.id).inserted
            else { return false }
        }
        var messages = Set<String>()
        for message in manifest.messages {
            guard MessageDirection(rawValue: message.direction) != nil, conversations.contains(message.conversationId),
                  messages.insert(message.id).inserted
            else { return false }
        }
        var mediaParts = Set<UInt32>()
        for media in manifest.media {
            guard media.part >= 1, parts[media.part] != nil, mediaParts.insert(media.part).inserted,
                  messages.contains(media.messageId), media.size >= 0, !media.contentType.isEmpty
            else { return false }
        }
        return true
    }

    /// The first message timestamp whose media this iPad keeps: the phone's cutoff, never earlier than this iPad's own
    /// link start less the 45-day window and the skew allowance.
    static func effectiveCutoff(manifestCutoff: Int64, linkStartedAt: Int64) -> Int64 {
        max(manifestCutoff, linkStartedAt - HistoryTransferRules.mediaWindowMilliseconds - skewMilliseconds)
    }

    private static func isLowercaseUUID(_ text: String) -> Bool {
        UUID(uuidString: text)?.uuidString.lowercased() == text
    }
}
