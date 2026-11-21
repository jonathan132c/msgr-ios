import MsgrDesign
import SwiftUI

/// The "New text story" sheet (design/msgr/StoryCompose.dc.html, MSGR-23.14-IOS): Cancel and the Text segment, the
/// canvas with Font style and Add link, the six backgrounds, Send to (My story, one row per custom list and New custom
/// list, MSGR-23.16-IOS, and one row per group, MSGR-23.15-IOS), and the footer with Post. Every visual value goes
/// through `StoryComposerStyle`, every string through `StoryComposerPresenter`. The Photo and Video segments are added,
/// fully wired, by their own piece.
public struct StoryComposerView: View {
    @Bindable private var model: StoryComposerModel
    /// What the field shows; cut back to `StoryRules.maxBodyLength` as it is typed (a capped binding alone can leave
    /// the platform field showing the extra character).
    @State private var draft = ""
    @State private var linkDraft = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: StoryComposerModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 0) {
                    StoryComposerCanvas(model: model, draft: $draft, onAddLink: beginLink)
                    StoryComposerSwatches(model: model)
                    StoryComposerSendTo(model: model)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            footer
        }
        .background(StoryComposerStyle.background.ignoresSafeArea())
        .onAppear { draft = model.text }
        .task {
            await model.loadGroups()
            await model.loadLists()
        }
        .sheet(
            item: $model.listEditor,
            onDismiss: { model.cancelNewList() },
            content: { editor in StoryListEditorView(model: editor, onCancel: { model.cancelNewList() }) }
        )
        .onChange(of: draft) { _, typed in
            let kept = model.updateText(typed)
            if kept != typed {
                draft = kept
            }
        }
        .alert(StoryComposerPresenter.discardTitle, isPresented: $model.isConfirmingDiscard) {
            Button(StoryComposerPresenter.discard, role: .destructive) { model.discard() }
            Button(StoryComposerPresenter.keepEditing, role: .cancel) { model.keepEditing() }
        }
        .alert(StoryComposerPresenter.linkTitle, isPresented: $model.isEnteringLink) {
            TextField(StoryComposerPresenter.linkPrompt, text: $linkDraft)
                .storyComposerURLEntry()
                .accessibilityIdentifier("story-composer-link-field")
            Button(StoryComposerPresenter.linkAdd) { model.submitLink(linkDraft) }
            Button(StoryComposerPresenter.cancel, role: .cancel) {}
        }
    }

    private func beginLink() {
        linkDraft = model.link ?? ""
        model.isEnteringLink = true
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button { model.requestCancel() } label: {
                Image(systemName: "xmark").resizable().scaledToFit()
                    .frame(
                        width: StoryComposerStyle.Metric.cancelIconSize,
                        height: StoryComposerStyle.Metric.cancelIconSize
                    )
                    .foregroundStyle(StoryComposerStyle.foreground)
                    .frame(width: StoryComposerStyle.Metric.cancelSize, height: StoryComposerStyle.Metric.cancelSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(StoryComposerPresenter.cancel)
            .accessibilityIdentifier("story-composer-cancel")
            Spacer(minLength: 0)
            segmented
            Spacer(minLength: 0)
            Color.clear.frame(width: StoryComposerStyle.Metric.cancelSize, height: 0).accessibilityHidden(true)
        }
        .padding(.horizontal, StoryComposerStyle.Metric.headerInset)
        .frame(minHeight: StoryComposerStyle.Metric.headerHeight)
    }

    /// Only the Text segment ships here; it is always the selected one.
    private var segmented: some View {
        Button {} label: {
            Text(StoryComposerPresenter.textTab)
                .font(StoryComposerStyle.segmentFont)
                .foregroundStyle(StoryComposerStyle.foreground)
                .padding(.vertical, StoryComposerStyle.Metric.segmentVerticalPadding)
                .padding(.horizontal, StoryComposerStyle.Metric.segmentHorizontalPadding)
                .background(
                    StoryComposerStyle.raised,
                    in: RoundedRectangle(cornerRadius: StoryComposerStyle.Metric.segmentRadius)
                )
                .padding(StoryComposerStyle.Metric.segmentedPadding)
                .background(
                    StoryComposerStyle.surface,
                    in: RoundedRectangle(cornerRadius: StoryComposerStyle.Metric.segmentedRadius)
                )
                .frame(minHeight: StoryComposerStyle.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(StoryComposerPresenter.textTab)
        .accessibilityAddTraits(.isSelected)
        .accessibilityIdentifier("story-composer-tab-text")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: StoryComposerStyle.Metric.footerGap) {
            if model.postFailed {
                Text(StoryComposerPresenter.postFailed)
                    .font(StoryComposerStyle.errorFont).foregroundStyle(StoryComposerStyle.warn)
                    .accessibilityIdentifier("story-composer-error")
            }
            HStack(spacing: StoryComposerStyle.Metric.footerGap) {
                Text(StoryComposerPresenter.footer)
                    .font(StoryComposerStyle.footerFont).foregroundStyle(StoryComposerStyle.muted)
                    .lineSpacing(StoryComposerStyle.footerLineSpacing)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("story-composer-footer")
                postButton
            }
        }
        .padding(.horizontal, StoryComposerStyle.Metric.canvasSideMargin)
        .padding(.top, StoryComposerStyle.Metric.footerGap)
        .padding(.bottom, StoryComposerStyle.Metric.footerBottom)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private var postButton: some View {
        Button { Task { await model.post() } } label: {
            HStack(spacing: StoryComposerStyle.Metric.postGap) {
                Text(model.isPosting ? StoryComposerPresenter.posting : StoryComposerPresenter.post)
                Image(systemName: "arrow.right").resizable().scaledToFit()
                    .frame(
                        width: StoryComposerStyle.Metric.postIconSize,
                        height: StoryComposerStyle.Metric.postIconSize
                    )
                    .accessibilityHidden(true)
            }
            .font(StoryComposerStyle.postFont)
            .foregroundStyle(StoryComposerStyle.onAccent)
            .padding(.horizontal, StoryComposerStyle.Metric.postPadding)
            .frame(minHeight: StoryComposerStyle.Metric.postHeight)
            .background(
                StoryComposerStyle.accent,
                in: RoundedRectangle(cornerRadius: StoryComposerStyle.Metric.postRadius)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canPost)
        .opacity(model.canPost ? 1 : StoryComposerStyle.Metric.postDisabledOpacity)
        .accessibilityLabel(StoryComposerPresenter.post)
        .accessibilityIdentifier("story-composer-post")
    }
}

extension View {
    /// The link entry: a URL keyboard, no capitalization or autocorrection.
    func storyComposerURLEntry() -> some View {
        #if os(iOS)
            autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.URL)
        #else
            autocorrectionDisabled()
        #endif
    }
}
