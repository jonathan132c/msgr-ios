import SwiftUI

/// One avatar tint: the tile `background` and the initials / icon `foreground` drawn on it. Values live only in
/// `MsgrColor.avatarTints` (Tokens.swift); moved here only for that file's length limit.
public struct MsgrAvatarTint: Sendable {
    public let background: Color
    public let foreground: Color

    public init(background: Color, foreground: Color) {
        self.background = background
        self.foreground = foreground
    }
}
