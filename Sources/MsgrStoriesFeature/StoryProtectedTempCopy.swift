import Foundation

/// MSGR-11.178-IOS: the picked story video's temporary copy, protected from its first byte. The destination is created
/// EMPTY with `.complete` file protection (iOS) — so the plaintext, which may still carry its QuickTime location, never
/// sits on disk under the default class — and the source is streamed into it a chunk at a time. Any failure after the
/// destination exists (a failed open, read, write or close) deletes it before rethrowing, so no path leaves a copy
/// nobody holds a URL to. Replaces the picker's `copyItem` + `setAttributes` pair (StoryComposerMediaParts.swift).
enum StoryProtectedTempCopy {
    /// One read / write step; a 30 s clip is never held in memory whole.
    static let chunkSize = 1 << 20

    /// The creation attributes: `.complete` protection on iOS; none where the attribute does not exist (macOS), the
    /// `ProtectedFile` rule.
    static var attributes: [FileAttributeKey: Any]? {
        #if os(iOS)
            [.protectionKey: FileProtectionType.complete]
        #else
            nil
        #endif
    }

    /// Copies `source` to a new protected file at `destination`. `create` and `write` are seams for tests (a recording
    /// create, a failing write); production uses FileManager and FileHandle.
    static func copy(
        _ source: URL,
        to destination: URL,
        create: (_ path: String, _ attributes: [FileAttributeKey: Any]?) -> Bool = {
            FileManager.default.createFile(atPath: $0, contents: nil, attributes: $1)
        },
        write: (_ chunk: Data, _ handle: FileHandle) throws -> Void = { try $1.write(contentsOf: $0) }
    ) throws {
        guard create(destination.path, attributes) else {
            try? FileManager.default.removeItem(at: destination)
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: destination)
            do {
                while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
                    try write(chunk, output)
                }
                try output.close()
            } catch {
                try? output.close()
                throw error
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}
