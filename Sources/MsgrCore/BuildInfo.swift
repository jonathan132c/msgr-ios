import Foundation

/// The installed app's marketing version, including the version stamped by release CI.
public enum BuildInfo {
    /// SwiftPM tools and previews have no application plist, so use the local development version there.
    public static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? "0.1.0"
}
