import MsgrDesign
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

#if DEBUG
    /// One 44 pt action of the in-app banner UI-test probe (MSGR-19.2-IOS). On iOS it is a UIKit button: a SwiftUI
    /// target drawn over the UIKit-backed chat list let the same tap also reach the row beneath it, opening a
    /// conversation the test never chose. DEBUG only; never in Release.
    struct UITestProbeAction: View {
        let label: String
        let identifier: String
        let perform: () -> Void

        var body: some View {
            #if canImport(UIKit)
                UITestProbeButton(label: label, identifier: identifier, perform: perform)
                    .frame(width: 44, height: 44)
            #else
                Button(action: perform) {
                    Color.clear.frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle()).accessibilityLabel(label).accessibilityIdentifier(identifier)
            #endif
        }
    }

    #if canImport(UIKit)
        /// A clear UIKit button: as a real view above the shell it alone receives its touch. Its press paints the
        /// shared outline (MSGR-27.1-IOS) through `MsgrNativePressPaint`, driven by the control's own touch events.
        private struct UITestProbeButton: UIViewRepresentable {
            let label: String
            let identifier: String
            let perform: () -> Void

            func makeCoordinator() -> Coordinator {
                Coordinator()
            }

            func makeUIView(context: Context) -> UIButton {
                let button = UIButton(type: .custom)
                let coordinator = context.coordinator
                coordinator.paint = MsgrNativePressPaint.attached(to: button, identifier: identifier)
                button.addTarget(coordinator, action: #selector(Coordinator.tapped), for: .touchUpInside)
                button.addTarget(
                    coordinator, action: #selector(Coordinator.pressed), for: [.touchDown, .touchDragEnter]
                )
                button.addTarget(
                    coordinator, action: #selector(Coordinator.released),
                    for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
                )
                return button
            }

            func updateUIView(_ button: UIButton, context: Context) {
                context.coordinator.perform = perform
                button.accessibilityLabel = label
                button.accessibilityIdentifier = identifier
            }

            @MainActor
            final class Coordinator: NSObject {
                var perform: () -> Void = {}
                weak var paint: MsgrNativePressPaint?

                @objc func tapped() {
                    perform()
                }

                @objc func pressed() {
                    paint?.isPressed = true
                }

                @objc func released() {
                    paint?.isPressed = false
                }
            }
        }
    #endif
#endif
