import MsgrDesign
import MsgrStorage
import SwiftUI

/// The group's body inside the iPad inspector (MSGR-32.5-IOS, design/msgr/iPadGroupInfo.dc.html's `aside` pane),
/// over the SAME `GroupInfoModel` and `GroupInfoPresenter` as the pushed Group info screen — not a second source of
/// truth. Top to bottom: the hero (80 pt tile, name, "N members · you’re an admin"), the four-tile action row (Audio
/// and Video disabled until group calls, MSGR-10.4-XREPO, like the compact Call; Mute, which reads "Muted" once the
/// STORED flag is set; Search), the Disappearing messages / Group link card, the members header with See all, the
/// members card (Add members, then the first `membersPreviewCount` members) and Leave group
/// (`GroupInfoInspectorView+Sections`). A pending joiner sees the waiting line instead of the roster. Anything beyond
/// the artboard (Permissions, Mentions, Requests, Disband) stays reachable through See all, which pushes the existing
/// full screen. Before the group is there the body is a progress element (`group-inspector-loading`), and after a
/// failed read the failure line with a 44 pt Try again button (`group-inspector-retry`), never a blank panel
/// (MSGR-11.258-IOS).
///
/// Every value comes from `ConversationInspectorStyle`; every control is at least 44 pt and presses through
/// `MsgrPressStyle`. Identifiers are `group-inspector-*`.
struct GroupInfoInspectorView: View {
    @Bindable var model: GroupInfoModel
    let onClose: @MainActor () -> Void
    /// A disbanded group's conversation is gone: the host's own Back.
    let onDisband: @MainActor () -> Void
    let onSeeAll: @MainActor () -> Void

    @State var timer: TimerModel?
    @State var addMembers: AddMembersModel?

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(spacing: ConversationInspectorStyle.paneGap) {
                if let info = model.info {
                    content(info)
                } else if model.phase == .failed {
                    loadFailure
                } else {
                    // MSGR-11.258-IOS: not blank while the group is being read.
                    ProgressView()
                        .accessibilityLabel(GroupInfoPresenter.inspectorLoadingText)
                        .accessibilityIdentifier("group-inspector-loading")
                        .msgrTestValue("group-inspector-loading", "loading")
                }
            }
            .padding(ConversationInspectorStyle.panePadding)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("group-inspector")
        .task { await model.load() }
        .onChange(of: model.didLeave) { _, left in
            if left {
                onClose()
            }
        }
        .onChange(of: model.didDisband) { _, disbanded in
            if disbanded {
                onDisband()
            }
        }
        .sheet(isPresented: $model.isShowingInviteLink) { InviteLinkSheet(model: model) }
        .sheet(item: $model.matchList) { list in GroupMatchesSheet(model: model, list: list) }
        .confirmationDialog(GroupInfoPresenter.leave, isPresented: $model.isConfirmingLeave) {
            Button(GroupInfoPresenter.leaveConfirm, role: .destructive) { model.leave() }
                .accessibilityIdentifier("msgr-alert-leave-group")
            Button(GroupInfoPresenter.cancel, role: .cancel) {}
                .accessibilityIdentifier("msgr-alert-cancel")
        }
        .navigationDestination(isPresented: isShowing($timer)) {
            if let timer {
                TimerScreenView(model: timer) { self.timer = nil }
                #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
                #endif
                    .navigationBarBackButtonHidden(true)
            }
        }
        .navigationDestination(isPresented: isShowing($addMembers)) {
            if let addMembers {
                AddMembersView(model: addMembers) { self.addMembers = nil }
                #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
                #endif
                    .navigationBarBackButtonHidden(true)
            }
        }
        .onChange(of: addMembers == nil) { _, closed in
            // Back from Add members, the roster and count are re-read (as the pushed screen does).
            if closed {
                Task { await model.load() }
            }
        }
    }

    /// A push is up while its model is held; however it is dismissed, the model is dropped.
    private func isShowing(_ held: Binding<(some AnyObject)?>) -> Binding<Bool> {
        Binding(get: { held.wrappedValue != nil }, set: {
            if !$0 {
                held.wrappedValue = nil
            }
        })
    }

    /// The load-failure line and its Try again button, which reads the group again in place (`GroupInfoModel.load()`
    /// shows `.loading` meanwhile and the failure line again if the read fails again).
    @ViewBuilder
    private var loadFailure: some View {
        Text(GroupInfoPresenter.loadFailedText)
            .font(ConversationInspectorStyle.captionFont)
            .foregroundStyle(ConversationInspectorStyle.mutedInk)
            .accessibilityIdentifier("group-inspector-load-failed")
            .msgrTestValue("group-inspector-load-failed", GroupInfoPresenter.loadFailedText)
        Button(action: retry) {
            Text(GroupInfoPresenter.retry)
                .font(ConversationInspectorStyle.rowStrongFont)
                .foregroundStyle(ConversationInspectorStyle.retryInk)
                .frame(maxWidth: .infinity, minHeight: ConversationInspectorStyle.retryMinHeight)
                .msgrPressFill(ConversationInspectorStyle.retryFill, in: ConversationInspectorStyle.retryShape)
                .contentShape(ConversationInspectorStyle.retryShape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier("group-inspector-retry")
        .msgrTestAction("group-inspector-retry") { retry() }
        .msgrTestFrame("group-inspector-retry")
    }

    private func retry() {
        Task { await model.load() }
    }

    @ViewBuilder
    private func content(_ info: GroupInfo) -> some View {
        hero(info)
        actionRow
        if info.isPending {
            Text(GroupInfoPresenter.pendingText)
                .font(ConversationInspectorStyle.rowFont)
                .foregroundStyle(ConversationInspectorStyle.ink)
                .padding(ConversationInspectorStyle.rowPadding)
                .frame(maxWidth: .infinity, minHeight: ConversationInspectorStyle.rowHeight, alignment: .leading)
                .background(ConversationInspectorStyle.cardFill, in: ConversationInspectorStyle.cardShape)
                .accessibilityIdentifier("group-inspector-pending")
        } else {
            linkAndTimerCard(info)
            membersHeader(info)
            membersCard(info)
        }
        if let failure = model.failureText {
            note(failure, identifier: "group-inspector-action-failed")
        }
        if model.muteFailed {
            note(GroupInfoPresenter.muteFailedText, identifier: "group-inspector-mute-failed")
        }
        leaveButton
    }

    private func note(_ text: String, identifier: String) -> some View {
        Text(text)
            .font(ConversationInspectorStyle.captionFont)
            .foregroundStyle(ConversationInspectorStyle.failureInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier(identifier)
    }

    private func hero(_ info: GroupInfo) -> some View {
        VStack(spacing: ConversationInspectorStyle.heroGap) {
            GroupInfoHeroAvatar(
                picture: model.picture,
                initials: model.initials,
                tintIndex: model.tintIndex,
                name: model.name,
                size: ConversationInspectorStyle.heroAvatarSize,
                cornerRadius: ConversationInspectorStyle.heroAvatarRadius,
                initialsFont: ConversationInspectorStyle.heroInitialsFont
            )
            Text(model.name)
                .font(ConversationInspectorStyle.heroNameFont)
                .foregroundStyle(ConversationInspectorStyle.ink)
                .padding(.top, ConversationInspectorStyle.heroNameTop)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("group-inspector-name")
            Text(GroupInfoPresenter.inspectorMemberLine(count: info.memberCount, isAdmin: info.isAdmin))
                .font(ConversationInspectorStyle.captionFont)
                .foregroundStyle(ConversationInspectorStyle.mutedInk)
                .accessibilityIdentifier("group-inspector-member-line")
        }
        .frame(maxWidth: .infinity)
    }
}
