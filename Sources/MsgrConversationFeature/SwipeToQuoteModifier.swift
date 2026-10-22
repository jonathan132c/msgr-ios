import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// On iOS 26 the bubble must reject a vertical pan before recognition; ignoring its translation afterward
/// still competes with the containing scroll view. Older systems retain the existing SwiftUI gesture.
struct SwipeToQuoteModifier<Legacy: Gesture>: ViewModifier {
    let isEnabled: Bool
    @Binding var offset: CGFloat
    let onQuote: () -> Void
    let legacy: Legacy

    func body(content: Content) -> some View {
        #if os(iOS)
            if #available(iOS 26, *) {
                content
                    .gesture(QuotePanGesture(isEnabled: isEnabled, offset: $offset, onQuote: onQuote))
                    .onChange(of: isEnabled) { _, enabled in
                        if !enabled, offset != 0 {
                            withAnimation(.snappy) { offset = 0 }
                        }
                    }
                    .onDisappear {
                        if offset != 0 {
                            offset = 0
                        }
                    }
            } else {
                content.simultaneousGesture(legacy, including: isEnabled ? .all : .subviews)
            }
        #else
            content.simultaneousGesture(legacy, including: isEnabled ? .all : .subviews)
        #endif
    }
}

#if os(iOS)
    /// UIKit owns the recognition slop; visual movement still starts at 16 pt and quoting still requires 44 pt.
    /// The converter supplies stable global measurements without assuming the represented recognizer has a UIView.
    @available(iOS 26, *)
    private struct QuotePanGesture: UIGestureRecognizerRepresentable {
        let isEnabled: Bool
        @Binding var offset: CGFloat
        let onQuote: () -> Void

        typealias Coordinator = QuotePanCoordinator

        func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
            Coordinator(velocity: Self.velocityReader(converter))
        }

        func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
            let pan = UIPanGestureRecognizer()
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = false
            pan.delegate = context.coordinator
            pan.isEnabled = isEnabled
            return pan
        }

        func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
            context.coordinator.velocity = Self.velocityReader(context.converter)
            pan.isEnabled = isEnabled
        }

        func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
            let translation = context.converter.translation(in: .global).map { CGSize(width: $0.x, height: $0.y) }
            switch pan.state {
            case .began:
                context.coordinator.quoted = false
                move(translation)
            case .changed:
                move(translation)
            case .ended:
                if isEnabled, pan.isEnabled, !context.coordinator.quoted, let translation {
                    if SwipeToQuote.begins(velocity: translation), SwipeToQuote.quotes(translation) {
                        context.coordinator.quoted = true
                        onQuote()
                    }
                }
                reset()
            case .cancelled, .failed:
                reset()
            default:
                break
            }
        }

        private static func velocityReader(_ converter: CoordinateSpaceConverter) -> () -> CGSize? {
            { [converter] in
                converter.velocity(in: .global).map { CGSize(width: $0.x, height: $0.y) }
            }
        }

        private func move(_ translation: CGSize?) {
            guard isEnabled, let translation, translation.width.isFinite, translation.height.isFinite else {
                reset()
                return
            }
            let distance = hypot(translation.width, translation.height)
            let next = distance >= ConversationStyle.composerGap * 2 ? SwipeToQuote.offset(for: translation) : 0
            if offset != next {
                offset = next
            }
        }

        private func reset() {
            if offset != 0 {
                withAnimation(.snappy) { offset = 0 }
            }
        }
    }

    /// XCTest realizes every Objective-C class on older systems, so stored types must be available there.
    @MainActor
    private final class QuotePanCoordinator: NSObject, UIGestureRecognizerDelegate {
        var velocity: () -> CGSize?
        var quoted = false

        init(velocity: @escaping () -> CGSize?) {
            self.velocity = velocity
        }

        func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
            SwipeToQuote.begins(velocity: velocity())
        }

        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer
        }
    }
#endif
