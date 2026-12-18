import MsgrDesign
import SwiftUI

/// Add members (MSGR-6.5-IOS), laid out as design/msgr/AddMembers.dc.html top to bottom: Back to group info, the
/// "Add members" title and "<group> · <N> members", the local search field, the removable chips of the people picked,
/// the Recent chats / Contacts control, the list of people (toggles at least 64 pt tall; members checked, disabled and
/// dimmed), the contacts footnote, and the footer's history note above the Add button. Add raises the confirmation
/// sheet; success covers the screen with the done state. Every value comes from `AddMembersStyle` and
/// `AddMembersPresenter`; every control is at least 44 pt. Registered as the sensitive `.conversation` screen: the
/// group's name and the people listed are conversation content.
public struct AddMembersView: View {
    @Bindable var model: AddMembersModel
    let onBack: @MainActor () -> Void

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: AddMembersModel, onBack: @escaping @MainActor () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        let candidateIDs = model.verificationCandidateIDs
        VStack(spacing: 0) {
            header
            searchField
            if !model.selection.isEmpty {
                AddMembersChips(model: model)
            }
            AddMembersTabs(model: model)
            ScrollView {
                list
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AddMembersStyle.screenBackground.ignoresSafeArea())
        .overlay {
            if model.isConfirming {
                AddMembersConfirmSheet(model: model)
            }
        }
        .overlay {
            if let added = model.added {
                AddMembersDoneView(model: model, names: added, onBack: onBack)
            }
        }
        .msgrSensitiveScreen(.conversation)
        .task { await model.load() }
        .task(id: candidateIDs) { await model.observeVerification(for: candidateIDs) }
        .task(id: candidateIDs) { await model.observeScreenshotFlags(for: candidateIDs) }
    }

    private var header: some View {
        HStack(spacing: AddMembersStyle.headerGap) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: AddMembersStyle.backIconSize, height: AddMembersStyle.backIconSize)
                    .foregroundStyle(AddMembersStyle.text)
                    .frame(width: AddMembersStyle.minHitTarget, height: AddMembersStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel(AddMembersPresenter.backLabel)
            .accessibilityIdentifier("add-members-back")
            VStack(alignment: .leading, spacing: 0) {
                Text(AddMembersPresenter.title)
                    .font(AddMembersStyle.titleFont)
                    .tracking(AddMembersStyle.titleTracking)
                    .foregroundStyle(AddMembersStyle.text)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("add-members-title")
                Text(model.subtitle)
                    .font(AddMembersStyle.captionFont)
                    .foregroundStyle(AddMembersStyle.muted)
                    .accessibilityIdentifier("add-members-subtitle")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AddMembersStyle.headerInset)
        .frame(minHeight: AddMembersStyle.headerHeight)
    }

    private var searchField: some View {
        HStack(spacing: AddMembersStyle.searchIconGap) {
            Image(systemName: "magnifyingglass")
                .resizable()
                .scaledToFit()
                .frame(width: AddMembersStyle.searchIconSize, height: AddMembersStyle.searchIconSize)
                .foregroundStyle(AddMembersStyle.muted)
                .accessibilityHidden(true)
            TextField(
                "",
                text: $model.query,
                prompt: Text(AddMembersPresenter.searchPlaceholder).foregroundStyle(AddMembersStyle.muted)
            )
            .font(AddMembersStyle.bodyFont)
            .foregroundStyle(AddMembersStyle.text)
            .autocorrectionDisabled()
            #if os(iOS)
                .textContentType(.none)
                .textInputAutocapitalization(.never)
            #endif
                .accessibilityLabel(AddMembersPresenter.searchPlaceholder)
                .accessibilityIdentifier("add-members-search")
        }
        .padding(.horizontal, AddMembersStyle.searchPadding)
        .frame(minHeight: AddMembersStyle.searchHeight)
        .background(
            AddMembersStyle.searchFill,
            in: RoundedRectangle(cornerRadius: AddMembersStyle.searchCornerRadius, style: .continuous)
        )
        .padding(.top, AddMembersStyle.searchTopPadding)
        .padding(.horizontal, AddMembersStyle.screenPadding)
    }

    private var list: some View {
        VStack(spacing: 0) {
            switch model.phase {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: AddMembersStyle.rowHeight)
            case .failed:
                note(AddMembersPresenter.loadFailed, identifier: "add-members-load-failed")
            case .ready:
                if model.showsFindContacts {
                    AddMembersFindContacts(model: model)
                } else {
                    ForEach(model.rows) { row in
                        AddMembersRowView(row: row) { model.toggle(row.id) }
                    }
                    if let empty = model.emptyText {
                        note(empty, identifier: "add-members-empty")
                            .padding(.vertical, AddMembersStyle.emptyMargin)
                    }
                }
                if model.tab == .contacts {
                    Text(AddMembersPresenter.contactsFootnote)
                        .font(AddMembersStyle.captionFont)
                        .foregroundStyle(AddMembersStyle.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, AddMembersStyle.footnoteTopMargin)
                        .padding(.bottom, AddMembersStyle.footnoteBottomMargin)
                        .padding(.horizontal, AddMembersStyle.screenPadding)
                        .accessibilityIdentifier("add-members-footnote")
                }
            }
        }
    }

    private func note(_ text: String, identifier: String) -> some View {
        Text(text)
            .font(AddMembersStyle.bodyFont)
            .foregroundStyle(AddMembersStyle.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, AddMembersStyle.screenPadding)
            .accessibilityIdentifier(identifier)
    }

    private var footer: some View {
        VStack(spacing: AddMembersStyle.footerGap) {
            if let failure = model.failureText {
                Text(failure)
                    .font(AddMembersStyle.captionFont)
                    .foregroundStyle(AddMembersStyle.failure)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("add-members-failure")
                if model.failure == .failed {
                    AddMembersButton(
                        title: AddMembersPresenter.retry,
                        kind: .secondary,
                        identifier: "add-members-retry"
                    ) { model.confirm() }
                }
            }
            Text(AddMembersPresenter.historyNote)
                .font(AddMembersStyle.captionFont)
                .foregroundStyle(AddMembersStyle.muted)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("add-members-history-note")
            AddMembersButton(
                title: model.addLabel,
                kind: model.canAdd ? .primary : .disabled,
                identifier: "add-members-add"
            ) { model.requestAdd() }
                .disabled(!model.canAdd)
        }
        .padding(.top, AddMembersStyle.footerTopPadding)
        .padding(.bottom, AddMembersStyle.footerBottomPadding)
        .padding(.horizontal, AddMembersStyle.screenPadding)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(AddMembersStyle.footerDivider)
                .frame(height: AddMembersStyle.dividerHeight)
        }
    }
}
