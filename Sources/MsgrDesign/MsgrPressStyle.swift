import SwiftUI
#if DEBUG
    import os
#endif

/// The shared press feedback for buttons, chips and icon buttons. For a label with its own paint boundary,
/// use `paintsLabel: false` and place `msgrPressFill` at that boundary inside the label.
public struct MsgrPressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    private let paintsLabel: Bool
    private let raised: Color?
    private let traceID: String?
    private let onPressChange: (@MainActor (Bool) -> Void)?

    /// Whether the label's entire frame receives the raised fill while held. `raised` replaces `MsgrColor.raised` for a
    /// label hosted on a surface of that same colour, where the default fill would not show. `traceID` identifies
    /// DEBUG UI samples.
    public init(
        paintsLabel: Bool = true,
        raised: Color? = nil,
        traceID: String? = nil,
        onPressChange: (@MainActor (Bool) -> Void)? = nil
    ) {
        self.paintsLabel = paintsLabel
        self.raised = raised
        self.traceID = traceID
        self.onPressChange = onPressChange
    }

    /// Draws the label with the button's current press state.
    public func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        Group {
            if paintsLabel {
                configuration.label.msgrPressFill(isPressed: pressed, raised: raised, traceID: traceID)
            } else {
                configuration.label
            }
        }
        .environment(\.msgrButtonPressed, pressed)
        .onChange(of: pressed) { _, pressed in
            onPressChange?(pressed)
        }
    }
}

package extension EnvironmentValues {
    @Entry var msgrButtonPressed: Bool = false
}

public extension View {
    /// Paints the supplied fill at the existing background boundary. Pass nil for a raised fill only while held.
    /// Omit `isPressed` to use the enclosing button's press state. `traceID` identifies DEBUG UI samples.
    func msgrPressFill(
        _ fill: (any ShapeStyle)? = nil,
        in outline: some InsettableShape,
        isPressed: Bool? = nil,
        traceID: String? = nil
    ) -> some View {
        modifier(MsgrPressFillModifier(
            fill: fill.map { AnyShapeStyle($0) }, raised: nil, outline: outline, isPressed: isPressed, traceID: traceID
        ))
    }

    /// Paints the raised fill (`raised`, else `MsgrColor.raised`) in the default icon-button shape, only while held,
    /// using an existing control's press state.
    func msgrPressFill(isPressed: Bool, raised: Color? = nil, traceID: String? = nil) -> some View {
        modifier(MsgrPressFillModifier(
            fill: nil, raised: raised, outline: MsgrPressMotion.raisedOutline, isPressed: isPressed, traceID: traceID
        ))
    }
}

public extension MsgrColor {
    /// The held fill of a ghost control on a `surface2` host. Dark `raised` equals `surface2`, so the default held fill
    /// would not show there; `border` differs from both in both themes. Feature Style types map to this one token.
    static let surface2PressFill = border
}

enum MsgrPressMotion {
    static let duration: TimeInterval = 0.20
    static let bounce = 0.15
    static let outset: CGFloat = 1
    static let spring = Spring(duration: duration, bounce: bounce)
    static let raisedOutline = RoundedRectangle(cornerRadius: MsgrMetric.headerButtonCornerRadius)

    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(spring)
    }
}

private struct MsgrPressFillModifier<Outline: InsettableShape>: ViewModifier {
    @Environment(\.msgrButtonPressed) private var buttonPressed
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let fill: AnyShapeStyle?
    let raised: Color?
    let outline: Outline
    let isPressed: Bool?
    let traceID: String?

    func body(content: Content) -> some View {
        let pressed = isEnabled && (isPressed ?? buttonPressed)
        #if DEBUG
            let reduceMotion = reduceMotion || MsgrPressDebug.forceReduceMotion
        #endif
        let painted = content.background {
            MsgrPressPaint(
                outline: outline, fill: fill ?? AnyShapeStyle(raised ?? MsgrColor.raised),
                outset: pressed ? MsgrPressMotion.outset : 0,
                opacity: fill != nil || pressed ? 1 : 0, traceID: traceID, pressed: pressed
            )
            .animation(MsgrPressMotion.animation(reduceMotion: reduceMotion), value: pressed)
            .transaction { transaction in
                if reduceMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        #if DEBUG
            if let traceID, MsgrPressDebug.isTracing {
                painted.onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .global)
                } action: { frame in
                    MsgrPressDebug.recordBounds?(traceID, frame)
                }
                .onChange(of: pressed, initial: true) { _, pressed in
                    MsgrPressDebug.recordPressState?(traceID, pressed)
                }
            } else {
                painted
            }
        #else
            painted
        #endif
    }
}

/// Geometry and alpha share an animation sample so the trace observes the values sent to the same paint.
private struct MsgrPressPaint<Outline: InsettableShape>: View, Animatable {
    let outline: Outline
    let fill: AnyShapeStyle
    nonisolated var outset: CGFloat
    nonisolated var opacity: CGFloat
    let traceID: String?
    let pressed: Bool

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(outset, opacity) }
        set {
            outset = newValue.first
            opacity = newValue.second
        }
    }

    var body: some View {
        let alpha = min(1, max(0, opacity))
        MsgrPressOutline(outline: outline, outset: outset, traceID: traceID, pressed: pressed, opacity: alpha)
            .fill(fill)
            .opacity(alpha)
    }
}

/// A shape with the label's proposed size and a path that can grow beyond it.
struct MsgrPressOutline<Outline: InsettableShape>: Shape {
    let outline: Outline
    var outset: CGFloat
    var traceID: String?
    var pressed = false
    var opacity: CGFloat = 1

    nonisolated func path(in rect: CGRect) -> Path {
        let path = paintedPath(in: rect)
        #if DEBUG
            if let traceID, MsgrPressDebug.isTracing, !rect.isEmpty {
                let edges = [
                    CGPoint(x: rect.minX - 0.5, y: rect.midY),
                    CGPoint(x: rect.maxX + 0.5, y: rect.midY),
                    CGPoint(x: rect.midX, y: rect.minY - 0.5),
                    CGPoint(x: rect.midX, y: rect.maxY + 0.5),
                ]
                let curvedRadius = (outline as? RoundedRectangle)?.cornerSize.width ?? min(rect.width, rect.height) / 2
                let radius = outline is Rectangle ? 0 : curvedRadius
                let sample = MsgrPressDebug.Sample(
                    identifier: traceID, pressed: pressed, nominal: rect, painted: path.boundingRect,
                    radius: radius + outset, opacity: opacity, overflowPaint: edges.map { path.contains($0) }
                )
                MsgrPressDebug.enqueue(sample)
            }
        #endif
        return path
    }

    private nonisolated func paintedPath(in rect: CGRect) -> Path {
        let expanded = rect.insetBy(dx: -outset, dy: -outset)
        if let rounded = outline as? RoundedRectangle {
            return RoundedRectangle(
                cornerSize: CGSize(
                    width: max(0, rounded.cornerSize.width + outset),
                    height: max(0, rounded.cornerSize.height + outset)
                ),
                style: rounded.style
            ).path(in: expanded)
        }
        if outline is Capsule || outline is Circle {
            return outline.path(in: expanded)
        }
        if outline is Rectangle {
            return RoundedRectangle(cornerRadius: max(0, outset), style: .circular).path(in: expanded)
        }
        return outline.inset(by: -outset).path(in: rect)
    }
}

#if DEBUG
    /// Records paths evaluated by SwiftUI during opt-in UI tests. Each sample comes from the actual fill shape.
    @MainActor
    public enum MsgrPressDebug {
        /// Launch argument for the opt-in renderer trace.
        public nonisolated static let argument = "-msgr-ui-test-press-probe"
        nonisolated static let isTracing = ProcessInfo.processInfo.arguments.contains(argument)

        /// Overrides the environment only for a UI-test launch.
        public static var forceReduceMotion = false
        /// Receives a batch of distinct paint samples on the main actor.
        public static var record: (([Sample]) -> Void)?
        /// Receives the window-relative layout bounds for a traced fill.
        public static var recordBounds: ((String, CGRect) -> Void)?
        /// Observes the requested press state independently of the animated shape evaluations.
        public static var recordPressState: ((String, Bool) -> Void)?

        private nonisolated static let pending = OSAllocatedUnfairLock(initialState: [Sample]())

        nonisolated static func enqueue(_ sample: Sample) {
            let shouldDrain = pending.withLock { samples in
                let wasEmpty = samples.isEmpty
                if samples.last != sample {
                    // Keep the first samples and the latest if SwiftUI evaluates many paths in one turn.
                    if samples.count == 128 {
                        samples.removeLast()
                    }
                    samples.append(sample)
                }
                return wasEmpty
            }
            guard shouldDrain else { return }
            Task { @MainActor in
                let samples = pending.withLock { samples in
                    let batch = samples
                    samples.removeAll()
                    return batch
                }
                record?(samples)
            }
        }

        /// The evaluated shape, with midpoint samples on each side of its original outline.
        public struct Sample: Codable, Equatable, Sendable {
            public let identifier: String
            public let pressed: Bool
            public let nominal: CGRect
            public let painted: CGRect
            public let radius: CGFloat
            public let opacity: CGFloat
            public let overflowPaint: [Bool]
        }
    }
#endif
