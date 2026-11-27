import Foundation
@testable import MsgrAppShell
@testable import MsgrChatsFeature
@testable import MsgrConversationFeature
import MsgrDesign
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// MSGR-27.7-IOS AC4 / AC5, in BOTH themes and in the rendered pixels (`AccentRender`): an icon on the fade (the
/// New message FAB's pencil) and the switch knob are `onAccent` on an `accent1` → `accent2` fill; every switch in the
/// on state — the shared `MsgrAccentSwitchStyle` the Safety number, attachment preview, Group info and New group
/// switches draw — fills its track with the fade, and its off track is no accent at all; and what stays the FLAT
/// accent — the My story ring, the active tab's tint, a focused field's outline (the sheet's stroke) — draws as
/// one flat swatch of `accent`, never the fade. Expected colours are the tokens as the same pipeline draws them.
@MainActor
final class AccentOnFadeRenderTests: XCTestCase {
    private static let schemes: [ColorScheme] = [.light, .dark]
    /// Per-channel tolerance on a sampled fill or glyph core (colour conversion and antialiasing).
    private static let tolerance = 0.06

    // MARK: Icons on the fade

    func testTheNewMessageButtonFadesUnderAnOnAccentPencil() throws {
        let size = CGSize(width: 390, height: 844)
        for scheme in Self.schemes {
            let render = try AccentRender.draw(ChatListView(model: nil), size: size, scheme: scheme)
            let region = CGRect(x: size.width - 140, y: size.height - 160, width: 140, height: 160)
            let fab = try XCTUnwrap(render.fillBounds(in: region), "no New message button drawn (\(scheme))")
            try assertFade(render, fill: fab, at: [
                Self.corner(of: fab, radius: ChatListStyle.fabCornerRadius, topLeading: true),
                Self.corner(of: fab, radius: ChatListStyle.fabCornerRadius, topLeading: false),
            ], "New message button", scheme)
            // The pencil's darkest core, in the middle of the fill, clear of its rounded corners.
            let core = fab.insetBy(dx: fab.width / 4, dy: fab.height / 4)
            try assertSample(render.darkest(in: core), is: MsgrColor.onAccent, scheme, "FAB pencil")
        }
    }

    // MARK: Switches

    func testTheSharedSwitchFadesItsOnTrackUnderAnOnAccentKnob() throws {
        for scheme in Self.schemes {
            let render = try AccentRender.draw(Self.switchRow(isOn: true), size: Self.switchSize, scheme: scheme)
            let track = try XCTUnwrap(render.fillBounds(in: Self.switchRegion), "no on track drawn (\(scheme))")
            XCTAssertEqual(track.width, MsgrMetric.systemSwitchWidth, accuracy: 1.5, "track width (\(scheme))")
            XCTAssertEqual(track.height, MsgrMetric.systemSwitchHeight, accuracy: 1.5, "track height (\(scheme))")
            // The leading top corner and the bottom middle: both on the track, clear of the trailing knob.
            let inset = track.height / 2 * (1 - 1 / 2.squareRoot()) + 1.5
            try assertFade(render, fill: track, at: [
                CGPoint(x: track.minX + inset, y: track.minY + inset),
                CGPoint(x: track.midX, y: track.maxY - 3),
            ], "switch track", scheme)
            let knob = CGPoint(
                x: track.maxX - MsgrMetric.systemSwitchKnobInset - MsgrMetric.systemSwitchKnobSize / 2, y: track.midY
            )
            try assertSample(render.rgb(at: knob), is: MsgrColor.onAccent, scheme, "switch knob")
        }
    }

    func testTheSharedSwitchOffTrackIsNoAccent() throws {
        for scheme in Self.schemes {
            let render = try AccentRender.draw(Self.switchRow(isOn: false), size: Self.switchSize, scheme: scheme)
            XCTAssertNil(render.fillBounds(in: Self.switchRegion), "the off switch draws an accent fill (\(scheme))")
        }
    }

    func testEverySystemSwitchSurfaceUsesTheSharedFadeSwitch() {
        // The four screens' style constants are the shared style, whose on track is the fade (compared with `==`).
        XCTAssertEqual(MsgrAccentSwitchStyle.onTrack, MsgrColor.accentFade)
        XCTAssertEqual(MsgrAccentSwitchStyle.onKnob, MsgrColor.onAccent)
        XCTAssertTrue(type(of: SafetyNumberStyle.toggleStyle) == MsgrAccentSwitchStyle.self)
        XCTAssertTrue(type(of: ConversationStyle.switchStyle) == MsgrAccentSwitchStyle.self)
        XCTAssertTrue(type(of: GroupInfoStyle.switchStyle) == MsgrAccentSwitchStyle.self)
        XCTAssertTrue(type(of: ChatListStyle.switchStyle) == MsgrAccentSwitchStyle.self)
    }

    // MARK: What stays the flat accent

    func testTheMyStoryRingIsTheFlatAccentInBothThemes() throws {
        let story = OwnStory(
            id: "s", kind: .text, body: "First story", background: "#1F5F8B", font: "display",
            timestamp: 1, expiresAt: 2
        )
        // The 56 pt tile's centre (48, 52); the ring's stroke middle 26.75 pt out, around the right half.
        let points = stride(from: -80.0, through: 80.0, by: 10.0).map { degrees in
            let radians = degrees * .pi / 180
            return CGPoint(x: 48 + 26.75 * cos(radians), y: 52 - 26.75 * sin(radians))
        }
        let size = CGSize(width: 390, height: 100)
        for scheme in Self.schemes {
            let card = MyStoryCard(initials: "RO", story: story).frame(width: size.width, alignment: .top)
            let render = try AccentRender.draw(card, size: size, scheme: scheme)
            let flat = try AccentRender.swatch(StoriesStyle.activeRing, scheme)
            let onRing = points.filter { render.rgb(at: $0).map { $0.distance(to: flat) < Self.tolerance } ?? false }
            XCTAssertGreaterThanOrEqual(
                onRing.count, points.count * 8 / 10, "the My story ring is not the flat accent in \(scheme)"
            )
        }
    }

    func testTheActiveTabTintIsTheFlatAccentInBothThemes() throws {
        let tab = Image(systemName: MsgrTab.chats.systemImage)
            .resizable()
            .scaledToFit()
            .frame(width: 40, height: 40)
            .foregroundStyle(.tint)
            .padding(10)
            .tint(MainTabView.selectedTabTint)
        for scheme in Self.schemes {
            let render = try AccentRender.draw(tab, size: CGSize(width: 60, height: 60), scheme: scheme)
            let glyph = render.mostSaturated(in: CGRect(x: 0, y: 0, width: 60, height: 60))
            try assertSample(glyph, is: MsgrColor.accent, scheme, "active tab")
        }
    }

    func testAFocusedFieldOutlineIsTheFlatAccentInBothThemes() throws {
        let field = ContactProfileView.cardShape
            .stroke(
                ContactProfileStyle.fieldBorder(isFocused: true),
                lineWidth: ContactProfileStyle.fieldBorderWidth(isFocused: true)
            )
            .frame(width: 240, height: 52)
            .padding(10)
        for scheme in Self.schemes {
            let render = try AccentRender.draw(field, size: CGSize(width: 260, height: 72), scheme: scheme)
            // Along the top edge, away from the rounded corners: every sample is the one flat accent.
            let flat = try AccentRender.swatch(MsgrColor.accent, scheme)
            for x in stride(from: 60.0, through: 200.0, by: 35.0) {
                let sample = try XCTUnwrap(render.rgb(at: CGPoint(x: x, y: 10)), "no outline (\(scheme))")
                XCTAssertLessThan(
                    sample.distance(to: flat), Self.tolerance, "focus outline at x \(x) in \(scheme): \(sample)"
                )
            }
        }
    }

    // MARK: Fixtures

    private static let switchSize = CGSize(width: 390, height: 60)
    /// The trailing quarter of the row: the track, clear of the label.
    private static let switchRegion = CGRect(x: 280, y: 0, width: 110, height: 60)

    private static func switchRow(isOn: Bool) -> some View {
        Toggle("View once", isOn: .constant(isOn))
            .toggleStyle(MsgrAccentSwitchStyle())
            .padding(.horizontal, MsgrMetric.screenPadding)
            .frame(width: switchSize.width, height: switchSize.height)
    }

    /// Just inside `fill`'s top-leading (or bottom-trailing) corner of `radius`, on the diagonal.
    private static func corner(of fill: CGRect, radius: CGFloat, topLeading: Bool) -> CGPoint {
        let inset = radius * (1 - 1 / 2.squareRoot()) + 1.5
        return topLeading
            ? CGPoint(x: fill.minX + inset, y: fill.minY + inset)
            : CGPoint(x: fill.maxX - inset, y: fill.maxY - inset)
    }

    // MARK: Assertions

    /// At each point, the 135° fade's colour there — a linear gradient from `fill`'s top-leading to its bottom-trailing
    /// corner reaches (x, y) at (x·w + y·h) / (w² + h²) of the way — and the points, given in that order, move away
    /// from `accent1`: a flat fill fails both.
    private func assertFade(
        _ render: AccentRender,
        fill: CGRect,
        at points: [CGPoint],
        _ what: String,
        _ scheme: ColorScheme,
        line: UInt = #line
    ) throws {
        let accent1 = try AccentRender.swatch(MsgrColor.accent1, scheme)
        let accent2 = try AccentRender.swatch(MsgrColor.accent2, scheme)
        let squared = fill.width * fill.width + fill.height * fill.height
        var previous: Double?
        for point in points {
            let local = CGPoint(x: point.x - fill.minX, y: point.y - fill.minY)
            let share = Double((local.x * fill.width + local.y * fill.height) / squared)
            let sample = try XCTUnwrap(render.rgb(at: point), "\(what): nothing at \(point)", line: line)
            let expected = accent1.mixed(with: accent2, share: share)
            XCTAssertLessThan(
                sample.distance(to: expected), Self.tolerance,
                "\(what) in \(scheme) at \(point): \(sample), want ~\(expected)", line: line
            )
            let fromStart = sample.distance(to: accent1)
            if let previous {
                XCTAssertGreaterThan(fromStart, previous, "\(what) in \(scheme): flat, not a fade", line: line)
            }
            previous = fromStart
        }
    }

    private func assertSample(
        _ sample: SampledColor?,
        is token: Color,
        _ scheme: ColorScheme,
        _ what: String,
        line: UInt = #line
    ) throws {
        let sample = try XCTUnwrap(sample, "\(what): nothing drawn", line: line)
        let expected = try AccentRender.swatch(token, scheme)
        XCTAssertLessThan(
            sample.distance(to: expected), Self.tolerance, "\(what) in \(scheme): \(sample), want \(expected)",
            line: line
        )
    }
}
