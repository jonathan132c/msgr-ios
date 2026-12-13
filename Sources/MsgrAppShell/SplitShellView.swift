import MsgrChatsFeature
import MsgrDesign
import SwiftUI

/// The REGULAR layout of `AdaptiveShellView` (MSGR-32.1-IOS, design/msgr/iPadMain.dc.html, the "Chats split view"
/// artboard): three columns — the 248 pt sidebar listing the profile row, the same destinations the compact tab bar
/// shows (`ShellDestinations.visibleTabs`) and, with a chat list, the Folders section (MSGR-32.12-IOS); the 340 pt
/// content column; and the detail column. On Chats the content column is the chat list column and the detail column is
/// the open conversation (`SplitShellView+Chats`, MSGR-32.12-IOS); every other destination shows its existing screen in
/// the content column beside an empty placeholder (Settings takes the whole window, below). The Hide sidebar /
/// Show sidebar button (44 pt) collapses the sidebar to the two-column layout and back.
///
/// MSGR-32.11-IOS: the detail column is laid out only where it gets at least `SidebarStyle.detailMinWidth` beside the
/// sidebar and the 340 pt content column (`SidebarStyle.columns`). Narrower — the unfolded iPhone Duo's 669 pt with the
/// sidebar shown would leave it 81 pt, and an open conversation overflowed the window — the content column takes the
/// whole width beside the sidebar and shows the conversation in its own stack. The iPad Pro 11-inch keeps three columns
/// in both orientations (834 pt portrait leaves the detail column 246 pt).
///
/// Settings (MSGR-32.7-IOS, design/msgr/iPadSettings.dc.html) is the exception: that artboard has no sidebar, so while
/// Settings is selected `SettingsSplitView` takes the whole window — a 380 pt list beside the selected page's screen —
/// and its "< Chats" link returns to the three columns.
///
/// The columns are laid out directly, not by a NavigationSplitView: UIKit holds a split view's primary column at
/// 320 pt whatever `navigationSplitViewColumnWidth` asks (AdaptiveShellTests measured it), and on iPadOS 26 it floats
/// its columns as glass cards that clipped the sidebar and hid the content column (IPadShellUITests' failure
/// screenshot) — neither is the artboard's flat, 1 pt-bordered columns.
///
/// It reads and writes only the shared `ShellState`, so flipping to compact and back keeps the destination, the open
/// conversation and its draft. Every visual value goes through `SidebarStyle`; every row and button is at least 44 pt,
/// presses through `MsgrPressStyle` and carries a stable `sidebar-*` identifier. The New folder row and the New message
/// button present their sheets from here (`ShellState.chatsSheet`).
struct SplitShellView: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The split view's own size class, handed to the sheet (whose content iPadOS makes compact; MSGR-32.6-IOS).
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Whether a hardware keyboard is attached (MSGR-32.3-IOS): the injected monitor, else the live one — built once,
    /// on first appearance, never in `init` (SwiftUI re-runs `init` on every parent render and keeps only the first
    /// `@State` value, so an eager `.live()` would probe and subscribe for nothing each time).
    @State private var keyboard: HardwareKeyboardMonitor?

    init(state: ShellState, destinations: ShellDestinations) {
        self.state = state
        self.destinations = destinations
        _keyboard = State(initialValue: destinations.hardwareKeyboard)
    }

    var body: some View {
        Group {
            if state.selection == .settings {
                // MSGR-32.7-IOS: Settings replaces all three columns (iPadSettings.dc.html has no sidebar).
                SettingsSplitView(state: state, destinations: destinations)
            } else {
                GeometryReader { proxy in
                    columns(
                        SidebarStyle.columns(
                            width: proxy.size.width, sidebarVisible: state.isSidebarVisible,
                            chatInfoOpen: state.isChatInfoOpen
                        ),
                        inspectorFits: SidebarStyle.inspectorFits(width: proxy.size.width)
                    )
                }
            }
        }
        .animation(reduceMotion ? nil : .default, value: state.isSidebarVisible)
        .onAppear {
            if keyboard == nil {
                keyboard = .live()
            }
        }
        #if DEBUG
        .onAppear { AdaptiveShellProbe.record(.regular, state: state) }
        #endif
    }

    /// The sidebar, the content column at `layout.contentWidth`, then the detail column only while it fits.
    /// Collapsed, the content column's own stack shows the open conversation (`SplitChatsColumns`), as compact does.
    private func columns(_ layout: SidebarStyle.Columns, inspectorFits: Bool) -> some View {
        HStack(spacing: 0) {
            if layout.showsSidebar(requested: state.isSidebarVisible) {
                ShellSidebar(state: state, destinations: destinations)
                    .frame(width: SidebarStyle.width)
                    .transition(.move(edge: .leading))
            }
            if state.selection == .chats {
                // MSGR-32.12-IOS's chat list and conversation columns, laid out by the same MSGR-32.11-IOS rule.
                SplitChatsColumns(
                    state: state, destinations: destinations, layout: layout, inspectorFits: inspectorFits
                )
            } else {
                destinations.screen(state.selection, state: state)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        SidebarToggleBar(state: state)
                    }
                    .frame(width: layout.contentWidth)
                #if DEBUG
                    .adaptiveFrameProbe(.contentColumn)
                #endif
                    .overlay(alignment: .trailing) {
                        if layout.showsDetail {
                            ColumnBorder()
                        }
                    }
                if layout.showsDetail {
                    SidebarStyle.columnBackground
                        .ignoresSafeArea()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("split-detail-placeholder")
                    #if DEBUG
                        .adaptiveFrameProbe(.detailColumn)
                    #endif
                }
            }
        }
        // MSGR-32.3-IOS: the columns only — Settings' full-window layout and compact never see the signal.
        .environment(\.msgrHardwareKeyboardAttached, keyboard?.isAttached ?? false)
        .sheet(item: $state.chatsSheet) { sheet in
            ChatListSheetView(
                sheet: sheet, model: destinations.chatList, presentingSizeClass: horizontalSizeClass
            ) { conversationID in
                state.chatsSheet = nil
                state.selectConversation(conversationID)
            }
        }
    }
}

/// The sidebar column: the profile row, a gap, one row per visible destination (the artboard's `aside`), then the
/// Folders section and the bottom-pinned linked-device footer.
struct ShellSidebar: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations

    var body: some View {
        VStack(alignment: .leading, spacing: SidebarStyle.rowGap) {
            profileRow
            Spacer()
                .frame(height: SidebarStyle.profileGap)
            ForEach(destinations.visibleTabs) { tab in
                destinationRow(tab)
            }
            // MSGR-32.12-IOS: scrolls on its own, so the footer below stays pinned however many folders there are.
            if let chatList = destinations.chatList {
                ScrollView {
                    SidebarFoldersSection(state: state, chatList: chatList)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
            }
            Spacer(minLength: 0)
            if SidebarStyle.showsLinkedFooter(for: destinations.accountMode ?? AccountMode.current) {
                linkedFooter
            }
        }
        .padding(SidebarStyle.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SidebarStyle.fill.ignoresSafeArea())
        .overlay(alignment: .trailing) { ColumnBorder() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar")
        .msgrTestFrame("sidebar")
        #if DEBUG
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .global)
            } action: { frame in
                AdaptiveShellProbe.recordSidebar(frame)
            }
        #endif
    }

    /// "You" / "Profile and username": opens the Profile screen on the Settings destination.
    private var profileRow: some View {
        Button(action: openProfile) {
            HStack(spacing: SidebarStyle.profileSpacing) {
                Text(SidebarStyle.profileInitial)
                    .font(SidebarStyle.profileTitleFont)
                    .foregroundStyle(SidebarStyle.profileAvatarInk)
                    .frame(width: SidebarStyle.profileAvatarSize, height: SidebarStyle.profileAvatarSize)
                    .background(SidebarStyle.profileAvatarFill, in: SidebarStyle.profileAvatarShape)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: SidebarStyle.profileTextSpacing) {
                    Text(SidebarStyle.profileTitle)
                        .font(SidebarStyle.profileTitleFont)
                        .foregroundStyle(SidebarStyle.rowInk)
                    Text(SidebarStyle.profileSubtitle)
                        .font(SidebarStyle.profileSubtitleFont)
                        .foregroundStyle(SidebarStyle.profileSubtitleInk)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SidebarStyle.profileRowPadding)
            .frame(minHeight: SidebarStyle.profileRowHeight)
            .msgrPressFill(in: SidebarStyle.profileRowShape, traceID: "sidebar-profile")
            .contentShape(Rectangle())
            #if DEBUG
                .onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .global)
                } action: { frame in
                    AdaptiveShellProbe.recordRow("sidebar-profile", frame: frame)
                }
            #endif
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(SidebarStyle.profileTitle), \(SidebarStyle.profileSubtitle)")
        .accessibilityIdentifier("sidebar-profile")
    }

    private func destinationRow(_ tab: MsgrTab) -> some View {
        let selected = state.selection == tab
        let restFill: (any ShapeStyle)? = selected ? SidebarStyle.selectedRowFill : nil
        return Button {
            state.selection = tab
        } label: {
            Label {
                Text(tab.title)
                    .font(SidebarStyle.rowFont(selected: selected))
            } icon: {
                Image(systemName: tab.systemImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: SidebarStyle.rowIconSize, height: SidebarStyle.rowIconSize)
                    .accessibilityHidden(true)
            }
            .labelStyle(SidebarRowLabelStyle())
            .foregroundStyle(SidebarStyle.rowInk)
            .padding(.horizontal, SidebarStyle.rowPadding)
            .frame(maxWidth: .infinity, minHeight: SidebarStyle.rowHeight, alignment: .leading)
            .msgrPressFill(restFill, in: SidebarStyle.rowShape, traceID: tab.sidebarIdentifier)
            .contentShape(Rectangle())
            // The Label carries the identifier itself (the TabBarIdentifiers lesson: SwiftUI can re-stamp a wrapper).
            .accessibilityIdentifier(tab.sidebarIdentifier)
            .msgrTestFrame(tab.sidebarIdentifier)
            #if DEBUG
                .onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .global)
                } action: { frame in
                    AdaptiveShellProbe.recordRow(tab.sidebarIdentifier, frame: frame)
                }
            #endif
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// MSGR-32.2-IOS: the bottom-pinned line of a linked iPad (iPadMain.dc.html's sidebar footer).
    private var linkedFooter: some View {
        HStack(alignment: .top, spacing: SidebarStyle.footerSpacing) {
            Image(systemName: SidebarStyle.footerSymbol)
                .resizable()
                .scaledToFit()
                .frame(width: SidebarStyle.footerIconSize, height: SidebarStyle.footerIconSize)
                .accessibilityHidden(true)
            Text(SidebarStyle.linkedFooter)
                .font(SidebarStyle.footerFont)
                .lineSpacing(SidebarStyle.footerLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(SidebarStyle.footerInk)
        .padding(.horizontal, SidebarStyle.footerPadding)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sidebar-linked-footer")
        .msgrTestFrame("sidebar-linked-footer")
    }

    private func openProfile() {
        guard destinations.makeProfile != nil else { return }
        state.openProfile()
    }
}

/// A column's 1 pt `raised` trailing border (the artboard's `border-right: 1px solid var(--raised)`).
struct ColumnBorder: View {
    var body: some View {
        SidebarStyle.border
            .frame(width: SidebarStyle.borderWidth)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// The destination row's icon 12 pt before its title (the artboard's `gap: 12px`).
private struct SidebarRowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: SidebarStyle.rowSpacing) {
            configuration.icon
            configuration.title
            Spacer(minLength: 0)
        }
    }
}

/// The Hide sidebar / Show sidebar button (44 pt, `sidebar-toggle`): the first control of the artboard's chat list
/// header row. The chat list column holds it in its header's leading slot (MSGR-32.12-IOS); every other destination
/// shows it in `SidebarToggleBar`.
struct SidebarToggleButton: View {
    let state: ShellState
    /// MSGR-32.5-IOS: the info inspector has closed the sidebar; the button then closes it and shows the sidebar.
    var inspectorShown = false

    var body: some View {
        Button { state.toggleSidebar(inspectorShown: inspectorShown) } label: {
            Image(systemName: SidebarStyle.toggleSymbol)
                .resizable()
                .scaledToFit()
                .frame(width: SidebarStyle.toggleIconSize, height: SidebarStyle.toggleIconSize)
                .foregroundStyle(SidebarStyle.toggleInk)
                .frame(width: SidebarStyle.toggleSize, height: SidebarStyle.toggleSize)
                .msgrPressFill(in: SidebarStyle.toggleShape, traceID: "sidebar-toggle")
                .contentShape(Rectangle())
            #if DEBUG
                .adaptiveFrameProbe(.toggle)
            #endif
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(state.sidebarToggleLabel(inspectorShown: inspectorShown))
        .accessibilityIdentifier("sidebar-toggle")
    }
}

/// The content column's top bar holding the toggle button, for the destinations other than Chats (whose header holds
/// it). It stays while the sidebar is hidden, so the sidebar can always be shown again.
private struct SidebarToggleBar: View {
    let state: ShellState

    var body: some View {
        HStack(spacing: 0) {
            SidebarToggleButton(state: state)
            Spacer(minLength: 0)
        }
        .padding(.leading, SidebarStyle.toggleBarLeading)
        .background(SidebarStyle.columnBackground.ignoresSafeArea(edges: .top))
    }
}

extension MsgrTab {
    /// The sidebar row's stable UI-test identifier (MSGR-32.1-IOS).
    var sidebarIdentifier: String {
        "sidebar-\(rawValue)"
    }
}
