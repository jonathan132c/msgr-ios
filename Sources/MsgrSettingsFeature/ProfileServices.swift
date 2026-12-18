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
    /// MSGR-33.7-IOS: whether the account's own avatar draws the screenshot warning dot (its phone allows
    /// screenshots), now and after every committed change to the stored flag. A thrown or failed stream is unknown:
    /// no dot.
    func screenshotsAllowedUpdates() async throws -> AsyncThrowingStream<Bool, any Error>
}

public extension ProfileEditing {
    func screenshotsAllowedUpdates() async throws -> AsyncThrowingStream<Bool, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
