import MsgrDesign
import SwiftUI

/// The live preview slot (MSGR-31.2-IOS): the shell fills it with `LiveCameraCapture`'s preview layer on iOS (or the
/// DEBUG fixture's scene). The screen asks for it ONLY once camera access is granted — a denied camera never builds a
/// preview, so no viewfinder layer is attached (AC3).
public struct CameraPreviewSurface: Sendable {
    private let make: @MainActor @Sendable () -> AnyView

    public init(make: @escaping @MainActor @Sendable () -> AnyView) {
        self.make = make
    }

    @MainActor
    func view() -> AnyView {
        make()
    }
}

/// The viewfinder: the scene behind the live preview, the rule-of-thirds grid while on, the focus square, and the tap
/// (focus + exposure for 1 s), long-press (lock) and pinch (zoom) gestures. Drawn only while access is granted.
struct CameraViewfinder: View {
    let model: CameraModel
    let preview: CameraPreviewSurface?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                RadialGradient(
                    stops: CameraStyle.sceneStops,
                    center: UnitPoint(x: 0.3, y: 0.2),
                    startRadius: 0,
                    endRadius: max(proxy.size.width, proxy.size.height)
                )
                preview?.view()
                if model.showsGrid {
                    // Decorative: hidden from VoiceOver (MSGR-11.216-IOS — it was a viewfinder-sized "Grid"
                    // element); the Grid toggle carries the name and the selected state.
                    CameraGridOverlay()
                        .accessibilityHidden(true)
                }
                if let focus = model.focus {
                    RoundedRectangle(cornerRadius: CameraStyle.focusCornerRadius)
                        .strokeBorder(CameraStyle.focusRing, lineWidth: CameraStyle.focusBorderWidth)
                        .frame(width: CameraStyle.focusSize, height: CameraStyle.focusSize)
                        .position(focus.point)
                        .accessibilityElement()
                        .accessibilityLabel(CameraPresenter.focusLabel)
                        .accessibilityIdentifier("camera-focus")
                        .accessibilityValue(focus.isLocked ? "locked" : "")
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture().onEnded { tap in
                    Task { await model.tapFocus(at: tap.location, in: proxy.size) }
                }
            )
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.5)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onEnded { value in
                        if case let .second(true, drag?) = value {
                            Task { await model.lockFocus(at: drag.location, in: proxy.size) }
                        }
                    }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in model.pinchChanged(scale: value.magnification) }
                    .onEnded { _ in model.pinchEnded() }
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-viewfinder")
    }
}

/// The rule-of-thirds overlay (`background-size: 33.34% 33.34%`, 1 px lines at 18 % white).
struct CameraGridOverlay: View {
    var body: some View {
        GeometryReader { proxy in
            Path { path in
                for third in [1.0, 2.0] {
                    let x = proxy.size.width * third / 3
                    let y = proxy.size.height * third / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: proxy.size.height))
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: proxy.size.width, y: y))
                }
            }
            .stroke(CameraStyle.gridLine, lineWidth: CameraStyle.gridLineWidth)
        }
        .allowsHitTesting(false)
    }
}

/// The camera's translucent dark chip (`.cam .chip`): the 42 % black fill over the system's thin material, which
/// stands in for the artboard's 12 pt backdrop blur. It grows 1 pt while its button is held (`CameraPressFill`).
struct CameraChip<S: InsettableShape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        content
            .cameraPressFill(CameraStyle.chipFill, in: shape)
            .background(.ultraThinMaterial, in: shape)
    }
}

/// Every camera control's press paint: the shared MSGR-27.1-IOS press fill (its 1 pt growth while held), except that
/// Reduce Motion turns the growth off on this screen (the ticket), so the fill stays at its rest size under it. A
/// control with no rest fill (the picker tile) still shows the held fill there, drawn at its own bounds.
struct CameraPressFill<S: InsettableShape>: ViewModifier {
    let fill: (any ShapeStyle)?
    let shape: S
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.msgrButtonPressed) private var buttonPressed
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .msgrPressFill(fill, in: shape, isPressed: CameraStyle.pressOverride(reduceMotion: reduceMotion))
            .background {
                if CameraStyle.showsStillHeldFill(
                    reduceMotion: reduceMotion, hasRestFill: fill != nil, pressed: isEnabled && buttonPressed
                ) {
                    shape.fill(CameraStyle.heldFill)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

extension View {
    func cameraChip(_ shape: some InsettableShape) -> some View {
        modifier(CameraChip(shape: shape))
    }

    func cameraPressFill(_ fill: (any ShapeStyle)? = nil, in shape: some InsettableShape) -> some View {
        modifier(CameraPressFill(fill: fill, shape: shape))
    }

    /// The swipe down that closes the camera sheet (`CameraStyle.isDismissSwipe`), shared by the viewfinder and review
    /// (MSGR-11.216-IOS). Applied INSIDE each screen's `msgrSensitiveScreen` host — that host is its own UIKit hosting
    /// controller, so a gesture outside it never sees the screen's touches. Simultaneous, so buttons keep working.
    func cameraDismissSwipe(_ close: @escaping @MainActor () -> Void) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: CameraStyle.minHitTarget).onEnded { drag in
                if CameraStyle.isDismissSwipe(drag.translation) {
                    close()
                }
            }
        )
    }
}
