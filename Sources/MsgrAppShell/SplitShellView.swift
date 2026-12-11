import MsgrDesign
import SwiftUI

/// The REGULAR layout of `AdaptiveShellView` (MSGR-32.1-IOS, design/msgr/iPadMain.dc.html, the "Chats split view"
/// artboard): three columns — the 248 pt sidebar listing the profile row and the same destinations the compact tab bar
/// shows (`ShellDestinations.visibleTabs`), the 340 pt content column showing the selected destination's existing
/// screen (each keeps its own NavigationStack), and the detail column, which hosts the selected conversation.
/// The Hide sidebar / Show sidebar button (44 pt) collapses it to the two-column
/// layout and back.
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
/// presses through `MsgrPressStyle` and carries a stable `sidebar-*` identifier.
struct SplitShellView: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if state.selection == .settings {
                // MSGR-32.7-IOS: Settings replaces all three columns (iPadSettings.dc.html has no sidebar).
                SettingsSplitView(state: state, destinations: destinations)
            } else {
                GeometryReader { proxy in
                    columns(SidebarStyle.columns(width: proxy.size.width, sidebarVisible: state.isSidebarVisible))
                }
            }
        }
        .animation(reduceMotion ? nil : .default, value: state.isSidebarVisible)
        #if DEBUG
            .onAppear { AdaptiveShellProbe.record(.regular, state: state) }
        #endif
    }

    /// The sidebar, the content column at `layout.contentWidth`, then the detail column only while it fits.
    /// Collapsed, the content column's own stack shows the open conversation (`showsConversationInDetail: false`), as
    /// compact does.
    private func columns(_ layout: SidebarStyle.Columns) -> some View {
        HStack(spacing: 0) {
            if state.isSidebarVisible {
                ShellSidebar(state: state, destinations: destinations)
                    .frame(width: SidebarStyle.width)
                    .transition(.move(edge: .leading))
            }
            destinations.screen(state.selection, state: state, showsConversationInDetail: layout.showsDetail)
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
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                #if DEBUG
                    .adaptiveFrameProbe(.detailColumn)
                #endif
                    .background(SidebarStyle.columnBackground.ignoresSafeArea())
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if state.selection == .chats {
            if case let .conversation(id) = state.chatPath.last, let makeConversation = destinations.makeConversation {
                NavigationStack {
                    ConversationScreen(
                        conversationID: id,
                        makeModel: makeConversation,
                        onBack: {
                            if state.chatPath.last == .conversation(id) {
                                state.chatPath.removeLast()
                            }
                        },
                        onVisibility: state.conversationVisibility
                    )
                }
                .id(id)
            } else {
                Text(SidebarStyle.detailPlaceholder)
                    .foregroundStyle(MsgrColor.muted)
                    .accessibilityIdentifier("split-detail-placeholder")
                #if DEBUG
                    .adaptiveFrameProbe(.detailPlaceholder)
                #endif
            }
        }
    }
}

/// The sidebar column: the profile row, a gap, then one row per visible destination (the artboard's `aside`).
private struct ShellSidebar: View {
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
            Spacer(minLength: 0)
            if SidebarStyle.showsLinkedFooter(for: AccountMode.current) {
                linkedFooter
            }
        }
        .padding(SidebarStyle.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SidebarStyle.fill.ignoresSafeArea())
        .overlay(alignment: .trailing) { ColumnBorder() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar")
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
    }

    private func openProfile() {
        guard destinations.makeProfile != nil else { return }
        state.openProfile()
    }
}

/// A column's 1 pt `raised` trailing border (the artboard's `border-right: 1px solid var(--raised)`).
private struct ColumnBorder: View {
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

/// The content column's top bar holding the Hide sidebar / Show sidebar button (the artboard's chat-list header row,
/// whose first control it is). It stays while the sidebar is hidden, so the sidebar can always be shown again.
private struct SidebarToggleBar: View {
    let state: ShellState

    var body: some View {
        HStack(spacing: 0) {
            Button(action: state.toggleSidebar) {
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
            .accessibilityLabel(state.sidebarToggleLabel)
            .accessibilityIdentifier("sidebar-toggle")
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
