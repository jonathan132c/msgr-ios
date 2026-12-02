import CoreTransferable
import Foundation
import UniformTypeIdentifiers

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

/// MSGR-29.3-IOS: never opened in place. An in-place file can be the provider's original outside this app's container,
/// readable only inside a security scope this import never opens, which fails a valid pick; a copy is always the app's
/// own file, and the open descriptor still outlives the provider's unlink. Built on every platform (PhotosPicker is
/// iOS-only) so `swift test` drives this exact import through `NSItemProvider.loadTransferable`.
extension ChatBackgroundFile: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: false) { received in
            try ChatBackgroundFile(opening: received.file)
        }
    }
}
