import MsgrDesign
import SwiftUI

/// Stories.dc.html, backed by the same encrypted store live receipt writes. Composer/viewer are future tickets.
public struct StoriesView: View {
    private let model: StoriesModel?

    public init(model: StoriesModel? = nil) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 0) {
                    MyStoryCard(initials: model?.ownInitials ?? "ME")
                    content
                    footer
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(StoriesStyle.background.ignoresSafeArea())
        .task { await model?.appear() }
        .onDisappear { model?.stop() }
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
                .buttonStyle(.plain)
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
                composeButton("New text story", symbol: "textformat")
                composeButton("New photo story", symbol: "camera")
            }
        }
        .padding(.horizontal, StoriesStyle.screenPadding)
        .frame(minHeight: StoriesStyle.headerHeight)
    }

    private func composeButton(_ label: String, symbol: String) -> some View {
        Button {} label: {
            Image(systemName: symbol).resizable().scaledToFit()
                .frame(width: StoriesStyle.iconSize, height: StoriesStyle.iconSize)
                .foregroundStyle(StoriesStyle.foreground)
                .frame(width: StoriesStyle.buttonSize, height: StoriesStyle.buttonSize)
                .background(StoriesStyle.surface, in: RoundedRectangle(cornerRadius: StoriesStyle.buttonRadius))
        }
        .buttonStyle(.plain).disabled(true)
        .accessibilityLabel(label)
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
            ForEach(rows) { StoryRowView(row: $0) }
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
