import AppKit
import CoreText
import LibSignalClient
@testable import MsgrChatsFeature
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

@MainActor
final class VerifiedBadgeSnapshotTests: XCTestCase {
    func testChatAvatarInBothThemes() throws {
        for scheme in [ColorScheme.light, .dark] {
            let plain = try renderRow(verified: false, scheme: scheme)
            let marked = try renderRow(verified: true, scheme: scheme)
            try BadgeSnapshot.save(plain, as: "chat-unverified-\(scheme)")
            try BadgeSnapshot.save(marked, as: "chat-verified-\(scheme)")
            // Main.dc.html: 48 pt tile at (20, 10), 18 pt badge extending 5 pt past both edges.
            let reference = try BadgeSnapshot.referenceSeal()
            let expected = try AccentRender.draw(
                rowView(entry(verified: false)).overlay(alignment: .topLeading) {
                    reference.frame(width: 18, height: 18).offset(x: 55, y: 45)
                }, size: CGSize(width: 390, height: 68), scheme: scheme
            )
            let corner = CGRect(x: 54, y: 44, width: 20, height: 20)
            try BadgeSnapshot.saveCrop(marked, bounds: corner, as: "chat-verified-\(scheme)-corner")
            try BadgeSnapshot.saveCrop(plain, bounds: corner, as: "chat-unverified-\(scheme)-corner")
            try BadgeSnapshot.compare(marked, with: expected, in: corner)
            try BadgeSnapshot.assertAvatarPaints(marked, reference: expected, plain: plain, scheme: scheme)
            try AccentRender.assertSample(
                plain.rgb(at: CGPoint(x: 70, y: 54)),
                is: MsgrColor.background,
                scheme,
                "unverified corner"
            )
        }
    }

    func testFullyVerifiedRosterAndNoteToSelfHaveNoBadge() throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let store = ConversationStore(database: fixture.database)
        try store.ensureNoteToSelf()
        let peers = ["27336961-6273-4ea6-b588-f67a8f80fcc8", "cc48cc17-fe89-4755-8777-1b27a0cf970a"]
        for peer in peers {
            try store.openOrCreateDirectConversation(aci: peer, knownContactName: "Contact")
            try fixture.seedBadgeIdentity(aci: peer)
        }
        let group = GroupRecord(
            id: UUID().uuidString.lowercased(),
            key: Data(repeating: 1, count: 32),
            revision: 1,
            name: "Friends",
            members: peers.map { GroupMember(aci: $0, role: .member) },
            senderKeyDistributed: true
        )
        try GroupStore(database: fixture.database).save(group, conversationID: "friends")
        let before = try store.snapshot(ChatListQuery()).entries
        for peer in peers {
            try fixture.setBadgeVerified(true, aci: peer)
        }
        let after = try store.snapshot(ChatListQuery()).entries
        XCTAssertEqual(after.filter(\.isVerified).count, peers.count)
        XCTAssertTrue(after.contains { $0.kind == .group })
        XCTAssertTrue(after.contains { $0.kind == .noteToSelf })
        for entry in after {
            let render = try AccentRender.draw(rowView(entry), size: CGSize(width: 390, height: 68), scheme: .light)
            try BadgeSnapshot.save(render, as: "roster-\(entry.kind.rawValue)-\(entry.id)")
            XCTAssertEqual(entry.isVerified, entry.kind == .direct)
            if entry.kind != .direct {
                try AccentRender.assertSample(
                    render.rgb(at: CGPoint(x: 70, y: 54)),
                    is: MsgrColor.background,
                    .light,
                    "plain group or self avatar"
                )
            }
            let original = try XCTUnwrap(before.first { $0.id == entry.id })
            let reference = try BadgeSnapshot.referenceSeal()
            let expected = try AccentRender.draw(rowView(original).overlay(alignment: .topLeading) {
                if entry.kind == .direct {
                    reference.frame(width: 18, height: 18).offset(x: 55, y: 45)
                }
            }, size: CGSize(width: 390, height: 68), scheme: .light)
            try BadgeSnapshot.compare(render, with: expected, in: CGRect(x: 54, y: 44, width: 20, height: 20))
        }
    }

    func testVerifiedHeaderAndProfileUseNameLineHeight() async throws {
        let fonts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/Fonts")
        var registeredFonts: [URL] = []
        defer {
            for url in registeredFonts {
                CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        for face in [MsgrFont.bodySemiBold, MsgrFont.displayBold] where NSFont(name: face, size: 16) == nil {
            let url = fonts.appendingPathComponent("\(face).ttf")
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) {
                registeredFonts.append(url)
            }
            _ = try XCTUnwrap(NSFont(name: face, size: 16), "bundled name font \(face)")
        }
        try await checkVerifiedNameSurfaces()
    }

    private func checkVerifiedNameSurfaces() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let db = fixture.database
        let peer = "27336961-6273-4ea6-b588-f67a8f80fcc8"
        let id = try ConversationStore(database: db).openOrCreateDirectConversation(aci: peer, knownContactName: "Mara")
        try fixture.seedBadgeIdentity(aci: peer)
        for verified in [false, true] {
            try fixture.setBadgeVerified(verified, aci: peer)
            let conversation = ConversationModel(
                conversationID: id,
                makeStore: { MessageStore(database: db) },
                messaging: NoopConversationMessaging()
            )
            defer { conversation.stop() }
            conversation.start()
            _ = try await eventually("Mara header verified = \(verified)") {
                conversation.header.name == "Mara" && conversation.header.isVerified == verified ? true : nil
            }
            let profile = conversation.makeContactProfileModel()
            for typeSize in [DynamicTypeSize.large, .accessibility1] {
                try checkNameBadge(
                    ConversationHeader(content: conversation.header, onBack: {}),
                    name: "header",
                    font: ConversationStyle.nameFont,
                    typeSize: typeSize,
                    verified: verified
                )
                try checkNameBadge(
                    ContactProfileView(model: profile, onBack: {}),
                    name: "profile",
                    font: ContactProfileStyle.nameFont,
                    typeSize: typeSize,
                    verified: verified
                )
            }
        }
    }

    private func checkNameBadge(
        _ view: some View,
        name: String,
        font: Font,
        typeSize: DynamicTypeSize,
        verified: Bool
    ) throws {
        let dimensions = CGSize(width: 600, height: name == "header" ? 70 : 780)
        let render = try AccentRender.draw(view.dynamicTypeSize(typeSize), size: dimensions, scheme: .light)
        try BadgeSnapshot.save(render, as: "\(name)-\(typeSize)-\(verified)")
        let nameTop = ContactProfileStyle.headerHeight + ContactProfileStyle.avatarSize + ContactProfileStyle.heroGap
        let header = name == "header"
        let tracking = header ? 0 : ContactProfileStyle.nameTracking
        let measure = AccentRender.fittingSize(Text("Mara").font(font).tracking(tracking).dynamicTypeSize(typeSize))
        let region = header ? CGRect(x: 115, y: 0, width: 240, height: 60)
            : CGRect(x: 300, y: nameTop, width: 110, height: measure.height + 1)
        let fill = try render.accentFillBounds(in: region)
        guard verified else {
            XCTAssertNil(fill, "\(name) unverified name line")
            return
        }
        let bounds = try XCTUnwrap(fill, "\(name) verified name line")
        let line = measure.height
        let nameStart = ConversationStyle.headerInset + ConversationStyle.minHitTarget
            + 2 * ConversationStyle.headerGap + ConversationStyle.avatarSize
        let gap = header ? ConversationStyle.titleGap : ContactProfileStyle.titleGap
        let sealLeft = header ? nameStart + measure.width + gap : (dimensions.width + measure.width + gap - line) / 2
        let pixel = dimensions.width / CGFloat(render.bitmap.pixelsWide)
        let origin = CGPoint(x: sealLeft, y: bounds.midY - line / 2)
        let reference = try BadgeSnapshot.referenceSeal().frame(width: line, height: line).offset(
            x: origin.x,
            y: origin.y
        )
        let expected = try AccentRender.draw(reference, size: dimensions, scheme: .light)
        let expectedBounds = try XCTUnwrap(expected.accentFillBounds(in: region))
        XCTAssertEqual(bounds.midX, expectedBounds.midX, accuracy: pixel, "\(name) badge beside the name")
        let side = AccentRender.fittingSize(MsgrVerifiedBadge.besideName(font: font).dynamicTypeSize(typeSize)).height
        XCTAssertEqual(side, line, accuracy: pixel, "\(name) seal side is the name line height (\(typeSize))")
        // Two pixels: the fade's antialiased top and bottom rows fall either side of the edge cut depending on the
        // host's rasterizer (hosted CI drops both: fill 27 vs 28 with line and side both 31); a seal off the
        // line height misses by the line itself (21 header vs 31 profile), far outside this.
        XCTAssertEqual(
            bounds.height, expectedBounds.height, accuracy: 2 * pixel,
            "\(name) badge at the name line height (\(typeSize): line \(line), seal side \(side), "
                + "fill \(bounds), reference \(expectedBounds))"
        )
        let crop = CGRect(origin: origin, size: CGSize(width: line, height: line))
        try BadgeSnapshot.saveCrop(render, bounds: crop, as: "\(name)-\(typeSize)-badge")
        try BadgeSnapshot.compare(render, with: expected, in: crop)
    }

    private func renderRow(verified: Bool, scheme: ColorScheme) throws -> AccentRender {
        try AccentRender.draw(rowView(entry(verified: verified)), size: CGSize(width: 390, height: 68), scheme: scheme)
    }

    private func entry(verified: Bool) -> ChatListEntry {
        ChatListEntry(
            id: "mara",
            kind: .direct,
            title: "Mara Okafor",
            unreadCount: 2,
            pinned: false,
            folderID: nil,
            lastMessageAt: 14 * 3_600_000 + 6 * 60000,
            latestBody: "Call me",
            draft: nil,
            isVerified: verified
        )
    }

    private func rowView(_ entry: ChatListEntry) -> some View {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        let presenter = ChatRowPresenter(
            now: Date(timeIntervalSince1970: 14 * 3600 + 10 * 60),
            calendar: calendar,
            locale: Locale(identifier: "en_US_POSIX")
        )
        return ConversationRowView(row: presenter.row(for: entry), folders: [], onOpen: {}, onAssign: { _ in })
    }
}

extension ShellFixture {
    func seedBadgeIdentity(aci: String, deviceID: UInt32 = 1) throws {
        let store = MsgrSignalProtocolStore(database: database, keychain: keychain)
        _ = try store.saveIdentity(
            IdentityKeyPair.generate().identityKey,
            for: ProtocolAddress(name: aci, deviceId: deviceID),
            context: NullContext()
        )
    }

    func setBadgeVerified(_ verified: Bool, aci: String) throws {
        try MsgrSignalProtocolStore(database: database, keychain: keychain).setVerified(verified, forName: aci)
    }
}
