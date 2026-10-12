import Foundation
#if canImport(LocalAuthentication)
    import LocalAuthentication
#endif

/// Device-owner authentication (Face ID / Touch ID, falling back to the passcode) for the app lock (MSGR-4.8-IOS).
/// A protocol so `AppLockController` is testable with a fake on macOS `swift test`; the live one is
/// `LAContextAuthenticator`.
public protocol DeviceOwnerAuthenticating: Sendable {
    /// Whether this device can authenticate its owner at all (biometry or a passcode is set up).
    func canAuthenticate() -> Bool
    /// Asks the owner to authenticate, showing `reason`; true only on success. A failure, a cancel or an unavailable
    /// policy is false — never thrown, so a caller cannot mistake an error for success.
    func authenticate(reason: String) async -> Bool
}

#if canImport(LocalAuthentication)
    /// The live authenticator: `LAContext.evaluatePolicy(.deviceOwnerAuthentication)`, with a fresh context per call so
    /// a previous success is never reused. Needs `NSFaceIDUsageDescription` in the app's Info.plist (project.yml).
    public struct LAContextAuthenticator: DeviceOwnerAuthenticating {
        public init() {}

        public func canAuthenticate() -> Bool {
            LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        }

        public func authenticate(reason: String) async -> Bool {
            let context = LAContext()
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
            do {
                return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            } catch {
                return false
            }
        }
    }
#endif
