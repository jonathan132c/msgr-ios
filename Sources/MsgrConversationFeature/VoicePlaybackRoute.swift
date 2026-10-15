/// Where a playing voice message is heard (MSGR-5.5-IOS): the earpiece while the phone is held to the ear, the
/// loudspeaker otherwise. Platform-free so the routing rule is unit-tested on macOS; the iOS `VoicePlayer` maps it onto
/// `AVAudioSession`.
///
/// Invariant: the `.playAndRecord` session must NOT default to the speaker. The earpiece is reached by clearing the
/// output override (`.none`), which falls back to the category's default route; with `.defaultToSpeaker` that default
/// is the loudspeaker, so the phone at the ear would still play out loud.
enum VoicePlaybackRoute: Equatable, Sendable {
    case earpiece
    case speaker

    /// Whether the playback session asks for `.defaultToSpeaker`: never (see the invariant), so the `.playAndRecord`
    /// default route is the receiver and the speaker is only ever an explicit override.
    static let categoryDefaultsToSpeaker = false

    /// The route for the proximity sensor's state.
    static func forProximity(nearEar: Bool) -> VoicePlaybackRoute {
        nearEar ? .earpiece : .speaker
    }
}
