import MsgrDesign
import SwiftUI

/// Stories.dc.html, backed by the same encrypted store live receipt writes. A row opens the full-screen story viewer
/// (MSGR-23.12-IOS); New text story and the My story card open the story composer on Text (MSGR-23.14-IOS), New photo
/// story opens it on Photo (MSGR-23.9-IOS). MSGR-23.17-IOS: while an own story is active the card's image plays your
/// own stories in the same viewer, and the rest of the card still opens the composer. MSGR-31.10-IOS: with
/// `onPhotoStory` set (the shell's camera; this module cannot import MsgrCameraFeature) New photo story calls it
/// instead; nil keeps the composer on Photo.
public struct StoriesView: View {
    private let model: StoriesModel?
    private let onPhotoStory: (@MainActor () -> Void)?
    private let onPhotoLibrary: (@MainActor () -> Void)?

    public init(
        model: StoriesModel? = nil,
        onPhotoStory: (@MainActor () -> Void)? = nil,
        onPhotoLibrary: (@MainActor () -> Void)? = nil
    ) {
        self.model = model
        self.onPhotoStory = onPhotoStory
        self.onPhotoLibrary = onPhotoLibrary
    }

    /// New photo story: the shell's camera when wired, else the composer on Photo.
    func newPhotoStory() {
        if let onPhotoStory {
            onPhotoStory()
        } else {
            model?.openComposer(on: .photo)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 0) {
                    MyStoryCard(
                        initials: model?.ownInitials ?? "ME", story: model?.ownStory,
                        action: { model?.openComposer() }, play: { model?.openOwnViewer() }
                    )
                    content
                    footer
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(StoriesStyle.background.ignoresSafeArea())
        .task { await model?.appear() }
        // On iOS presenting the viewer's cover fires this too; the list keeps observing underneath it, and the `.task`
        // that runs again once the cover closes reuses that observation instead of restarting it (MSGR-11.173-IOS).
        .onDisappear {
            if model?.viewer == nil, model?.composer == nil {
                model?.stop()
            }
        }
        .storyViewerPresentation(model)
        .storyComposerPresentation(model)
    }

    @ViewBuilder private var content: some View {
        switch model?.phase ?? .loading {
        case .loading:
            ProgressView("Loading stories…")
                .font(StoriesStyle.captionFont).foregroundStyle(StoriesStyle.muted)
                .tint(StoriesStyle.accent)
                .padding(StoriesStyle.screenPadding)
                .accessibilityIdentifier("stories-loading")
        case .failed:
            VStack(spacing: StoriesStyle.textGap) {
                Text("Stories could not be loaded.")
                    .font(StoriesStyle.captionFont).foregroundStyle(StoriesStyle.muted)
                    .accessibilityIdentifier("stories-load-failed")
                Button { Task { await model?.appear() } } label: {
                    Text("Try again")
                        .font(StoriesStyle.nameFont).foregroundStyle(StoriesStyle.accent)
                        .frame(minWidth: StoriesStyle.buttonSize, minHeight: StoriesStyle.buttonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityIdentifier("stories-retry")
            }
            .padding(StoriesStyle.screenPadding)
        case .ready:
            let sections = model?.sections ?? StoriesPresenter.sections([], now: 0)
            if sections.isEmpty {
                Text("No stories yet").font(StoriesStyle.captionFont).foregroundStyle(StoriesStyle.muted)
                    .padding(StoriesStyle.screenPadding)
                    .accessibilityIdentifier("stories-empty")
            } else {
                section("New", id: "new", rows: sections.new)
                section("Viewed", id: "viewed", rows: sections.viewed)
            }
        }
    }

    private var header: some View {
        HStack {
            MsgrScreenTitle(text: "Stories", identifier: "title-stories")
            Spacer(minLength: 0)
            HStack(spacing: StoriesStyle.buttonGap) {
                composeButton("New text story", symbol: "textformat") { model?.openComposer() }
                CameraSourceButton(onCamera: newPhotoStory, onPhotos: onPhotoLibrary) {
                    headerIcon("camera")
                }
                .accessibilityLabel("New photo story")
            }
        }
        .padding(.horizontal, StoriesStyle.screenPadding)
        .frame(minHeight: StoriesStyle.headerHeight)
    }

    private func composeButton(_ label: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { headerIcon(symbol) }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .accessibilityLabel(label)
    }

    private func headerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).resizable().scaledToFit()
            .frame(width: StoriesStyle.iconSize, height: StoriesStyle.iconSize)
            .foregroundStyle(StoriesStyle.foreground)
            .frame(width: StoriesStyle.buttonSize, height: StoriesStyle.buttonSize)
            .msgrPressFill(StoriesStyle.headerButtonFill, in: RoundedRectangle(cornerRadius: StoriesStyle.buttonRadius))
            .contentShape(RoundedRectangle(cornerRadius: StoriesStyle.buttonRadius))
    }

    @ViewBuilder private func section(_ title: String, id: String, rows: [PresentedStoryRow]) -> some View {
        if !rows.isEmpty {
            Text(title.uppercased()).font(StoriesStyle.sectionFont).tracking(StoriesStyle.sectionTracking)
                .foregroundStyle(StoriesStyle.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, StoriesStyle.screenPadding)
                .padding(.top, StoriesStyle.sectionTop).padding(.bottom, StoriesStyle.sectionBottom)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("stories-section-\(id)")
            ForEach(rows) { row in
                StoryRowView(row: row) { model?.openViewer(rowID: row.id) }
            }
        }
    }

    private var footer: some View {
        HStack(alignment: .top, spacing: StoriesStyle.footerGap) {
            Image(systemName: "lock").resizable().scaledToFit()
                .frame(width: StoriesStyle.footerIcon, height: StoriesStyle.footerIcon)
                .foregroundStyle(StoriesStyle.accent).accessibilityHidden(true)
            Text("Stories are end-to-end encrypted and disappear after 24 hours.")
                .font(StoriesStyle.captionFont).foregroundStyle(StoriesStyle.muted)
                .lineSpacing(StoriesStyle.footerLineSpacing)
                .accessibilityIdentifier("stories-encryption-footer")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, StoriesStyle.screenPadding).padding(.top, StoriesStyle.footerTop)
    }
}

extension View {
    /// Presents `model`'s story viewer full screen (a sheet where full-screen covers do not exist), the
    /// CallPresentation precedent.
    func storyViewerPresentation(_ model: StoriesModel?) -> some View {
        modifier(StoryViewerPresentation(model: model))
    }
}

private struct StoryViewerPresentation: ViewModifier {
    let model: StoriesModel?

    private var binding: Binding<StoryViewerModel?> {
        Binding(get: { model?.viewer }, set: { presented in
            if presented == nil {
                model?.closeViewer()
            }
        })
    }

    func body(content: Content) -> some View {
        #if os(iOS)
            content.fullScreenCover(item: binding, onDismiss: { model?.viewerDidDisappear() }, content: viewer)
        #else
            content.sheet(item: binding, onDismiss: { model?.viewerDidDisappear() }, content: viewer)
        #endif
    }

    private func viewer(_ viewer: StoryViewerModel) -> some View {
        StoryViewerView(model: viewer, accessory: model?.viewerAccessory?(viewer))
    }
}

extension View {
    func storyComposerPresentation(_ model: StoriesModel?) -> some View {
        storyComposerPresentation(Binding(get: { model?.composer }, set: { presented in
            if presented == nil {
                model?.closeComposer()
            }
        }))
    }

    /// Presents the same story composer from any supported entry point.
    public func storyComposerPresentation(_ composer: Binding<StoryComposerModel?>) -> some View {
        #if os(iOS)
            fullScreenCover(item: composer) { StoryComposerView(model: $0) }
        #else
            sheet(item: composer) { StoryComposerView(model: $0) }
        #endif
    }
}
