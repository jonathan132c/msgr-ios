import Foundation

/// The own profile as the Profile screen edits it (MSGR-2.9-IOS): plain text and an avatar JPEG, all of which stay
/// on this device except as ciphertext. A profile never holds a phone number.
public struct EditableProfile: Equatable, Sendable {
    public var name: String
    public var about: String
    public var avatar: Data?

    public init(name: String, about: String, avatar: Data?) {
        self.name = name
        self.about = about
        self.avatar = avatar
    }

    /// Nothing set yet.
    public static let empty = EditableProfile(name: "", about: "", avatar: nil)
}

/// How a save ended.
public enum ProfileSaveResult: Equatable, Sendable {
    /// Stored and uploaded (the server confirmed it).
    case uploaded
    /// Stored on this device; the upload failed and is retried later (next launch or foreground).
    case savedLocally
}

/// Why a save was refused.
public enum ProfileEditFailure: Error, Equatable, Sendable {
    /// The name does not fit its encrypted field, or contains an unsupported NUL character.
    case invalidName
    /// The about text does not fit its encrypted field, or contains an unsupported NUL character.
    case invalidAbout
    /// The photo is too large even after resizing.
    case tooLarge
    /// It could not be stored on this device.
    case couldNotSave
}

/// Loads and saves the own profile. The shell fills it with MsgrProtocol's `ProfileManager` (seal, upload); this
/// target links neither MsgrProtocol nor MsgrStorage, so the profile is reached only through this seam.
public protocol ProfileEditing: Sendable {
    func load() async throws -> EditableProfile
    func save(_ profile: EditableProfile) async throws(ProfileEditFailure) -> ProfileSaveResult
    /// Whether the own avatar carries the screenshot warning dot (MSGR-33.7-IOS): true only on the primary device while
    /// its Block screenshots setting is off — the very flag it publishes. Read separately from `load()` so it never
    /// counts as an unsaved edit.
    func allowsScreenshots() async -> Bool
    /// `allowsScreenshots()` now and again after every stored change of the setting it follows, until the calling task
    /// is cancelled, so the own dot updates without reopening the screen.
    func observeAllowsScreenshots(_ update: @MainActor @Sendable (Bool) -> Void) async
}

public extension ProfileEditing {
    /// No dot unless the shell says so.
    func allowsScreenshots() async -> Bool {
        false
    }

    /// The current answer once: an editor whose flag never changes has nothing more to report.
    func observeAllowsScreenshots(_ update: @MainActor @Sendable (Bool) -> Void) async {
        await update(allowsScreenshots())
    }
}
