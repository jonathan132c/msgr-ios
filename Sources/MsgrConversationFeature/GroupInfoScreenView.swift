import MsgrCore
import MsgrDesign
import MsgrStorage
import SwiftUI

/// The Group info screen (MSGR-6.3-IOS), laid out as design/msgr/Group.dc.html top to bottom: Back to chats and Edit
/// (only while `canEditInfo`), the 72 pt avatar (the group photo, MSGR-6.16-IOS, else the initials) with the name and
/// member line, the action row (Call — disabled
/// until group calls, MSGR-10.4-XREPO —, Mentions, Search, Poll — disabled, future), the Permissions card (four rows,
/// "Admins only" / "All members", a picker for admins), the Invite link and Disappearing messages card, the admins'
/// Requests (Approve / Reject), the Members list (You first, role lines, Admin badges) and the destructive Leave group.
/// A pending joiner sees "Waiting for an admin to approve" instead of the roster. Every value comes from
/// `GroupInfoStyle` and `GroupInfoPresenter`; every control is at least 44 pt. Registered as the sensitive
/// `.conversation` screen: the roster and the group's name are conversation content.
public struct GroupInfoScreenView: View {
    @Bindable private var model: GroupInfoModel
    private let onBack: @MainActor () -> Void
    /// MSGR-33.4-IOS: called once the group is disbanded and wiped. ConversationView passes its own Back, so the
    /// wiped group's conversation is popped together with this screen, back to the chat list.
    private let onDisband: @MainActor () -> Void
    @State private var timer: TimerModel?
    @State private var addMembers: AddMembersModel?
    @State private var permissionPicker: GroupPermissionRow?

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        model: GroupInfoModel,
        onBack: @escaping @MainActor () -> Void,
        onDisband: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.onBack = onBack
        self.onDisband = onDisband
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: GroupInfoStyle.screenGap) {
                    if let info = model.info {
                        content(info)
                    } else if model.phase == .failed {
                        Text(GroupInfoPresenter.loadFailedText)
                            .font(GroupInfoStyle.bodyFont)
                            .foregroundStyle(GroupInfoStyle.memberLine)
                            .padding(.horizontal, GroupInfoStyle.screenPadding)
                            .accessibilityIdentifier("group-load-failed")
                    }
                }
                .padding(.bottom, GroupInfoStyle.leaveBottomPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(GroupInfoStyle.screenBackground.ignoresSafeArea())
        .msgrSensitiveScreen(.conversation)
        .task { await model.load() }
        .task { await model.observe() }
        .onChange(of: model.didLeave) { _, left in
            if left {
                onBack()
            }
        }
        .onChange(of: model.didDisband) { _, disbanded in
            // MSGR-33.4-IOS: the group is wiped; the host pops its conversation too, back to the chat list.
            if disbanded {
                onDisband()
            }
        }
        .alert(model.disbandTitle, isPresented: $model.isConfirmingDisband) {
            Button(GroupInfoPresenter.cancel, role: .cancel) { model.cancelDisband() }
                .accessibilityIdentifier("msgr-alert-cancel")
            Button(GroupInfoPresenter.disbandConfirm, role: .destructive) { model.disband() }
                .accessibilityIdentifier("msgr-alert-disband-group")
        } message: {
            Text(GroupInfoPresenter.disbandMessage)
        }
        .sheet(isPresented: $model.isEditing) { GroupEditSheet(model: model) }
        .sheet(isPresented: $model.isShowingInviteLink) { InviteLinkSheet(model: model) }
        .sheet(item: $model.matchList) { list in GroupMatchesSheet(model: model, list: list) }
        .confirmationDialog(
            permissionPicker?.title ?? "",
            isPresented: isPickingPermission,
            titleVisibility: .visible
        ) {
            ForEach(GroupAccess.allCases, id: \.self) { access in
                Button(GroupInfoPresenter.value(access)) {
                    if let row = permissionPicker {
                        model.setPermission(row.kind, to: access)
                    }
                }
                .accessibilityIdentifier("msgr-alert-group-permission-\(access.rawValue)")
            }
            Button(GroupInfoPresenter.cancel, role: .cancel) {}
                .accessibilityIdentifier("msgr-alert-cancel")
        }
        .confirmationDialog(GroupInfoPresenter.leave, isPresented: $model.isConfirmingLeave) {
            Button(GroupInfoPresenter.leaveConfirm, role: .destructive) { model.leave() }
                .accessibilityIdentifier("msgr-alert-leave-group")
            Button(GroupInfoPresenter.cancel, role: .cancel) {}
                .accessibilityIdentifier("msgr-alert-cancel")
        }
        .navigationDestination(isPresented: isShowingTimer) {
            if let timer {
                TimerScreenView(model: timer) { self.timer = nil }
                #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
                #endif
                    .navigationBarBackButtonHidden(true)
            }
        }
        .navigationDestination(isPresented: isShowingAddMembers) {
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
            // MSGR-6.5-IOS: back from Add members, the roster and count are re-read.
            if closed {
                Task { await model.load() }
            }
        }
    }

    private var isShowingAddMembers: Binding<Bool> {
        Binding(get: { addMembers != nil }, set: {
            if !$0 {
                addMembers = nil
            }
        })
    }

    private var isPickingPermission: Binding<Bool> {
        Binding(get: { permissionPicker != nil }, set: {
            if !$0 {
                permissionPicker = nil
            }
        })
    }

    private var isShowingTimer: Binding<Bool> {
        Binding(get: { timer != nil }, set: {
            if !$0 {
                timer = nil
            }
        })
    }

    @ViewBuilder
    private func content(_ info: GroupInfo) -> some View {
        hero
        actionRow
        if info.isPending {
            Text(GroupInfoPresenter.pendingText)
                .font(GroupInfoStyle.bodyFont)
                .foregroundStyle(GroupInfoStyle.rowLabel)
                .padding(GroupInfoStyle.rowPadding)
                .frame(maxWidth: .infinity, minHeight: GroupInfoStyle.permissionRowHeight, alignment: .leading)
                .background(GroupInfoStyle.cardFill, in: cardShape)
                .padding(.horizontal, GroupInfoStyle.screenPadding)
                .accessibilityIdentifier("group-pending")
        } else {
            permissions(info)
            linkAndTimerCard
            if info.isAdmin, !info.requests.isEmpty {
                GroupRequestsSection(model: model, requests: info.requests)
            }
            GroupMembersSection(
                members: info.members,
                onAddMembers: info.canAddMembers ? { addMembers = model.makeAddMembersModel() } : nil
            )
        }
        if let failure = model.failureText {
            Text(failure)
                .font(GroupInfoStyle.captionFont)
                .foregroundStyle(GroupInfoStyle.failure)
                .padding(.horizontal, GroupInfoStyle.screenPadding)
                .accessibilityIdentifier("group-action-failed")
        }
        Button { model.isConfirmingLeave = true } label: {
            Text(GroupInfoPresenter.leave)
                .font(GroupInfoStyle.strongFont)
                .foregroundStyle(GroupInfoStyle.leaveForeground)
                .frame(maxWidth: .infinity, minHeight: GroupInfoStyle.leaveHeight)
                .msgrPressFill(GroupInfoStyle.leaveFill, in: cardShape)
                .contentShape(cardShape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(model.isDisbanding)
        .padding(.horizontal, GroupInfoStyle.screenPadding)
        .accessibilityIdentifier("group-leave")
        if model.canDisband {
            disbandRow
        }
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: GroupInfoStyle.cardCornerRadius, style: .continuous)
    }

    private var header: some View {
        HStack {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: GroupInfoStyle.backIconSize, height: GroupInfoStyle.backIconSize)
                    .foregroundStyle(GroupInfoStyle.headerForeground)
                    .frame(width: GroupInfoStyle.minHitTarget, height: GroupInfoStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            // MSGR-11.232-IOS: leaving mid-disband would drop the model and with it the pop to the chat list.
            .disabled(model.isDisbanding)
            .accessibilityLabel(GroupInfoPresenter.backLabel)
            .accessibilityIdentifier("group-back")
            .msgrTestAction("group-back") { onBack() }
            Spacer(minLength: 0)
            if model.info?.canEditInfo == true {
                Button { model.isEditing = true } label: {
                    Text(GroupInfoPresenter.edit)
                        .padding(.horizontal, GroupInfoStyle.editPadding)
                        .frame(minWidth: GroupInfoStyle.minHitTarget, minHeight: GroupInfoStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .font(GroupInfoStyle.strongFont)
                .foregroundStyle(GroupInfoStyle.editForeground)
                .accessibilityIdentifier("group-edit")
            }
        }
        .padding(.horizontal, GroupInfoStyle.headerInset)
        .frame(minHeight: GroupInfoStyle.headerHeight)
    }

    private var hero: some View {
        HStack(spacing: GroupInfoStyle.heroGap) {
            // MSGR-6.16-IOS: the group photo when it decodes, else the initials.
            GroupInfoHeroAvatar(
                picture: model.picture,
                initials: model.initials,
                tintIndex: model.tintIndex,
                name: model.name
            )
            VStack(alignment: .leading, spacing: GroupInfoStyle.heroLineGap) {
                Text(model.name)
                    .font(GroupInfoStyle.nameFont)
                    .tracking(GroupInfoStyle.nameTracking)
                    .foregroundStyle(GroupInfoStyle.name)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("group-name")
                Text(model.memberLine)
                    .font(GroupInfoStyle.bodyFont)
                    .foregroundStyle(GroupInfoStyle.memberLine)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("group-member-line")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, GroupInfoStyle.screenPadding)
    }
}

/// The action row and the two cards (kept out of the struct body only for its length limit).
extension GroupInfoScreenView {
    private var actionRow: some View {
        HStack(spacing: GroupInfoStyle.actionGap) {
            ForEach(GroupInfoPresenter.actions, id: \.identifier) { action in
                Button { perform(action.identifier) } label: {
                    VStack(spacing: GroupInfoStyle.actionInnerGap) {
                        Image(systemName: action.symbol)
                            .resizable()
                            .scaledToFit()
                            .frame(width: GroupInfoStyle.iconSize, height: GroupInfoStyle.iconSize)
                        Text(action.label)
                            .font(GroupInfoStyle.captionFont)
                    }
                    .foregroundStyle(GroupInfoStyle.actionForeground)
                    .frame(maxWidth: .infinity, minHeight: GroupInfoStyle.actionHeight)
                    .msgrPressFill(GroupInfoStyle.actionFill, in: cardShape)
                    .contentShape(cardShape)
                }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                // Call waits for group calls (MSGR-10.4-XREPO); Poll is a future ticket.
                .disabled(!action.isEnabled)
                .accessibilityLabel(action.label)
                .accessibilityIdentifier(action.identifier)
            }
        }
        .padding(.top, GroupInfoStyle.actionTopPadding)
        .padding(.horizontal, GroupInfoStyle.screenPadding)
    }

    /// MSGR-33.4-IOS: the admins' destructive Disband group row (below Leave group), a spinner while it runs.
    private var disbandRow: some View {
        Button { model.requestDisband() } label: {
            HStack(spacing: GroupInfoStyle.heroLineGap) {
                if model.isDisbanding {
                    ProgressView()
                        .tint(GroupInfoStyle.leaveForeground)
                        .accessibilityLabel(GroupInfoPresenter.disbandingLabel)
                        .accessibilityIdentifier("group-disband-progress")
                }
                Text(GroupInfoPresenter.disband)
                    .font(GroupInfoStyle.strongFont)
                    .foregroundStyle(GroupInfoStyle.leaveForeground)
            }
            .frame(maxWidth: .infinity, minHeight: GroupInfoStyle.leaveHeight)
            .msgrPressFill(GroupInfoStyle.leaveFill, in: cardShape)
            .contentShape(cardShape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(model.isDisbanding)
        .padding(.horizontal, GroupInfoStyle.screenPadding)
        .accessibilityIdentifier("group-disband")
    }

    private func perform(_ identifier: String) {
        switch identifier {
        case "group-action-mentions": model.showMentions()
        case "group-action-search": model.showSearch()
        default: break
        }
    }

    private func permissions(_ info: GroupInfo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupSectionHeader(title: GroupInfoPresenter.permissionsTitle, identifier: "group-permissions-title")
            VStack(spacing: 0) {
                let rows = model.permissionRows
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    GroupValueRow(
                        title: row.title,
                        value: row.value,
                        identifier: row.identifier,
                        height: GroupInfoStyle.permissionRowHeight,
                        showsDivider: index < rows.count - 1,
                        action: info.isAdmin ? { permissionPicker = row } : nil
                    )
                }
                GroupScreenshotRow(model: model) // MSGR-33.10-IOS: Require screenshot blocking
            }
            .background(GroupInfoStyle.cardFill, in: cardShape)
        }
        .padding(.horizontal, GroupInfoStyle.screenPadding)
    }

    private var linkAndTimerCard: some View {
        VStack(spacing: 0) {
            GroupValueRow(
                title: GroupInfoPresenter.inviteLinkTitle,
                value: model.inviteLinkValue,
                identifier: "group-invite-link",
                height: GroupInfoStyle.linkRowHeight,
                showsDivider: true,
                symbol: "link",
                action: { model.isShowingInviteLink = true }
            )
            GroupValueRow(
                title: GroupInfoPresenter.disappearingTitle,
                value: model.timerValue,
                identifier: "group-disappearing",
                height: GroupInfoStyle.linkRowHeight,
                showsDivider: false,
                symbol: "timer",
                action: model.info?.canEditInfo == true ? { timer = model.makeTimerModel() } : nil
            )
        }
        .background(GroupInfoStyle.cardFill, in: cardShape)
        .padding(.horizontal, GroupInfoStyle.screenPadding)
    }
}
