import CoreGraphics

/// The app-owned confirmation card's sizes (`MsgrPressActions.swift`, MSGR-27.1-IOS). They live beside Tokens.swift
/// only to keep that file within the length limit.
public extension MsgrMetric {
    /// Width cap for confirmation cards on wide screens.
    static let dialogMaximumWidth: CGFloat = 360
    /// Vertical separation between confirmation content and its actions.
    static let dialogSpacing: CGFloat = 8
}
