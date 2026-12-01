#if DEBUG
    import SwiftUI

    struct DeviceSwipeProbe: ViewModifier {
        let rowID: Int
        let isDragging: Bool
        let actionWidth: CGFloat
        @State private var partialOffset: CGFloat = 0

        func body(content: Content) -> some View {
            if ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-device-swipe") {
                content.onGeometryChange(for: CGFloat.self) { proxy in
                    abs(proxy.frame(in: .named(rowID)).minX)
                } action: { offset in
                    if isDragging, offset > 0, offset < actionWidth {
                        partialOffset = offset
                    }
                }
                .accessibilityValue(String(Double(partialOffset)))
            } else {
                content
            }
        }
    }
#endif
