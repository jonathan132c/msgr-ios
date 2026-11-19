import SwiftUI

/// Internal DEBUG clock injection, following the existing Reduce Motion override. Release always uses the
/// timeline's date and Date() for the origin. No app-shell or public API is added for this regression seam.
@MainActor
enum TypingIndicatorClock {
    #if DEBUG
        static var now: (@MainActor () -> Date)?
    #endif

    static var controlledDate: Date? {
        #if DEBUG
            now?()
        #else
            nil
        #endif
    }

    static func date(fallback: Date) -> Date {
        controlledDate ?? fallback
    }
}

/// Values supplied to the typing row's actual text, dots and effects in one rendered frame. The origin and the
/// fade's start are deliberately distinct. Geometry is attached only by the DEBUG observation background.
struct TypingIndicatorFrame: Equatable, Sendable {
    let origin: Date
    let date: Date
    let fadeStart: Date?
    let shimmerOffset: Double?
    let dots: [TypingDotPhase]
    let fade: TypingFadePose
    let timelinePaused: Bool
    var size: CGSize = .zero

    func measured(_ size: CGSize) -> Self {
        var frame = self
        frame.size = size
        return frame
    }
}

#if DEBUG
    extension EnvironmentValues {
        /// Relay from inside the timeline's content graph; preferences need not cross its hosting boundary.
        @Entry var typingIndicatorFrameObserver: (@MainActor @Sendable (UUID, [TypingIndicatorFrame]) -> Void)?
    }

    /// Read the preference beside the measured content, inside `TimelineView`, then relay it to the test host.
    /// Each mounted observer has its own ID so teardown cannot clear a subsequent row's frames, and duplicate
    /// indicators remain visible to the host's exactly-one-row assertion.
    struct TypingIndicatorFrameObservation: ViewModifier {
        let frame: TypingIndicatorFrame?
        @Environment(\.typingIndicatorFrameObserver) private var observer
        @State private var observationID = UUID()

        func body(content: Content) -> some View {
            let observer = observer
            let observationID = observationID
            content
                .background {
                    if let frame {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: TypingIndicatorFrameKey.self,
                                value: [frame.measured(geometry.size)]
                            )
                        }
                    }
                }
                .onPreferenceChange(TypingIndicatorFrameKey.self) { frames in
                    Task { @MainActor in observer?(observationID, frames) }
                }
                .onDisappear {
                    Task { @MainActor in observer?(observationID, []) }
                }
        }
    }

    /// Preferences deliver completed layout observations without mutating model state during body evaluation.
    enum TypingIndicatorFrameKey: PreferenceKey {
        static let defaultValue: [TypingIndicatorFrame] = []

        static func reduce(value: inout [TypingIndicatorFrame], nextValue: () -> [TypingIndicatorFrame]) {
            value.append(contentsOf: nextValue())
        }
    }
#endif
