import CoreGraphics
@testable import MsgrConversationFeature
import MsgrCore
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-33.17-IOS AC5: the screenshot-requirement system rows (an untyped `.system` row with the part 6 body) present
/// and draw exactly like the disappearing-messages row — centred and muted — at the iPad (421 / 606 pt column) and
/// iPhone Duo (466 pt) widths, under both chromes. Layout is decided by width and chrome only, never the device, so
/// the widths and the two `ConversationChrome` values model every surface.
@MainActor
final class ScreenshotRequirementRowTests: XCTestCase {
    private static let bodies = [
        ScreenshotRequirementText.localChange(required: true),
        ScreenshotRequirementText.localChange(required: false),
        ScreenshotRequirementText.remoteChange(name: "Mara", required: true),
        ScreenshotRequirementText.remoteChange(name: "Mara", required: false),
        ScreenshotRequirementText.groupChange(required: true),
        ScreenshotRequirementText.groupChange(required: false),
    ]

    private let presenter = ConversationPresenter(
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_GB"),
        tintCount: 5
    )

    private let model = ConversationModel(
        conversationID: ConversationFixture.conversationID,
        makeStore: { () throws(MsgrStorageError) -> MessageStore in throw .databaseMissing },
        messaging: RecordingMessaging()
    )

    private func message(_ body: String, _ direction: MessageDirection) -> ConversationMessage {
        ConversationMessage(
            id: "row", direction: direction, kind: .system, systemType: nil,
            timestamp: 50_520_000, body: body, status: nil, quote: nil
        )
    }

    private func row(_ body: String, _ direction: MessageDirection = .incoming) -> ConversationRow {
        presenter.row(for: message(body, direction), peerName: "Mara")
    }

    func testEachPartSixRowPresentsLikeTheTimerRow() {
        let timer = row("You set disappearing messages to 1 week", .outgoing)
        for body in Self.bodies {
            for direction in [MessageDirection.incoming, .outgoing] {
                let presented = row(body, direction)
                XCTAssertEqual(presented.kind, .system, body)
                XCTAssertEqual(presented.text, body)
                XCTAssertEqual(presented.caption, timer.caption)
                XCTAssertNil(presented.action, "a policy row offers no button")
                XCTAssertNil(presented.missedCall)
                XCTAssertFalse(presented.isSafetyNumberChange)
                XCTAssertFalse(presented.isQuotable, "a system row is never quotable")
            }
        }
    }

    func testEachRowDrawsCentredAndMutedAtEveryWidthAndChrome() throws {
        let muted = try Raster.token(MsgrColor.muted)
        for chrome in [ConversationChrome.screen, ConversationChrome.column(chatInfo: nil)] {
            for width in [421.0, 466.0, 606.0] {
                let timer = try Raster(row("You set disappearing messages to 1 week", .outgoing), width, chrome, model)
                // The timer row is the reference: its own ink is centred and muted by the same measure.
                XCTAssertEqual(try timer.inkBounds().midX / Raster.scale, width / 2, accuracy: 2, "timer \(width)")
                XCTAssertLessThanOrEqual(timer.strongestInk().distance(to: muted), 40, "timer \(width)")
                for body in Self.bodies {
                    let image = try Raster(row(body), width, chrome, model)
                    let label = "\(chrome.layout) \(width) pt \(body)"
                    let ink = try image.inkBounds()
                    XCTAssertEqual(
                        ink.midX / Raster.scale, width / 2, accuracy: 2, "\(label): the row is not centred"
                    )
                    XCTAssertLessThanOrEqual(
                        image.strongestInk().distance(to: muted), 40, "\(label): the ink is not the muted token"
                    )
                }
            }
        }
    }
}

/// A light-scheme sRGB raster of a `MessageBubbleView` system row at a given width and chrome.
private struct Raster {
    static let scale: CGFloat = 2
    typealias Pixel = SIMD3<Int>
    let width: Int
    let height: Int
    let bytes: [UInt8]

    @MainActor
    init(_ row: ConversationRow, _ points: CGFloat, _ chrome: ConversationChrome, _ model: ConversationModel) throws {
        try self.init(
            MessageBubbleView(row: row, model: model, onQuote: {})
                .environment(\.conversationChrome, chrome)
                .frame(width: points)
        )
    }

    @MainActor
    init(_ view: some View) throws {
        let renderer = ImageRenderer(content: view.background(ConversationStyle.screenBackground)
            .environment(\.colorScheme, .light)
            .environment(\.displayScale, Self.scale)
            .environment(\.dynamicTypeSize, .large)
            .environment(\.layoutDirection, .leftToRight))
        renderer.scale = Self.scale
        let image = try XCTUnwrap(renderer.cgImage)
        let width = image.width, height = image.height
        self.width = width
        self.height = height
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        bytes = Array(UnsafeBufferPointer(start: data, count: width * height * 4))
    }

    @MainActor
    static func token(_ color: Color) throws -> Pixel {
        try Raster(Rectangle().fill(color).frame(width: 1, height: 1)).pixel(0, 0)
    }

    func pixel(_ x: Int, _ y: Int) -> Pixel {
        let index = 4 * (y * width + x)
        return Pixel(Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2]))
    }

    /// Every pixel that differs from the corner's backdrop.
    func inkBounds() throws -> CGRect {
        let backdrop = pixel(0, 0)
        var rect = CGRect.null
        for y in 0 ..< height {
            for x in 0 ..< width where pixel(x, y).distance(to: backdrop) > 8 {
                rect = rect.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return try XCTUnwrap(rect.isNull ? nil : rect, "no ink drawn")
    }

    /// The ink pixel furthest from the backdrop: a glyph stem at full coverage.
    func strongestInk() -> Pixel {
        let backdrop = pixel(0, 0)
        var best = backdrop
        for y in 0 ..< height {
            for x in 0 ..< width where pixel(x, y).distance(to: backdrop) > best.distance(to: backdrop) {
                best = pixel(x, y)
            }
        }
        return best
    }
}

private extension SIMD3<Int> {
    func distance(to other: Self) -> Int {
        Swift.max(abs(x - other.x), abs(y - other.y), abs(z - other.z))
    }
}
