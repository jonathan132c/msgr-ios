import MsgrCore
import MsgrDesign
import SwiftUI

/// The selected people as removable chips ("Remove Mara"): a 36 pt capsule inside a 44 pt button, scrolling sideways.
struct AddMembersChips: View {
    let model: AddMembersModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AddMembersStyle.chipGap) {
                ForEach(model.selectedPeople) { person in
                    Button { model.toggle(person.id) } label: { chip(person) }
                        .buttonStyle(MsgrPressStyle(paintsLabel: false))
                        .frame(minHeight: AddMembersStyle.minHitTarget)
                        .contentShape(Rectangle())
                        .accessibilityLabel(AddMembersPresenter.chipLabel(
                            name: person.name,
                            allowsScreenshots: person.allowsScreenshots
                        ))
                        .accessibilityIdentifier("add-members-chip-\(person.id)")
                }
            }
            .padding(.horizontal, AddMembersStyle.screenPadding)
        }
        .padding(.top, AddMembersStyle.chipRowTopPadding)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AddMembersPresenter.selectedLabel)
        .accessibilityIdentifier("add-members-chips")
    }

    private func chip(_ person: AddMemberCandidate) -> some View {
        let tint = AddMembersStyle.tint(id: person.id)
        return HStack(spacing: AddMembersStyle.chipGap) {
            Text(AvatarMonogram.initials(for: person.name))
                .font(AddMembersStyle.chipAvatarFont)
                .foregroundStyle(tint.foreground)
                .frame(width: AddMembersStyle.chipAvatarSize, height: AddMembersStyle.chipAvatarSize)
                .background(
                    tint.background,
                    in: RoundedRectangle(cornerRadius: AddMembersStyle.chipAvatarCornerRadius, style: .continuous)
                )
                .msgrScreenshotWarning(
                    person.allowsScreenshots,
                    avatarSize: AddMembersStyle.chipAvatarSize,
                    identifierPrefix: "add-members-chip-\(person.id)"
                )
            Text(AddMembersPresenter.firstName(person.name))
                .font(AddMembersStyle.chipFont)
                .foregroundStyle(AddMembersStyle.text)
            Image(systemName: "xmark")
                .resizable()
                .scaledToFit()
                .frame(width: AddMembersStyle.chipCloseSize, height: AddMembersStyle.chipCloseSize)
                .foregroundStyle(AddMembersStyle.muted)
        }
        .padding(.leading, AddMembersStyle.chipLeadingPadding)
        .padding(.trailing, AddMembersStyle.chipTrailingPadding)
        .frame(height: AddMembersStyle.chipHeight)
        .msgrPressFill(AddMembersStyle.chipFill, in: Capsule())
        .contentShape(Capsule())
    }
}

/// Recent chats / Contacts: two tabs in one rounded control, the selected one raised.
struct AddMembersTabs: View {
    @Bindable var model: AddMembersModel

    var body: some View {
        HStack(spacing: AddMembersStyle.tabGap) {
            tab(.recent, title: AddMembersPresenter.recentTab, identifier: "add-members-tab-recent")
            tab(.contacts, title: AddMembersPresenter.contactsTab, identifier: "add-members-tab-contacts")
        }
        .padding(AddMembersStyle.tabsPadding)
        .background(
            AddMembersStyle.tabsFill,
            in: RoundedRectangle(cornerRadius: AddMembersStyle.tabsCornerRadius, style: .continuous)
        )
        .padding(.top, AddMembersStyle.tabsTopMargin)
        .padding(.bottom, AddMembersStyle.tabsBottomMargin)
        .padding(.horizontal, AddMembersStyle.screenPadding)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AddMembersPresenter.tabsLabel)
    }

    private func tab(_ value: AddMembersModel.Tab, title: String, identifier: String) -> some View {
        let selected = model.tab == value
        let shape = RoundedRectangle(cornerRadius: AddMembersStyle.tabCornerRadius, style: .continuous)
        return Button { model.tab = value } label: {
            Text(title)
                .font(AddMembersStyle.strongFont)
                .foregroundStyle(selected ? AddMembersStyle.tabSelectedText : AddMembersStyle.tabText)
                .frame(maxWidth: .infinity, minHeight: AddMembersStyle.tabHeight)
                .msgrPressFill(selected ? AddMembersStyle.tabSelectedFill : nil, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier(identifier)
    }
}

/// VoiceOver announces the verification mark before the name and detail. A member is checked, disabled and dimmed.
struct AddMembersRowView: View {
    let row: AddMembersRow
    let action: () -> Void

    var body: some View {
        let tint = AddMembersStyle.tint(id: row.id)
        let selection = row.isChecked ? AddMembersPresenter.selected : AddMembersPresenter.notSelected
        let mark = row.isVerified ? "Safety number verified" : "No verification mark"
        let detail = AddMembersPresenter.rowLabel(name: row.name, line: row.line)
        Button(action: action) {
            HStack(spacing: AddMembersStyle.rowGap) {
                Text(row.initials)
                    .font(AddMembersStyle.strongFont)
                    .foregroundStyle(tint.foreground)
                    .frame(width: AddMembersStyle.avatarSize, height: AddMembersStyle.avatarSize)
                    .background(
                        tint.background,
                        in: RoundedRectangle(cornerRadius: AddMembersStyle.avatarCornerRadius, style: .continuous)
                    )
                    .msgrVerifiedAvatar(row.isVerified)
                    // MSGR-33.7-IOS: the row is one VoiceOver element, so its label reads the dot (below).
                    .msgrScreenshotWarning(
                        row.allowsScreenshots,
                        avatarSize: AddMembersStyle.avatarSize,
                        identifierPrefix: "add-members-row-\(row.id)"
                    )
                VStack(alignment: .leading, spacing: AddMembersStyle.rowLineGap) {
                    Text(row.name)
                        .font(AddMembersStyle.strongFont)
                        .foregroundStyle(AddMembersStyle.text)
                    Text(row.line)
                        .font(AddMembersStyle.captionFont)
                        .foregroundStyle(AddMembersStyle.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                checkbox
            }
            .padding(.horizontal, AddMembersStyle.screenPadding)
            .frame(maxWidth: .infinity, minHeight: AddMembersStyle.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(traceID: "add-members-row-\(row.id)"))
        .disabled(row.isMember)
        .opacity(row.isMember ? AddMembersStyle.memberOpacity : 1)
        // The Button itself stays the accessibility element (its label replaced below), so `.disabled` reaches
        // VoiceOver and XCUITest as not-enabled; wrapping it in `.accessibilityElement(children: .ignore)` dropped it.
        .accessibilityLabel(
            "\(mark). Contact name, \(detail)"
                + (row.allowsScreenshots ? ", \(MsgrScreenshotWarningDot.label)" : "")
        )
        .accessibilityValue(row.isVerified ? "Marked by you, \(selection)" : selection)
        .accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier("add-members-row-\(row.id)")
    }

    private var checkbox: some View {
        let shape = RoundedRectangle(cornerRadius: AddMembersStyle.checkboxCornerRadius, style: .continuous)
        return ZStack {
            shape.fill(
                row.isChecked ? AnyShapeStyle(AddMembersStyle.checkedFill) : AnyShapeStyle(AddMembersStyle.tabFill)
            )
            if !row.isChecked {
                // A checked box is the fade edge to edge (DesignSystem.dc.html's checkbox has no border).
                shape.strokeBorder(AddMembersStyle.uncheckedRing, lineWidth: AddMembersStyle.checkboxBorder)
            }
            if row.isChecked {
                Image(systemName: "checkmark")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.bold)
                    .frame(width: AddMembersStyle.checkSize, height: AddMembersStyle.checkSize)
                    .foregroundStyle(AddMembersStyle.checkMark)
            }
        }
        .frame(width: AddMembersStyle.checkboxSize, height: AddMembersStyle.checkboxSize)
    }
}

/// The Contacts tab without matches to show: Find contacts, with Continue (the in-context prompt, only while not
/// determined), Try again (a failed lookup), nothing while the lookup runs or once the daily lookup budget is spent,
/// or Open Settings (denied, or limited with no matches). Never shows a number.
struct AddMembersFindContacts: View {
    let model: AddMembersModel

    var body: some View {
        VStack(alignment: .leading, spacing: AddMembersStyle.footerGap) {
            Text(AddMembersPresenter.findContacts)
                .font(AddMembersStyle.strongFont)
                .foregroundStyle(AddMembersStyle.text)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("add-members-find-contacts")
            Text(AddMembersPresenter.findContactsText(model.contacts) ?? "")
                .font(AddMembersStyle.bodyFont)
                .foregroundStyle(AddMembersStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("add-members-find-contacts-text")
            switch model.contacts {
            case .notDetermined:
                AddMembersButton(
                    title: AddMembersPresenter.findContactsContinue,
                    kind: .primary,
                    identifier: "add-members-contacts-continue"
                ) { Task { await model.continueWithContacts() } }
            case .unavailable:
                AddMembersButton(
                    title: AddMembersPresenter.tryAgain,
                    kind: .primary,
                    identifier: "add-members-contacts-retry"
                ) { Task { await model.continueWithContacts() } }
            case .searching, .matched, .rateLimited:
                EmptyView()
            case .denied, .limitedNoMatches:
                AddMembersButton(
                    title: AddMembersPresenter.openSettings,
                    kind: .secondary,
                    identifier: "add-members-contacts-settings"
                ) { model.openSettings() }
            }
        }
        .padding(.top, AddMembersStyle.footnoteTopMargin)
        .padding(.horizontal, AddMembersStyle.screenPadding)
    }
}

/// One of the screen's full-width buttons: primary (lime), secondary (raised surface) or disabled (muted on surface).
struct AddMembersButton: View {
    enum Kind {
        case primary
        case secondary
        case disabled
        /// No fill (Add more people: `background: none`).
        case quiet
    }

    let title: String
    let kind: Kind
    var height: CGFloat = AddMembersStyle.buttonHeight
    let identifier: String
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AddMembersStyle.buttonCornerRadius, style: .continuous)
        Button(action: action) {
            Text(title)
                .font(kind == .primary ? AddMembersStyle.buttonFont : AddMembersStyle.strongFont)
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity, minHeight: max(height, AddMembersStyle.minHitTarget))
                .msgrPressFill(fill, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier(identifier)
    }

    private var foreground: Color {
        switch kind {
        case .primary: AddMembersStyle.primaryText
        case .secondary, .quiet: AddMembersStyle.text
        case .disabled: AddMembersStyle.muted
        }
    }

    private var fill: AnyShapeStyle? {
        switch kind {
        case .primary: AnyShapeStyle(AddMembersStyle.primaryFill)
        case .secondary: AnyShapeStyle(AddMembersStyle.secondaryFill)
        case .disabled: AnyShapeStyle(AddMembersStyle.secondaryFill.fill(isEnabled: false))
        case .quiet: nil
        }
    }
}
