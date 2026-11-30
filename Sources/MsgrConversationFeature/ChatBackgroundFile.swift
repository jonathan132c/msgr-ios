import Foundation
#if os(iOS)
    import CoreTransferable
    import UniformTypeIdentifiers
#endif

/// Keep the provider file open while ImageIO reads it. The provider can unlink its URL after the import returns.
final class ChatBackgroundFile: Sendable {
    private let handle: FileHandle

    /// Darwin exposes an open descriptor as a seekable file even after its original directory entry is gone.
    var url: URL {
        URL(fileURLWithPath: "/dev/fd/\(handle.fileDescriptor)")
    }

    init(opening url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
    }

    /// Adapt bytes a caller already owns to the file-based encoder. Darwin unlinks tmpfile() before it returns.
    init(data: Data) async throws {
        guard let temporary = tmpfile() else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { fclose(temporary) }
        let descriptor = dup(fileno(temporary))
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.seek(toOffset: 0)
    }
}

#if os(iOS)
    extension ChatBackgroundFile: Transferable {
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: true) { received in
                try ChatBackgroundFile(opening: received.file)
            }
        }
    }
#endif
