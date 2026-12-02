import SwiftUI

/// The native menu lays out its actions, including their padding and activation targets.
public struct MsgrPressMenu<Label: View, Actions: View>: View {
    @State private var touching = false
    private let paintsLabel: Bool
    private let traceID: String?
    private let actions: () -> Actions
    private let label: Label

    public init(
        paintsLabel: Bool = true,
        traceID: String? = nil,
        @ViewBuilder actions: @escaping () -> Actions,
        @ViewBuilder label: () -> Label
    ) {
        self.paintsLabel = paintsLabel
        self.traceID = traceID
        self.actions = actions
        self.label = label()
    }

    public var body: some View {
        Menu(content: actions) {
            Group {
                if paintsLabel {
                    label.msgrPressFill(
                        in: RoundedRectangle(cornerRadius: MsgrMetric.headerButtonCornerRadius), traceID: traceID
                    )
                } else {
                    label
                }
            }
            #if canImport(UIKit)
            .environment(\.msgrButtonPressed, touching)
            #endif
        }
        .menuStyle(.button)
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        #if canImport(UIKit)
            .background { MenuTriggerContact(isPressed: $touching) }
        #endif
    }
}

public extension View {
    @ViewBuilder
    func msgrPressContextMenu(isEnabled: Bool = true, @ViewBuilder actions: @escaping () -> some View) -> some View {
        if isEnabled {
            contextMenu(menuItems: actions)
        } else {
            self
        }
    }
}
