import MsgrDesign
import SwiftUI

/// The REGULAR layout's Settings destination (MSGR-32.7-IOS, design/msgr/iPadSettings.dc.html): the whole window as two
/// columns — the 380 pt list (a 56 pt top bar with the "< Chats" link, the 30 pt "Settings" title, the profile row and
/// one card per group of 44 pt rows) beside the detail column showing the selected page's EXISTING phone screen
/// (`SettingsSplitDetail`). Privacy is selected first. Selecting a row swaps only the detail; a row whose page has no
/// screen in this app is inert (`SettingsPage.opens(in:)`).
///
/// It reads and writes only the shared `ShellState` (`settingsPage`, `settingsDetailPath`), never its own copy, and
/// builds no model: every screen comes from `ShellDestinations`, the same instances the compact `SettingsView` gets.
/// Every visual value goes through `SettingsSplitStyle`; every row and button is at least 44 pt, presses through
/// `MsgrPressStyle` and carries a stable `settings-split-*` identifier.
struct SettingsSplitView: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations

    var body: some View {
        HStack(spacing: 0) {
            list
            SettingsSplitDetail(state: state, destinations: destinations)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(SettingsSplitStyle.detailBackground.ignoresSafeArea())
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsSplitStyle.paneGap) {
                    Text(SettingsSplitStyle.title)
                        .font(SettingsSplitStyle.titleFont)
                        .tracking(SettingsSplitStyle.titleTracking)
                        .foregroundStyle(SettingsSplitStyle.titleInk)
                        .padding(.horizontal, SettingsSplitStyle.titleInset)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("title-settings")
                    profileRow
                    ForEach(SettingsPage.groups, id: \.self) { group in
                        card(group)
                    }
                }
                .padding(SettingsSplitStyle.panePadding)
            }
        }
        .frame(width: SettingsSplitStyle.listWidth)
        .frame(maxHeight: .infinity)
        .background(SettingsSplitStyle.listFill.ignoresSafeArea())
        .overlay(alignment: .trailing) {
            SettingsSplitStyle.border
                .frame(width: SettingsSplitStyle.borderWidth)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-split-list")
    }

    /// The 56 pt top bar: "< Chats" returns to the three-column shell.
    private var topBar: some View {
        HStack(spacing: 0) {
            Button(action: state.leaveSettings) {
                HStack(spacing: SettingsSplitStyle.backGap) {
                    Image(systemName: SettingsSplitStyle.backSymbol)
                        .resizable()
                        .scaledToFit()
                        .frame(width: SettingsSplitStyle.backIconSize, height: SettingsSplitStyle.backIconSize)
                        .accessibilityHidden(true)
                    Text(SettingsSplitStyle.backTitle)
                        .font(SettingsSplitStyle.backFont)
                }
                .foregroundStyle(SettingsSplitStyle.backInk)
                .padding(SettingsSplitStyle.backPadding)
                .frame(height: SettingsSplitStyle.backHeight)
                .msgrPressFill(in: SettingsSplitStyle.backShape, traceID: "settings-split-back")
                .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .accessibilityLabel(SettingsSplitStyle.backTitle)
            .accessibilityIdentifier("settings-split-back")
            Spacer(minLength: 0)
        }
        .padding(SettingsSplitStyle.topBarPadding)
        .frame(height: SettingsSplitStyle.topBarHeight)
    }

    /// "You" / "Name, photo and username": selects the Profile page.
    private var profileRow: some View {
        let page = SettingsPage.profile
        let selected = state.settingsPage == page
        return Button {
            state.selectSettingsPage(page)
        } label: {
            HStack(spacing: SettingsSplitStyle.profileSpacing) {
                Text(SettingsSplitStyle.profileInitial)
                    .font(SettingsSplitStyle.profileInitialFont)
                    .foregroundStyle(SettingsSplitStyle.profileAvatarInk)
                    .frame(width: SettingsSplitStyle.profileAvatarSize, height: SettingsSplitStyle.profileAvatarSize)
                    .background(SettingsSplitStyle.profileAvatarFill, in: SettingsSplitStyle.profileAvatarShape)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: SettingsSplitStyle.profileTextSpacing) {
                    Text(SettingsSplitStyle.profileTitle)
                        .font(SettingsSplitStyle.profileTitleFont)
                        .foregroundStyle(SettingsSplitStyle.profileInk)
                    Text(SettingsSplitStyle.profileSubtitle)
                        .font(SettingsSplitStyle.profileSubtitleFont)
                        .foregroundStyle(SettingsSplitStyle.profileSubtitleInk)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: SettingsSplitStyle.profileChevronSymbol)
                    .resizable()
                    .scaledToFit()
                    .frame(height: SettingsSplitStyle.profileChevronSize)
                    .foregroundStyle(SettingsSplitStyle.profileSubtitleInk)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SettingsSplitStyle.profileRowPadding)
            .frame(maxWidth: .infinity, minHeight: SettingsSplitStyle.profileRowMinHeight)
            .msgrPressFill(
                SettingsSplitStyle.profileCardFill, in: SettingsSplitStyle.profileRowShape, traceID: page.identifier
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!page.opens(in: destinations))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(SettingsSplitStyle.profileTitle), \(SettingsSplitStyle.profileSubtitle)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(page.identifier)
    }

    private func card(_ pages: [SettingsPage]) -> some View {
        VStack(spacing: 0) {
            ForEach(pages, id: \.self) { page in
                row(page)
            }
        }
        .padding(SettingsSplitStyle.groupPadding)
        .background(SettingsSplitStyle.groupFill, in: SettingsSplitStyle.groupShape)
    }

    private func row(_ page: SettingsPage) -> some View {
        let selected = state.settingsPage == page
        let opens = page.opens(in: destinations)
        let meta = SettingsSplitPresenter.meta(
            for: page, destinations: destinations, appearance: AppearanceSettingModel.shared
        )
        let restFill: (any ShapeStyle)? = selected ? SettingsSplitStyle.selectedRowFill : nil
        return Button {
            state.selectSettingsPage(page)
        } label: {
            HStack(spacing: SettingsSplitStyle.rowSpacing) {
                Text(page.title)
                    .font(SettingsSplitStyle.rowFont(selected: selected))
                    .foregroundStyle(selected ? SettingsSplitStyle.selectedInk : SettingsSplitStyle.rowInk)
                Spacer(minLength: 0)
                if !meta.isEmpty {
                    Text(meta)
                        .font(SettingsSplitStyle.metaFont)
                        .foregroundStyle(selected ? SettingsSplitStyle.selectedMetaInk : SettingsSplitStyle.metaInk)
                }
            }
            .padding(.horizontal, SettingsSplitStyle.rowPadding)
            .frame(maxWidth: .infinity, minHeight: SettingsSplitStyle.rowHeight, alignment: .leading)
            .msgrPressFill(restFill, in: SettingsSplitStyle.rowShape, traceID: page.identifier)
            .contentShape(Rectangle())
            // The label carries the identifier itself (the TabBarIdentifiers lesson: SwiftUI can re-stamp a wrapper).
            .accessibilityIdentifier(page.identifier)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!opens)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
