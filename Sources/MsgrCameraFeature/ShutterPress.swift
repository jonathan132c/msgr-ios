/// The shutter's press (MSGR-31.4-IOS), kept out of `CameraShutter` so its rules are tested: the press's first change
/// arms Photo mode's hold, the hold delay passing with the finger still down makes the press record, and the press
/// ending ends a recording hold. A press ENDS when it is lifted AND when the system cancels it (an alert, such as the
/// first clip's microphone prompt, taking the touch) — `CameraShutter` routes both through `ended()`, so a cancelled
/// hold never keeps recording with no finger down, and the next press arms again.
struct ShutterPress: Equatable {
    /// Whether a finger is on the shutter.
    private(set) var pressed = false
    /// Whether this press became a hold that records, so its release is not also a tap. Kept after the press ends —
    /// the button's tap action reads it after the release — and reset when the next press begins.
    private(set) var holdRecords = false

    /// Whether the button's tap (fired on release) is a tap of its own, not the release of a hold.
    var releaseIsTap: Bool {
        !holdRecords
    }

    /// A change of the press: true on its first change, when the hold must be armed.
    mutating func changed() -> Bool {
        guard !pressed else { return false }
        pressed = true
        holdRecords = false
        return true
    }

    /// The hold delay passed: true when the finger is still down, so the press now records.
    mutating func holdFired() -> Bool {
        guard pressed else { return false }
        holdRecords = true
        return true
    }

    /// The press ended, lifted or cancelled: true when a recording hold must end. Ending an ended press does nothing.
    mutating func ended() -> Bool {
        guard pressed else { return false }
        pressed = false
        return holdRecords
    }
}
