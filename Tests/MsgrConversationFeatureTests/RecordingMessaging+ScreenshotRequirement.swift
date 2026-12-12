import Foundation
import MsgrConversationFeature

/// MSGR-33.10-IOS: the recording fake's `setScreenshotRequirement` — records the call, waits at the hooks' gate when
/// one is set (the in-flight boundary a test holds open, never a sleep), then throws when `failNext…` armed it. Kept
/// apart so `RecordingMessaging` stays within the type and file length.
extension RecordingMessaging {
    func failNextSetScreenshotRequirement() {
        screenshotRequirement.failure.arm()
    }

    /// Holds the next calls at `gate` until the test releases it.
    func holdSetScreenshotRequirement(at gate: DisbandGate) {
        screenshotRequirement.setGate(gate)
    }

    func setScreenshotRequirement(_ on: Bool, conversationID: String) async throws {
        let fails = screenshotRequirement.failure.take()
        screenshotRequirement.record(ScreenshotRequirementCall(conversationID: conversationID, on: on))
        await screenshotRequirement.gate?.arrive()
        if fails {
            throw SendFailed()
        }
    }
}

/// One `setScreenshotRequirement` call.
struct ScreenshotRequirementCall: Equatable {
    let conversationID: String
    let on: Bool
}

/// The recorded calls, the armed failure and the optional gate of `setScreenshotRequirement`. Thread-safe.
final class ScreenshotRequirementHooks: @unchecked Sendable {
    let failure = OneShotFailure()
    private let lock = NSLock()
    private var held: DisbandGate?
    private var recorded: [ScreenshotRequirementCall] = []

    var gate: DisbandGate? {
        lock.withLock { held }
    }

    var calls: [ScreenshotRequirementCall] {
        lock.withLock { recorded }
    }

    func setGate(_ gate: DisbandGate) {
        lock.withLock { held = gate }
    }

    func record(_ call: ScreenshotRequirementCall) {
        lock.withLock { recorded.append(call) }
    }
}
