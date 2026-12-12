import MsgrDesign
import SwiftUI

/// A section header (`h2`): 32 pt tall, 13 pt semibold, uppercase, tracked, muted.
struct PrivacySectionHeader: View {
    let section: PrivacySection

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(section.title)
            .textCase(.uppercase)
            .font(PrivacySettingsStyle.font(
                PrivacySettingsStyle.sectionHeaderFace,
                PrivacySettingsStyle.sectionHeaderSize
            ))
            .tracking(PrivacySettingsStyle.sectionHeaderTracking)
            .foregroundStyle(PrivacySettingsStyle.sectionHeaderForeground)
            .frame(maxWidth: .infinity, minHeight: PrivacySettingsStyle.sectionHeaderHeight, alignment: .leading)
            .padding(.horizontal, PrivacySettingsStyle.screenPadding)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(section.title)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(section.accessibilityIdentifier)
    }
}

/// A value row: label leading, value (and a chevron where the artboard draws one) trailing. Tappable only when the row
/// is interactive; inert rows carry no button trait.
struct PrivacyValueRow: View {
    let row: PrivacyRow
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if row.isInteractive {
            Button(action: action) { content }
                .buttonStyle(MsgrPressStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.label)
                .accessibilityValue(row.valueText)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier(row.accessibilityIdentifier)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.label)
                .accessibilityValue(row.valueText)
                .accessibilityIdentifier(row.accessibilityIdentifier)
        }
    }

    private var content: some View {
        HStack(spacing: PrivacySettingsStyle.rowGap) {
            Text(row.label)
                .font(PrivacySettingsStyle.font(PrivacySettingsStyle.labelFace, PrivacySettingsStyle.labelSize))
                .foregroundStyle(PrivacySettingsStyle.labelForeground)
            Spacer(minLength: 0)
            HStack(spacing: PrivacySettingsStyle.valueGap) {
                value
                if row.showsChevron {
                    Image(systemName: "chevron.right")
                        .resizable()
                        .scaledToFit()
                        .frame(width: PrivacySettingsStyle.chevronSize, height: PrivacySettingsStyle.chevronSize)
                        .foregroundStyle(PrivacySettingsStyle.chevronForeground)
                }
            }
        }
        .padding(.horizontal, PrivacySettingsStyle.screenPadding)
        .frame(maxWidth: .infinity, minHeight: PrivacySettingsStyle.rowHeight)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var value: some View {
        if case let .value(text, isUsername) = row.content, isUsername {
            Text(text)
                .font(PrivacySettingsStyle.font(PrivacySettingsStyle.usernameFace, PrivacySettingsStyle.usernameSize))
                .foregroundStyle(PrivacySettingsStyle.usernameForeground)
        } else {
            Text(row.valueText)
                .font(PrivacySettingsStyle.font(PrivacySettingsStyle.valueFace, PrivacySettingsStyle.valueSize))
                .foregroundStyle(PrivacySettingsStyle.valueForeground)
        }
    }
}

/// MSGR-32.15-IOS: a phone-only account row (Change number, Delete account) the gate allows. Neither has a screen
/// yet, so it is inert like the Privacy screen's other inert rows: no button trait, no chevron.
struct PrivacyAccountControlRowView: View {
    let row: SettingsRowBuilder.AccountControlRow

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(row.label)
            .font(PrivacySettingsStyle.font(PrivacySettingsStyle.labelFace, PrivacySettingsStyle.labelSize))
            .foregroundStyle(PrivacySettingsStyle.labelForeground)
            .padding(.horizontal, PrivacySettingsStyle.screenPadding)
            .frame(maxWidth: .infinity, minHeight: PrivacySettingsStyle.rowHeight, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.label)
            .accessibilityIdentifier(row.accessibilityIdentifier)
    }
}

/// A switch row: the whole row is the toggle, so its label is the switch's accessibility label and tapping anywhere
/// on the row flips it.
struct PrivacyToggleRow: View {
    let label: String
    let accessibilityIdentifier: String
    let isOn: Binding<Bool>

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(row: PrivacyRow, isOn: Binding<Bool>) {
        self.init(label: row.label, accessibilityIdentifier: row.accessibilityIdentifier, isOn: isOn)
    }

    /// A switch row outside `PrivacyRowPresenter.sections` (MSGR-20.5-IOS's In-app sounds).
    init(label: String, accessibilityIdentifier: String, isOn: Binding<Bool>) {
        self.label = label
        self.accessibilityIdentifier = accessibilityIdentifier
        self.isOn = isOn
    }

    var body: some View {
        Toggle(isOn: isOn) {
            Text(label)
                .font(PrivacySettingsStyle.font(PrivacySettingsStyle.labelFace, PrivacySettingsStyle.labelSize))
                .foregroundStyle(PrivacySettingsStyle.labelForeground)
        }
        .toggleStyle(MsgrSwitchToggleStyle())
        .padding(.horizontal, PrivacySettingsStyle.screenPadding)
        .frame(maxWidth: .infinity, minHeight: PrivacySettingsStyle.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(isOn.wrappedValue ? "1" : "0")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { isOn.wrappedValue.toggle() }
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// MSGR-20.5-IOS: the In-app sounds switch — the same 52 pt `PrivacyToggleRow` and artboard switch as every Privacy
/// switch, labelled for VoiceOver — with its footer underneath as its own static text, in the caption face.
struct InAppSoundsRowView: View {
    let row: InAppSoundsRow
    let isOn: Binding<Bool>

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PrivacyToggleRow(label: row.label, accessibilityIdentifier: row.accessibilityIdentifier, isOn: isOn)
            PrivacyRowFooter(text: row.footer, accessibilityIdentifier: row.footerAccessibilityIdentifier)
        }
    }
}

/// A Privacy row's footer: static caption-face text under its row that wraps onto as many lines as it needs and
/// keeps `footerBottomPadding` below it before the next row. The ONE footer drawing, shared by the In-app sounds
/// row (MSGR-20.5-IOS) and the Stories row (MSGR-11.166-IOS), so the two can never drift apart again.
struct PrivacyRowFooter: View {
    let text: String
    let accessibilityIdentifier: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(text)
            .font(PrivacySettingsStyle.font(PrivacySettingsStyle.footerFace, PrivacySettingsStyle.footerSize))
            .foregroundStyle(PrivacySettingsStyle.footerForeground)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PrivacySettingsStyle.screenPadding)
            .padding(.bottom, PrivacySettingsStyle.footerBottomPadding)
            .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// The artboard's switch: a 48 × 28 track with a 22 pt knob — accent-fade track and `onAccent` knob trailing when on,
/// `border` track and `muted` knob leading when off — in a 48 × 44 hit area, the label leading.
struct MsgrSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: PrivacySettingsStyle.rowGap) {
                configuration.label
                Spacer(minLength: 0)
                track(isOn: configuration.isOn)
                    .frame(width: PrivacySettingsStyle.switchTrackWidth, height: PrivacySettingsStyle.minHitTarget)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
    }

    private func track(isOn: Bool) -> some View {
        Color.clear
            .frame(width: PrivacySettingsStyle.switchTrackWidth, height: PrivacySettingsStyle.switchTrackHeight)
            .msgrPressFill(PrivacySettingsStyle.switchTrack(isOn: isOn), in: Capsule())
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(isOn ? PrivacySettingsStyle.switchOnKnob : PrivacySettingsStyle.switchOffKnob)
                    .frame(width: PrivacySettingsStyle.switchKnobSize, height: PrivacySettingsStyle.switchKnobSize)
                    .padding(PrivacySettingsStyle.switchTrackPadding)
            }
            .animation(PrivacySettingsStyle.switchAnimation, value: isOn)
    }
}
