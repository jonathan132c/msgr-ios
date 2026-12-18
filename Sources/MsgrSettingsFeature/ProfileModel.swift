import Foundation
import MsgrCore
import Observation

/// The Profile screen's state (MSGR-2.9-IOS), macOS-buildable so every behaviour is pinned by `swift test`.
///
/// Invariants:
/// - The name is capped at `ProfileName.maxLength` and the about text at `ProfileAbout.maxLength` as they are typed, so
///   what the screen shows is what will be stored.
/// - A picked photo is stored only as `AvatarImage.jpeg` (resized, metadata stripped); one ImageIO cannot read is
///   refused with a message, never stored as picked.
/// - Save goes through `ProfileEditing`: "Saved" only when the server confirmed it; a failed upload says it was saved
///   on this phone and will be sent later (the shell retries on the next launch or foreground).
/// - There is no phone-number field, and nothing here logs.
@MainActor
@Observable
public final class ProfileModel {
    /// Where the screen is.
    public enum Phase: Equatable, Sendable {
        case loading
        case ready
        case saving
    }

    public private(set) var phase: Phase = .loading
    /// The status line under the form (a static message, never echoing the name).
    public private(set) var message: String?
    public private(set) var messageIsFailure = false
    public private(set) var avatar: Data?
    /// MSGR-33.7-IOS: the account's phone allows screenshots, so the own avatar draws the warning dot. Followed while
    /// the screen shows (`observeScreenshotsAllowed()`), so a Block screenshots change redraws it without reopening.
    public private(set) var screenshotsAllowed = false

    public var name = "" {
        didSet {
            if name.count > ProfileName.maxLength {
                name = String(name.prefix(ProfileName.maxLength))
            }
        }
    }

    public var about = "" {
        didSet {
            if about.count > ProfileAbout.maxLength {
                about = String(about.prefix(ProfileAbout.maxLength))
            }
        }
    }

    @ObservationIgnored private let editor: any ProfileEditing
    @ObservationIgnored private var saved: EditableProfile = .empty

    public init(editor: any ProfileEditing) {
        self.editor = editor
    }

    /// The initials the avatar placeholder draws (the same rule as every chat row).
    public var initials: String {
        AvatarMonogram.initials(for: name)
    }

    /// Whether Save would change anything.
    public var hasChanges: Bool {
        current != saved
    }

    public var canSave: Bool {
        phase == .ready && hasChanges
    }

    private var current: EditableProfile {
        EditableProfile(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            about: about.trimmingCharacters(in: .whitespacesAndNewlines),
            avatar: avatar
        )
    }

    /// Loads the stored profile (the screen's `.task`).
    public func load() async {
        do {
            let profile = try await editor.load()
            saved = profile
            name = profile.name
            about = profile.about
            avatar = profile.avatar
        } catch {
            show("Could not read your profile.", failure: true)
        }
        phase = .ready
    }

    /// MSGR-33.7-IOS: follows the stored flag behind the own avatar's warning dot until the caller's task (the
    /// screen's `.task`) is cancelled. Unreadable is no dot, never a guess.
    public func observeScreenshotsAllowed() async {
        do {
            for try await allowed in try await editor.screenshotsAllowedUpdates() {
                guard !Task.isCancelled else { return }
                screenshotsAllowed = allowed
            }
        } catch {
            guard !Task.isCancelled else { return }
            screenshotsAllowed = false
        }
    }

    /// A photo was picked: stored as a resized, metadata-free JPEG, or refused.
    public func setAvatar(imageData: Data) {
        guard let jpeg = AvatarImage.jpeg(from: imageData) else {
            show("That photo could not be used. Try another one.", failure: true)
            return
        }
        avatar = jpeg
        message = nil
    }

    public func removeAvatar() {
        avatar = nil
    }

    /// Saves the edit. True when the server confirmed it.
    @discardableResult
    public func save() async -> Bool {
        guard canSave else { return false }
        let edit = current
        phase = .saving
        defer { phase = .ready }
        do throws(ProfileEditFailure) {
            let result = try await editor.save(edit)
            saved = edit
            switch result {
            case .uploaded:
                show("Saved. People you message can see it.", failure: false)
                return true
            case .savedLocally:
                show("Saved on this phone. msgr will upload it when you are back online.", failure: false)
                return false
            }
        } catch .invalidName {
            show("That name is too long or contains an unsupported character.", failure: true)
        } catch .invalidAbout {
            show("That about text is too long or contains an unsupported character.", failure: true)
        } catch .tooLarge {
            show("That photo is too large. Try another one.", failure: true)
        } catch {
            show("Could not save your profile. Try again.", failure: true)
        }
        return false
    }

    private func show(_ text: String, failure: Bool) {
        message = text
        messageIsFailure = failure
    }
}
