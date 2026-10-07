import Foundation
import MsgrAPI

/// The composition root: process-wide dependencies built once at launch.
///
/// `launch` reads `MSGR_BASE_URL` from the app's Info.plist and refuses a non-https value with a fatal error
/// naming the key, before any screen or request exists. Later tickets hang the credential store and the
/// authenticated `MsgrClient` here.
struct AppEnvironment: Sendable {
    let baseURL: URL

    /// Built on first access (the first `ShellView`), exactly once.
    static let launch = AppEnvironment(baseURL: MsgrBaseURL.requireFromMainBundle())

    /// An unauthenticated client for the registration routes; device-auth routes need a credential.
    var registrationClient: MsgrClient {
        MsgrClient(baseURL: baseURL)
    }
}
