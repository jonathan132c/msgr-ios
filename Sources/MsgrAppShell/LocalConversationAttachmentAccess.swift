import AVFoundation
import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
import MsgrStorage
import UniformTypeIdentifiers

/// The conversation screen's local file access (MSGR-5.5-IOS) over the ONE shared database (`LaunchDatabase`) and the
/// encrypted attachment store: it decrypts stored files for display and never touches the network, so a UI-test
/// launch uses it as-is over its throwaway database and store.
///
/// Invariants:
/// - Only a `stored` file is ever decrypted; a pending, failed or consumed one throws `.unavailable`. `imageData`
///   (thumbnails, the MSGR-5.9-IOS image viewer) refuses a view-once photo too: only `openViewOnce` reads one.
/// - `openViewOnce` consumes the photo as it opens it: the bytes are read into memory, the file is deleted FIRST and
///   the row marked consumed only after the delete succeeded, so the "View-once photo · opened" label can never
///   appear while the photo still exists on disk, and killing the app while the viewer is up cannot re-show it. A
///   failed delete throws and the photo is not shown.
/// - A voice message's waveform is computed once (decrypted to a protected temp file, read with `AVAudioFile`, reduced
///   by `WaveformSampler`), stored, and the temp file deleted.
/// - Nothing here logs.
struct LocalConversationAttachmentAccess: ConversationAttachmentAccess {
    enum AccessError: Error {
        /// The file is not stored (pending, failed, consumed) or the message has none.
        case unavailable
    }

    let database: LaunchDatabase
    let store: EncryptedAttachmentStore

    func imageData(messageID: String, position: Int) async throws -> Data {
        let (record, file) = try storedFile(messageID: messageID, position: position)
        // MSGR-5.9-IOS: a view-once photo is read only by `openViewOnce`, which consumes it; a thumbnail or the
        // image viewer can never show it without consuming it.
        guard !record.viewOnce else { throw AccessError.unavailable }
        return try store.read(file)
    }

    func openTempFile(messageID: String, position: Int) async throws -> URL {
        let (record, file) = try storedFile(messageID: messageID, position: position)
        return try store.exportProtectedTemp(file, fileName: Self.tempName(record))
    }

    func closeTempFile(_ url: URL) async {
        store.closeTemp(url)
    }

    func openViewOnce(messageID: String) async throws -> Data {
        let record = try viewOnceRecord(messageID: messageID)
        guard record.state == .stored, let file = record.localFile else { throw AccessError.unavailable }
        let data = try store.read(file)
        try store.delete(fileID: file.fileID)
        try messages().markConsumed(messageID: messageID, position: record.position)
        return data
    }

    func waveform(messageID: String) async throws -> [UInt8] {
        let messages = try messages()
        guard let record = try messages.attachments(messageID: messageID).first(where: {
            AttachmentPresentation(contentType: $0.contentType, durationMs: $0.durationMs) == .voice
        }) else { throw AccessError.unavailable }
        if let stored = record.waveform {
            return stored
        }
        guard record.state == .stored, let file = record.localFile else { throw AccessError.unavailable }
        let temp = try store.exportProtectedTemp(file, fileName: Self.tempName(record))
        defer { store.closeTemp(temp) }
        let bars = try WaveformSampler.bars(from: Self.levels(ofAudioAt: temp))
        try messages.setWaveform(messageID: messageID, position: record.position, bars: bars)
        return bars
    }

    // MARK: - Helpers

    private func messages() throws -> MessageStore {
        try MessageStore(database: database.database())
    }

    private func storedFile(
        messageID: String,
        position: Int
    ) throws -> (record: AttachmentRecord, file: AttachmentLocalFile) {
        let record = try messages().attachment(messageID: messageID, position: position)
        guard record.state == .stored, let file = record.localFile else { throw AccessError.unavailable }
        return (record, file)
    }

    private func viewOnceRecord(messageID: String) throws -> AttachmentRecord {
        guard let record = try messages().attachments(messageID: messageID).first(where: \.viewOnce) else {
            throw AccessError.unavailable
        }
        return record
    }

    /// The temp file's name: the original name, else one with the content type's extension (Quick Look and
    /// `AVAudioPlayer` go by it).
    static func tempName(_ record: AttachmentRecord) -> String {
        if let name = record.fileName, !name.isEmpty {
            return name
        }
        // audio/mp4 is a voice message's AAC `.m4a` (UTType would say `.mp4`).
        let ext = record.contentType.lowercased() == "audio/mp4"
            ? "m4a"
            : UTType(mimeType: record.contentType)?.preferredFilenameExtension ?? "bin"
        return "attachment.\(ext)"
    }

    /// One RMS level per 1 024 frames of the file's first channel, read in blocks so a long recording never sits in
    /// memory as raw samples.
    static func levels(ofAudioAt url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let block: AVAudioFrameCount = 1024
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block * 64) else { return [] }
        var levels: [Float] = []
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { break }
            var start = 0
            let count = Int(buffer.frameLength)
            while start < count {
                let end = min(start + Int(block), count)
                var sum: Float = 0
                for index in start ..< end {
                    sum += channel[index] * channel[index]
                }
                levels.append((sum / Float(end - start)).squareRoot())
                start = end
            }
        }
        return levels
    }
}
