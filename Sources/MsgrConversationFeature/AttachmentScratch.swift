import Foundation

/// The conversation screen's plaintext scratch directories in the system temporary directory (MSGR-5.5-IOS): a picked
/// file's private copy (`msgr-outgoing`) and a voice recording (`msgr-voice`). Each is deleted once sent or discarded,
/// but a crash or kill before that leaves it, and iOS purges the temporary directory only eventually — so the shell
/// calls `purge` once at cold launch, before any screen can create a new one.
public enum AttachmentScratch {
    /// A picked file's private copy, until it is sealed and sent.
    public static let outgoingName = "msgr-outgoing"
    /// A voice recording, until it is sent or discarded.
    public static let voiceName = "msgr-voice"

    /// `name`'s directory under `base` (the system temporary directory by default).
    public static func directory(
        _ name: String,
        in base: URL = FileManager.default.temporaryDirectory
    ) -> URL {
        base.appendingPathComponent(name, isDirectory: true)
    }

    /// Deletes both scratch directories under `base`. Never throws: what cannot be deleted is tried again next launch.
    public static func purge(in base: URL = FileManager.default.temporaryDirectory) {
        for name in [outgoingName, voiceName] {
            try? FileManager.default.removeItem(at: directory(name, in: base))
        }
    }
}
