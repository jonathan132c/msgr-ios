import MsgrDesign
import MsgrStorage
import SwiftUI

private typealias Style = StoryComposerStyle
private typealias Metric = MsgrStoryComposerMetric

/// The 440 pt canvas: the centred text in the story's font on the selected background, Font style and Add link at the
/// top right, and the link chip (or "Use an https link") under the text.
struct StoryComposerCanvas: View {
    let model: StoryComposerModel
    @Binding var draft: String
    let onAddLink: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: Metric.canvasRadius)
                .fill(Style.canvasFill(model.background))
                .accessibilityElement()
                .accessibilityLabel(StoryComposerPresenter.canvasBackground)
                .accessibilityValue(StoryComposerPresenter.backgroundName(model.background))
                .accessibilityIdentifier("story-composer-canvas")
            VStack(spacing: Metric.linkChipTop) {
                TextField(
                    StoryComposerPresenter.canvas,
                    text: $draft,
                    prompt: Text(StoryComposerPresenter.placeholder).foregroundStyle(Style.placeholder),
                    axis: .vertical
                )
                .font(Style.canvasFont(model.font))
                .foregroundStyle(Style.canvasText)
                .tint(Style.canvasText)
                .lineSpacing(Style.canvasLineSpacing)
                .multilineTextAlignment(.center)
                .textFieldStyle(.plain)
                .accessibilityLabel(StoryComposerPresenter.canvas)
                .accessibilityIdentifier("story-composer-text")
                linkLine
            }
            .padding(Metric.canvasPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            tools.padding(Style.toolHitInset)
        }
        .frame(height: Metric.canvasHeight)
        .padding(.horizontal, Metric.canvasSideMargin)
        .padding(.top, Metric.canvasTop)
    }

    @ViewBuilder private var linkLine: some View {
        if let error = model.linkError {
            Text(error)
                .font(Style.chipFont).foregroundStyle(Style.canvasText)
                .padding(.horizontal, Metric.linkChipPadding)
                .frame(minHeight: Metric.linkChipHeight)
                .background(Style.toolFill, in: Capsule())
                .accessibilityIdentifier("story-composer-link-error")
        } else if let link = model.link {
            HStack(spacing: Metric.toolGap) {
                Image(systemName: "link").resizable().scaledToFit()
                    .frame(width: Metric.linkChipTextSize, height: Metric.linkChipTextSize)
                    .accessibilityHidden(true)
                Text(StoryComposerPresenter.linkChip(link)).lineLimit(1).truncationMode(.middle)
            }
            .font(Style.chipFont).foregroundStyle(Style.canvasText)
            .padding(.horizontal, Metric.linkChipPadding)
            .frame(minHeight: Metric.linkChipHeight)
            .background(Style.toolFill, in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(link)
            .accessibilityIdentifier("story-composer-link-chip")
        }
    }

    /// MSGR-11.174-IOS: each 40 pt tool sits in a `toolHitSize` (44 pt) tap frame, the swatches' idiom, with the
    /// inset and gap reduced by the overhang so the visuals keep the artboard's place.
    private var tools: some View {
        HStack(spacing: Style.toolHitGap) {
            Button { model.cycleFont() } label: {
                Text(StoryComposerPresenter.fontGlyph)
                    .font(Style.toolFont).foregroundStyle(Style.canvasText)
                    .frame(width: Metric.toolSize, height: Metric.toolSize)
                    .background(Style.toolFill, in: RoundedRectangle(cornerRadius: Metric.toolRadius))
                    .frame(width: Style.toolHitSize, height: Style.toolHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(StoryComposerPresenter.fontStyle)
            .accessibilityValue(StoryComposerPresenter.fontName(model.font))
            .accessibilityIdentifier("story-composer-font")
            Button(action: onAddLink) {
                Image(systemName: "link").resizable().scaledToFit()
                    .frame(width: Metric.toolIconSize, height: Metric.toolIconSize)
                    .foregroundStyle(Style.canvasText)
                    .frame(width: Metric.toolSize, height: Metric.toolSize)
                    .background(Style.toolFill, in: RoundedRectangle(cornerRadius: Metric.toolRadius))
                    .frame(width: Style.toolHitSize, height: Style.toolHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(StoryComposerPresenter.addLink)
            .accessibilityIdentifier("story-composer-add-link")
        }
    }
}

/// The Background colour radio group: six 32 pt swatches 12 pt apart, the selected one ringed.
struct StoryComposerSwatches: View {
    let model: StoryComposerModel

    var body: some View {
        HStack(spacing: 0) {
            ForEach(StoryComposerPresenter.swatches, id: \.id) { swatch in
                swatchButton(swatch.id, name: swatch.name)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Metric.swatchesTop - (Style.swatchHitSize - Metric.swatchSize) / 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(StoryComposerPresenter.backgrounds)
        .accessibilityIdentifier("story-composer-backgrounds")
    }

    private func swatchButton(_ id: String, name: String) -> some View {
        let selected = model.background == id
        return Button { model.selectBackground(id) } label: {
            RoundedRectangle(cornerRadius: Metric.swatchRadius)
                .fill(Style.canvasFill(id))
                .frame(width: Metric.swatchSize, height: Metric.swatchSize)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: Style.swatchRingRadius)
                            .strokeBorder(Style.accent, lineWidth: Metric.swatchRingWidth)
                            .padding(-Style.swatchRingOutset)
                    }
                }
                .frame(width: Style.swatchHitSize, height: Style.swatchHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("story-composer-background-\(name.lowercased())")
    }
}

/// The Send to card: a radio group of My story / Everyone you have a chat with (the default) and, MSGR-23.15-IOS, one
/// row per group, "<group name>" / "Group story · N members", each under a 1 pt line like the artboard's
/// `border-top`. MSGR-23.16-IOS: one row per custom list, "<list name>" / "Custom list · N people", between My story
/// and the groups (the artboard's My story, Close friends, Tenants Union order), and a closing New custom list row.
struct StoryComposerSendTo: View {
    let model: StoryComposerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(StoryComposerPresenter.sendTo.uppercased())
                .font(Style.cardHeaderFont).tracking(Metric.cardHeaderTracking)
                .foregroundStyle(Style.muted)
                .padding(.horizontal, Metric.cardPadding)
                .padding(.top, Metric.cardHeaderTop).padding(.bottom, Metric.cardHeaderBottom)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("story-composer-send-to")
            separator
            row(StoryComposerPresenter.myStory, subtitle: StoryComposerPresenter.myStorySubtitle, audience: .myStory)
                .accessibilityIdentifier("story-composer-audience-my-story")
            ForEach(model.lists) { list in
                separator
                row(
                    list.name,
                    subtitle: StoryComposerPresenter.listSubtitle(memberCount: list.memberCount),
                    audience: .list(id: list.id)
                )
                .accessibilityIdentifier(StoryComposerPresenter.listIdentifier(list.id))
            }
            ForEach(model.groups) { group in
                separator
                row(
                    group.name,
                    subtitle: StoryComposerPresenter.groupSubtitle(memberCount: group.memberCount),
                    audience: .group(id: group.id)
                )
                .accessibilityIdentifier(StoryComposerPresenter.groupIdentifier(group.id))
            }
            if model.groupsFailed {
                separator
                groupsErrorRow
            }
            separator
            newListRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Style.surface, in: RoundedRectangle(cornerRadius: Metric.cardRadius))
        .clipShape(RoundedRectangle(cornerRadius: Metric.cardRadius))
        .padding(.horizontal, Metric.canvasSideMargin)
        .padding(.top, Metric.cardTop)
    }

    private var separator: some View {
        Rectangle().fill(Style.line).frame(height: Metric.separator).accessibilityHidden(true)
    }

    /// MSGR-11.175-IOS: shown only while the group read failed — a muted "Couldn't load your groups." and a ≥ 44 pt
    /// Retry that reads the groups again, so a failure never looks like having no groups.
    private var groupsErrorRow: some View {
        HStack(spacing: Metric.rowGap) {
            Text(StoryComposerPresenter.groupsUnavailable).font(Style.rowSubtitleFont).foregroundStyle(Style.muted)
                .accessibilityIdentifier("story-composer-groups-error")
            Spacer(minLength: 0)
            Button {
                Task { await model.loadGroups() }
            } label: {
                Text(StoryComposerPresenter.groupsRetry).font(Style.rowTitleFont).foregroundStyle(Style.accent)
                    .frame(minWidth: Metric.rowMinHeight, minHeight: Metric.rowMinHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isLoadingGroups)
            .accessibilityLabel(StoryComposerPresenter.groupsRetry)
            .accessibilityIdentifier("story-composer-groups-retry")
        }
        .padding(.horizontal, Metric.cardPadding)
        .frame(minHeight: Metric.rowMinHeight)
    }

    /// MSGR-23.16-IOS: New custom list, the card's last row in the same row styling, a plus in the radio's place; it
    /// opens the list editor and never changes the selection.
    private var newListRow: some View {
        Button { model.beginNewList() } label: {
            HStack(spacing: Metric.rowGap) {
                Image(systemName: "plus").resizable().scaledToFit()
                    .frame(width: Metric.radioDot, height: Metric.radioDot)
                    .foregroundStyle(Style.accent)
                    .frame(width: Metric.radioSize, height: Metric.radioSize)
                VStack(alignment: .leading, spacing: 0) {
                    Text(StoryComposerPresenter.newList).font(Style.rowTitleFont).foregroundStyle(Style.foreground)
                    Text(StoryComposerPresenter.newListSubtitle).font(Style.rowSubtitleFont)
                        .foregroundStyle(Style.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metric.cardPadding)
            .frame(minHeight: Metric.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(StoryComposerPresenter.newList)
        .accessibilityHint(StoryComposerPresenter.newListSubtitle)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("story-composer-new-list")
    }

    /// One radio row; a tap selects `audience`. MSGR-11.174-IOS review nit ("My story row has the button trait but no
    /// action") declined as already resolved: since MSGR-23.15-IOS / MSGR-23.16-IOS every row, My story included, is
    /// a real radio `Button` whose action is `selectAudience`, so the `.isButton` trait matches what a double-tap does.
    private func row(_ title: String, subtitle: String, audience: StoryAudience) -> some View {
        let selected = model.audience == audience
        return Button { model.selectAudience(audience) } label: {
            HStack(spacing: Metric.rowGap) {
                Circle()
                    .strokeBorder(selected ? Style.accent : Style.lineStrong, lineWidth: Metric.radioBorder)
                    .frame(width: Metric.radioSize, height: Metric.radioSize)
                    .overlay {
                        if selected {
                            Circle().fill(Style.accent).frame(width: Metric.radioDot, height: Metric.radioDot)
                        }
                    }
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Style.rowTitleFont).foregroundStyle(Style.foreground)
                    Text(subtitle).font(Style.rowSubtitleFont).foregroundStyle(Style.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metric.cardPadding)
            .frame(minHeight: Metric.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(subtitle)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
