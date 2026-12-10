import MsgrDesign
import SwiftUI

/// The "New story" sheet (design/msgr/StoryCompose.dc.html, MSGR-23.14-IOS): Cancel and the Text / Photo / Video
/// segments (MSGR-23.9-IOS), the Text canvas with Font style and Add link and the six backgrounds — or on Photo / Video
/// the picked media with its caption (`StoryComposerMediaCanvas`) — Send to (My story, one row per custom list and New
/// custom list, MSGR-23.16-IOS, and one row per group, MSGR-23.15-IOS), and the footer with Post. Every visual value
/// goes through `StoryComposerStyle`, every string through `StoryComposerPresenter`. The whole screen is the sensitive
/// `.storyComposer` screen (MSGR-11.174-IOS).
public struct StoryComposerView: View {
    @Bindable private var model: StoryComposerModel
    /// What the field shows; cut back to `StoryRules.maxBodyLength` as it is typed (a capped binding alone can leave
    /// the platform field showing the extra character).
    @State private var draft = ""
    @State private var linkDraft = ""
    /// The caption field's text, cut back to `StoryRules.maxCaptionLength` the same way (MSGR-23.9-IOS).
    @State private var captionDraft = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: StoryComposerModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 0) {
                    if model.tab == .text {
                        StoryComposerCanvas(model: model, draft: $draft, onAddLink: beginLink)
                        StoryComposerSwatches(model: model)
                    } else {
                        StoryComposerMediaCanvas(model: model, caption: $captionDraft)
                    }
                    StoryComposerSendTo(model: model)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            footer
        }
        .background(StoryComposerStyle.background.ignoresSafeArea())
        // MSGR-11.174-IOS: an unsent story's text, link, media and caption are the plaintext the viewer protects once
        // posted; registering here covers the iOS full-screen cover and the other platforms' sheet alike.
        .msgrSensitiveScreen(.storyComposer)
        // MSGR-11.174-IOS: the failure line is inserted, so VoiceOver would not read it by itself (as the new-messages
        // pill and the typing row); the announcement tells a VoiceOver user who tapped Post that it failed.
        .onChange(of: model.postFailed) { _, failed in
            if failed {
                AccessibilityNotification.Announcement(StoryComposerPresenter.postFailed).post()
            }
        }
        .onAppear {
            draft = model.text
            captionDraft = model.caption
        }
        .onChange(of: captionDraft) { _, typed in
            let kept = model.updateCaption(typed)
            if kept != typed {
                captionDraft = kept
            }
        }
        .onChange(of: model.caption) { _, stored in
            if stored != captionDraft {
                captionDraft = stored
            }
        }
        #if os(iOS)
        .storyComposerMediaPicker(model)
        #endif
        .task {
            await model.loadGroups()
            await model.loadLists()
        }
        .sheet(
            item: $model.listEditor,
            onDismiss: { model.cancelNewList() },
            content: { editor in Self.listEditorSheet(editor, onCancel: { model.cancelNewList() }) }
        )
        .onChange(of: draft) { _, typed in
            let kept = model.updateText(typed)
            if kept != typed {
                draft = kept
            }
        }
        .alert(StoryComposerPresenter.discardTitle, isPresented: $model.isConfirmingDiscard) {
            Button(StoryComposerPresenter.discard, role: .destructive) { model.discard() }
                .accessibilityIdentifier("msgr-alert-story-discard")
            Button(StoryComposerPresenter.keepEditing, role: .cancel) { model.keepEditing() }
                .accessibilityIdentifier("msgr-alert-story-keep")
        }
        // MSGR-11.174-IOS, known gap: a SwiftUI alert is a system-presented controller that no SecureContainer can
        // host, so the Add link field (pre-filled with the story's link) is NOT covered by Block screenshots; only
        // moving link entry into the protected screen or a registered sheet would close it.
        .alert(StoryComposerPresenter.linkTitle, isPresented: $model.isEnteringLink) {
            TextField(StoryComposerPresenter.linkPrompt, text: $linkDraft)
                .storyComposerURLEntry()
                .accessibilityIdentifier("story-composer-link-field")
            Button(StoryComposerPresenter.linkAdd) { model.submitLink(linkDraft) }
                .accessibilityIdentifier("msgr-alert-story-link-add")
            Button(StoryComposerPresenter.cancel, role: .cancel) {}
                .accessibilityIdentifier("msgr-alert-story-link-cancel")
        }
    }

    /// The New custom list sheet's content. A sheet is presented as its own controller, outside the composer's secure
    /// container, so the editor registers as `.storyComposer` itself (in `StoryListEditorView.body` since
    /// MSGR-11.176-IOS, so no presenter can show it unprotected; MSGR-11.174-IOS).
    static func listEditorSheet(_ editor: StoryListEditorModel, onCancel: @escaping () -> Void) -> some View {
        StoryListEditorView(model: editor, onCancel: onCancel)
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
            .buttonStyle(MsgrPressStyle())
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

    /// Text, Photo and Video (MSGR-23.9-IOS): the selected segment on `raised` at radius 11, the others muted.
    private var segmented: some View {
        HStack(spacing: 0) {
            ForEach(StoryComposerTab.allCases, id: \.self) { tab in
                segment(tab)
            }
        }
        .padding(.horizontal, StoryComposerStyle.Metric.segmentedPadding)
        .background {
            // The artboard's pill; each segment's tap area reaches `segmentHitOutset` above and below it.
            RoundedRectangle(cornerRadius: StoryComposerStyle.Metric.segmentedRadius)
                .fill(StoryComposerStyle.surface)
                .padding(.vertical, StoryComposerStyle.segmentHitOutset)
        }
    }

    private func segment(_ tab: StoryComposerTab) -> some View {
        let selected = model.tab == tab
        return Button { model.selectTab(tab) } label: {
            Text(StoryComposerPresenter.tabTitle(tab))
                .font(StoryComposerStyle.segmentFont)
                .foregroundStyle(StoryComposerStyle.segmentForeground(selected: selected))
                .padding(.vertical, StoryComposerStyle.Metric.segmentVerticalPadding)
                .padding(.horizontal, StoryComposerStyle.Metric.segmentHorizontalPadding)
                .msgrPressFill(
                    StoryComposerStyle.segmentFill(selected: selected),
                    in: RoundedRectangle(cornerRadius: StoryComposerStyle.Metric.segmentRadius)
                )
                .padding(.vertical, StoryComposerStyle.Metric.segmentedPadding + StoryComposerStyle.segmentHitOutset)
                .frame(minHeight: StoryComposerStyle.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(StoryComposerPresenter.tabTitle(tab))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(StoryComposerPresenter.tabIdentifier(tab))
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
                Text(StoryComposerPresenter.postButtonLabel(isPosting: model.isPosting))
                Group {
                    if model.isPosting {
                        ProgressView().controlSize(.small).tint(StoryComposerStyle.onAccent)
                    } else {
                        Image(systemName: "arrow.right").resizable().scaledToFit()
                    }
                }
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
            .msgrPressFill(
                StoryComposerStyle.accentFill,
                in: RoundedRectangle(cornerRadius: StoryComposerStyle.Metric.postRadius)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!model.canPost)
        .opacity(model.canPost || model.isPosting ? 1 : StoryComposerStyle.Metric.postDisabledOpacity)
        .accessibilityLabel(StoryComposerPresenter.postButtonLabel(isPosting: model.isPosting))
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
