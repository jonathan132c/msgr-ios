#if DEBUG
    import Foundation
    import MsgrChatsFeature
    import MsgrSettingsFeature

    /// DEBUG builds only: the UI-test Find contacts and Profile editor seams (MSGR-2.9-IOS), split out of
    /// `UITestLaunchMode.swift` so that file stays under the SwiftLint file length. Compiled out of Release.
    extension UITestLaunchMode {
        /// `-msgr-ui-test-contacts fixture|denied` (MSGR-2.9-IOS): Find contacts over a scripted address book and
        /// discovery, never Contacts or the network. `fixture` starts undetermined, is granted on Continue and finds
        /// Mara Okafor; `denied` is refused for good.
        static let contactsArgument = "-msgr-ui-test-contacts"

        /// The scripted Find contacts the launch asks for; nil (no entry) without the argument.
        static func contactDiscovery(
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> (any ContactDiscovering)? {
            guard let index = arguments.firstIndex(of: contactsArgument), arguments.indices.contains(index + 1) else {
                return nil
            }
            return ContactDiscoveryStub(denied: arguments[index + 1] == "denied")
        }

        final class ContactDiscoveryStub: ContactDiscovering, @unchecked Sendable {
            private let lock = NSLock()
            private var current: ContactsAccess

            init(denied: Bool) {
                current = denied ? .denied : .notDetermined
            }

            func access() async -> ContactsAccess {
                lock.withLock { current }
            }

            func requestAccess() async -> ContactsAccess {
                lock.withLock {
                    if current == .notDetermined {
                        current = .authorized
                    }
                    return current
                }
            }

            func discover() async throws(ContactDiscoveryFailure) -> [DiscoveredContact] {
                guard await access() == .authorized else { return [] }
                return [DiscoveredContact(
                    aci: "00000000-0000-4000-8000-0000000000aa",
                    displayName: "Mara Okafor",
                    contactName: "Mara Okafor"
                )]
            }
        }

        /// The UI-test Profile editor (MSGR-2.9-IOS): keeps the edit in memory and reports it uploaded, no network.
        final class ProfileEditor: ProfileEditing, @unchecked Sendable {
            private let lock = NSLock()
            private var stored = EditableProfile.empty

            func load() async throws -> EditableProfile {
                lock.withLock { stored }
            }

            func save(_ profile: EditableProfile) async throws(ProfileEditFailure) -> ProfileSaveResult {
                lock.withLock { stored = profile }
                return .uploaded
            }
        }
    }
#endif
