import MsgrDesign
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

// Each sheet is presented in its own controller, outside the Group info screen's secure container, so every sheet
// registers as the sensitive `.conversation` screen itself (the name and description, the join link, decrypted
// bodies and sender names); `msgrBlockScreenshots` reaches the sheets through the environment.

/// Edit: the group's name and description, saved through the seam (the state is re-sealed and PATCHed).
struct GroupEditSheet: View {
    let model: GroupInfoModel
    @State private var name = ""
    @State private var description = ""

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: GroupInfoStyle.screenGap) {
            HStack {
                Button { model.isEditing = false } label: {
                    Text(GroupInfoPresenter.cancel)
                        .frame(minHeight: GroupInfoStyle.minHitTarget)
                }
                .accessibilityIdentifier("group-edit-cancel")
                Spacer()
                Button { model.saveEdit(name: name, description: description) } label: {
                    Text(GroupInfoPresenter.save)
                        .foregroundStyle(GroupInfoStyle.editActionForeground(isEnabled: canSave))
                        .frame(minHeight: GroupInfoStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .disabled(!canSave)
                .accessibilityIdentifier("group-edit-save")
            }
            .buttonStyle(MsgrPressStyle())
            .foregroundStyle(GroupInfoStyle.editForeground)
            TextField("Group name", text: $name)
                .font(GroupInfoStyle.bodyFont)
                .foregroundStyle(GroupInfoStyle.rowLabel)
                .frame(minHeight: GroupInfoStyle.minHitTarget)
                .padding(.horizontal, GroupInfoStyle.rowPadding)
                .background(
                    GroupInfoStyle.cardFill,
                    in: RoundedRectangle(cornerRadius: GroupInfoStyle.cardCornerRadius)
                )
                .accessibilityIdentifier("group-edit-name")
            TextField("Description", text: $description, axis: .vertical)
                .font(GroupInfoStyle.bodyFont)
                .foregroundStyle(GroupInfoStyle.rowLabel)
                .lineLimit(1 ... 4)
                .frame(minHeight: GroupInfoStyle.minHitTarget)
                .padding(.horizontal, GroupInfoStyle.rowPadding)
                .background(
                    GroupInfoStyle.cardFill,
                    in: RoundedRectangle(cornerRadius: GroupInfoStyle.cardCornerRadius)
                )
                .accessibilityIdentifier("group-edit-description")
            Spacer(minLength: 0)
        }
        .padding(GroupInfoStyle.screenPadding)
        .background(GroupInfoStyle.screenBackground.ignoresSafeArea())
        .msgrSensitiveScreen(.conversation)
        .presentationDetents([.medium])
        .onAppear {
            name = model.info?.name ?? ""
            description = model.info?.description ?? ""
        }
    }
}

/// Invite link: the on / off and Admin approval switches (admins), the `<base>/g/<linkId>` link with Share and Copy.
struct InviteLinkSheet: View {
    let model: GroupInfoModel

    #if os(iOS)
        @State private var shareSheet: MsgrURLShareSheet?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: GroupInfoStyle.screenGap) {
            GroupSectionHeader(title: GroupInfoPresenter.inviteLinkTitle, identifier: "invite-link-title")
            if model.info?.isAdmin == true {
                Toggle(GroupInfoPresenter.inviteLinkTitle, isOn: Binding(
                    get: { model.info?.inviteLink != nil },
                    set: { model.setInviteLink(enabled: $0) }
                ))
                .toggleStyle(GroupInfoStyle.switchStyle)
                .frame(minHeight: GroupInfoStyle.minHitTarget)
                .accessibilityIdentifier("invite-link-toggle")
                Toggle(GroupInfoPresenter.approvalToggle, isOn: Binding(
                    get: { model.info?.inviteLinkApproval ?? false },
                    set: { model.setInviteApproval($0) }
                ))
                .toggleStyle(GroupInfoStyle.switchStyle)
                .frame(minHeight: GroupInfoStyle.minHitTarget)
                .accessibilityIdentifier("invite-link-approval")
            }
            if let link = model.info?.inviteLink {
                Text(link.absoluteString)
                    .font(MsgrFont.scaled(MsgrFont.monoMedium, size: MsgrMetric.usernameLinkSize))
                    .foregroundStyle(GroupInfoStyle.rowLabel)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("invite-link-url")
                HStack(spacing: GroupInfoStyle.actionGap) {
                    shareButton(link)
                    Button { Self.copy(link) } label: {
                        Text(GroupInfoPresenter.copy).frame(maxWidth: .infinity, minHeight: GroupInfoStyle.minHitTarget)
                    }
                    .buttonStyle(MsgrPressStyle())
                    .accessibilityIdentifier("invite-link-copy")
                }
                .font(GroupInfoStyle.strongFont)
                .foregroundStyle(GroupInfoStyle.editForeground)
            }
            if let failure = model.failureText {
                Text(failure)
                    .font(GroupInfoStyle.captionFont)
                    .foregroundStyle(GroupInfoStyle.failure)
            }
            Spacer(minLength: 0)
        }
        .tint(GroupInfoStyle.editForeground)
        .font(GroupInfoStyle.bodyFont)
        .foregroundStyle(GroupInfoStyle.rowLabel)
        .padding(GroupInfoStyle.screenPadding)
        .background(GroupInfoStyle.screenBackground.ignoresSafeArea())
        .msgrSensitiveScreen(.conversation)
        .presentationDetents([.medium])
        #if os(iOS)
            .sheet(item: $shareSheet) { $0 }
        #endif
    }

    /// Share for the invite link. On iOS this is deliberately an app-owned Button presenting `MsgrURLShareSheet`
    /// (UIActivityViewController in a `.sheet`) rather than the native `ShareLink`: the MSGR-27.1-IOS press doctrine
    /// requires this control to paint `MsgrPressStyle(traceID: "invite-link-share")` press feedback, which `ShareLink`
    /// does not host on iOS, and PressFeedbackUITests+Surfaces pins that trace together with the DEBUG
    /// `UITestGroupInviteShare.intercept` boundary. Other platforms keep `ShareLink` (MSGR-11.208-IOS, declined nit).
    private func shareButton(_ link: URL) -> some View {
        let label = Text(GroupInfoPresenter.share)
            .frame(maxWidth: .infinity, minHeight: GroupInfoStyle.minHitTarget)
        #if os(iOS)
            let trigger = Button {
                #if DEBUG
                    if let intercept = UITestGroupInviteShare.intercept {
                        intercept(link)
                        return
                    }
                #endif
                shareSheet = MsgrURLShareSheet(url: link)
            } label: {
                label.contentShape(Rectangle())
            }
        #else
            let trigger = ShareLink(item: link) { label }
        #endif
        return trigger
            .buttonStyle(MsgrPressStyle(traceID: "invite-link-share"))
            .accessibilityIdentifier("invite-link-share")
    }

    /// Copies the link for 60 s, this device only (the Username screen's rule).
    private static func copy(_ link: URL) {
        #if canImport(UIKit)
            UIPasteboard.general.setItems(
                [["public.url": link, "public.utf8-plain-text": link.absoluteString]],
                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
            )
        #endif
    }
}

#if DEBUG
    /// Captures the fixture URL at the share boundary during a press UI test.
    @MainActor
    public enum UITestGroupInviteShare {
        public static var intercept: ((URL) -> Void)?
    }
#endif

/// Mentions / Search: the matching messages, newest first.
struct GroupMatchesSheet: View {
    @Bindable var model: GroupInfoModel
    let list: GroupInfoModel.MatchList

    var body: some View {
        VStack(alignment: .leading, spacing: GroupInfoStyle.screenGap) {
            GroupSectionHeader(
                title: list == .mentions ? "Mentions" : "Search",
                identifier: "group-matches-title"
            )
            if list == .search {
                TextField("Search", text: $model.searchQuery)
                    .onSubmit { model.runSearch() }
                    .frame(minHeight: GroupInfoStyle.minHitTarget)
                    .padding(.horizontal, GroupInfoStyle.rowPadding)
                    .background(
                        GroupInfoStyle.cardFill,
                        in: RoundedRectangle(cornerRadius: GroupInfoStyle.cardCornerRadius)
                    )
                    .accessibilityIdentifier("group-search-field")
            }
            if model.matches.isEmpty {
                Text(GroupInfoPresenter.noMatches)
                    .foregroundStyle(GroupInfoStyle.rowValue)
                    .accessibilityIdentifier("group-matches-empty")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: GroupInfoStyle.memberLineGap) {
                    ForEach(model.matches) { match in
                        VStack(alignment: .leading, spacing: GroupInfoStyle.memberLineGap) {
                            Text(match.sender).font(GroupInfoStyle.strongFont)
                            Text(match.text).foregroundStyle(GroupInfoStyle.rowValue)
                        }
                        .frame(maxWidth: .infinity, minHeight: GroupInfoStyle.memberRowHeight, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .font(GroupInfoStyle.bodyFont)
        .foregroundStyle(GroupInfoStyle.rowLabel)
        .padding(GroupInfoStyle.screenPadding)
        .background(GroupInfoStyle.screenBackground.ignoresSafeArea())
        .msgrSensitiveScreen(.conversation)
        .presentationDetents([.medium, .large])
    }
}
