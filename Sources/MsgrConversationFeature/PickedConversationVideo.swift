#if os(iOS)
    import CoreTransferable
    import Foundation
    import MsgrCore
    import UniformTypeIdentifiers

    /// Owns a private copy before the Photos picker releases its temporary file.
    struct PickedConversationVideo: Transferable {
        let draft: AttachmentDraft

        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .movie) { imported in
                try copy(imported.file)
            }
        }

        private static func copy(_ source: URL) throws -> PickedConversationVideo {
            let size = try Int64(source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
            guard size <= AttachmentLimits.maxCiphertextBytes, AttachmentLimits.fits(plaintextCount: size) else {
                throw AttachmentSendRefusal.tooLarge
            }
            let isMP4 = ["mp4", "m4v"].contains(source.pathExtension.lowercased())
            let directory = AttachmentScratch.directory(AttachmentScratch.outgoingName)
            let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
            let files = FileManager.default
            try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
            let destination = directory.appendingPathComponent(UUID().uuidString.lowercased())
                .appendingPathExtension(isMP4 ? "mp4" : "mov")
            guard files.createFile(atPath: destination.path, contents: nil, attributes: attributes) else {
                throw CocoaError(.fileWriteUnknown)
            }
            do {
                let input = try FileHandle(forReadingFrom: source)
                defer { try? input.close() }
                let output = try FileHandle(forWritingTo: destination)
                defer { try? output.close() }
                while let chunk = try input.read(upToCount: AttachmentLimits.chunkSize), !chunk.isEmpty {
                    try Task.checkCancellation()
                    try output.write(contentsOf: chunk)
                }
                return PickedConversationVideo(draft: AttachmentDraft(
                    content: .file(destination), contentType: isMP4 ? "video/mp4" : "video/quicktime",
                    fileName: nil, byteCount: size, ownsFile: true, isExpiringVideo: true
                ))
            } catch {
                try? files.removeItem(at: destination)
                throw error
            }
        }
    }
#endif
