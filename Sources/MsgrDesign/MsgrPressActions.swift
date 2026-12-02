import SwiftUI

private extension EnvironmentValues {
    @Entry var msgrFinishAction: (@MainActor (@escaping @MainActor () -> Void) -> Void)?
}

/// An app-owned confirmation action. The presentation supplies dismissal.
public struct MsgrPressAction: View {
    private let title: String
    private let systemImage: String?
    private let role: ButtonRole?
    private let action: @MainActor () -> Void

    public init(
        _ title: String,
        systemImage: String? = nil,
        role: ButtonRole? = nil,
        action: @escaping @MainActor () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.action = action
    }

    public var body: some View {
        MsgrPressActionButton(role: role, action: action) {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                } else {
                    Text(title)
                }
            }
            .font(MsgrFont.scaled(MsgrFont.bodyMedium, size: MsgrMetric.bodySize))
            .foregroundStyle(role == .destructive ? MsgrColor.warn : MsgrColor.text)
            .frame(maxWidth: .infinity, minHeight: MsgrMetric.minHitTarget, alignment: .leading)
            .padding(.horizontal, MsgrMetric.screenPadding)
            .contentShape(Rectangle())
        }
    }
}

/// A confirmation button that preserves the supplied role and dismisses after activation.
public struct MsgrPressActionButton<Label: View>: View {
    @Environment(\.msgrFinishAction) private var finish
    private let role: ButtonRole?
    private let action: @MainActor () -> Void
    private let label: Label

    public init(
        role: ButtonRole? = nil,
        action: @escaping @MainActor () -> Void,
        @ViewBuilder label: () -> Label
    ) {
        self.role = role
        self.action = action
        self.label = label()
    }

    public var body: some View {
        Button(role: role) {
            if let finish {
                finish(action)
            } else {
                action()
            }
        } label: {
            label
        }
        .buttonStyle(MsgrPressStyle())
        .keyboardShortcut(role == .cancel ? .cancelAction : nil)
    }
}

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

    /// Presents confirmation actions within the current screen so their labels keep the shared press paint.
    func msgrPressDialog(
        _ title: String,
        isPresented: Binding<Bool>,
        dismissOnOutsideTap: Bool = true,
        @ViewBuilder actions: () -> some View,
        @ViewBuilder message: () -> some View
    ) -> some View {
        let actionContent = actions()
        let messageContent = message()
        return accessibilityHidden(isPresented.wrappedValue)
            .overlay {
                if isPresented.wrappedValue {
                    MsgrPressDialog(
                        title: title, isPresented: isPresented, dismissOnOutsideTap: dismissOnOutsideTap,
                        actions: actionContent, message: messageContent
                    )
                }
            }
    }

    func msgrPressDialog(
        _ title: String,
        isPresented: Binding<Bool>,
        dismissOnOutsideTap: Bool = true,
        @ViewBuilder actions: () -> some View
    ) -> some View {
        msgrPressDialog(
            title,
            isPresented: isPresented,
            dismissOnOutsideTap: dismissOnOutsideTap,
            actions: actions,
            message: { EmptyView() }
        )
    }

    func msgrPressDialog<Item>(
        _ title: String,
        isPresented: Binding<Bool>,
        presenting item: Item?,
        @ViewBuilder actions: (Item) -> some View,
        @ViewBuilder message: (Item) -> some View
    ) -> some View {
        msgrPressDialog(title, isPresented: isPresented) {
            if let item {
                actions(item)
            }
        } message: {
            if let item {
                message(item)
            }
        }
    }

    func msgrPressDialog<Item>(
        _ title: String,
        isPresented: Binding<Bool>,
        presenting item: Item?,
        @ViewBuilder actions: (Item) -> some View
    ) -> some View {
        msgrPressDialog(title, isPresented: isPresented, presenting: item, actions: actions, message: { _ in
            EmptyView()
        })
    }
}

private struct MsgrPressDialog<Actions: View, Message: View>: View {
    let title: String
    @Binding var isPresented: Bool
    let dismissOnOutsideTap: Bool
    let actions: Actions
    let message: Message

    @AccessibilityFocusState private var titleFocused: Bool

    private var maximumHeight: CGFloat? {
        #if DEBUG
            // Exercise overflow on the same dialog even when the simulator has a tall viewport.
            if ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-compact-press-dialog") {
                return 280
            }
        #endif
        return nil
    }

    var body: some View {
        ZStack {
            if dismissOnOutsideTap {
                Button { isPresented = false } label: {
                    Color.clear
                        .msgrPressFill(MsgrColor.scrim, in: Rectangle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                .ignoresSafeArea()
                .accessibilityHidden(true)
            } else {
                MsgrColor.scrim.ignoresSafeArea().onTapGesture {}.accessibilityHidden(true)
            }
            ViewThatFits(in: .vertical) {
                dialogContent
                ScrollView {
                    dialogContent
                }
            }
            .frame(maxWidth: MsgrMetric.dialogMaximumWidth, maxHeight: maximumHeight)
            .background(MsgrColor.surface, in: RoundedRectangle(cornerRadius: MsgrMetric.headerButtonCornerRadius))
            .padding(.horizontal, MsgrMetric.screenPadding)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("msgr-press-dialog")
            .accessibilityAction(.escape) { isPresented = false }
            .onAppear { titleFocused = true }
        }
    }

    private var dialogContent: some View {
        VStack(alignment: .leading, spacing: MsgrMetric.dialogSpacing) {
            if !title.isEmpty {
                Text(title)
                    .font(MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize))
                    .foregroundStyle(MsgrColor.text)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                    .padding(.horizontal, MsgrMetric.screenPadding)
            }
            message
                .font(MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.bodySize))
                .foregroundStyle(MsgrColor.muted)
                .padding(.horizontal, MsgrMetric.screenPadding)
            actions
                .environment(\.msgrFinishAction) { action in
                    action()
                    isPresented = false
                }
        }
        .padding(.vertical, MsgrMetric.screenPadding)
        .fixedSize(horizontal: false, vertical: true)
    }
}
