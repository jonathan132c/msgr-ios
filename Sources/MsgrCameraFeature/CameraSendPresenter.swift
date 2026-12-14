import CoreGraphics

/// Every string the review-and-send screen shows or speaks (MSGR-31.14-IOS, design/msgr/CameraSend.dc.html). Pure, so
/// CameraSendPresenterTests pins each one.
public enum CameraSendPresenter {
    // MARK: Top row and options

    /// Back's label: it discards the capture and returns to the camera (`aria-label="Retake"`).
    public static let backLabel = "Retake"
    public static let closeLabel = "Close camera"
    /// The edit toolbar top right (`role="toolbar" aria-label="Edit"`, MSGR-31.16-IOS).
    public static let editToolbarLabel = "Edit"
    public static let messagePlaceholder = "Add a message…"
    public static let messageLabel = "Message"

    /// The View once option's glyph (`1`) and its accessibility label (`onceLabel`), MSGR-31.15-IOS.
    public static let viewOnceGlyph = "1"

    public static func viewOnceLabel(on: Bool) -> String {
        on ? "View once on" : "View once off"
    }

    /// The HD option's text (`HD`) and its accessibility label (`hdLabel`), MSGR-31.6-IOS.
    public static let hdGlyph = "HD"

    public static func hdLabel(on: Bool) -> String {
        on ? "High quality on" : "High quality off"
    }

    // MARK: Edit tools (MSGR-31.16-IOS)

    /// A tool's accessibility label (`t.label`); its pressed state is the button's selected trait.
    public static func toolLabel(_ tool: CameraEditTool) -> String {
        switch tool {
        case .cropRotate: "Crop and rotate"
        case .draw: "Draw"
        case .addText: "Add text"
        case .blurFaces: "Blur faces"
        }
    }

    /// A tool's glyph on its 44 pt button (`t.glyph`).
    public static func toolGlyph(_ tool: CameraEditTool) -> String {
        switch tool {
        case .cropRotate: "⌗"
        case .draw: "✎"
        case .addText: "Aa"
        case .blurFaces: "◐"
        }
    }

    // MARK: Blur faces (MSGR-31.8-IOS)

    /// The blur layer over the photo while Blur faces is active, its value (the count) and its VoiceOver action, which
    /// adds a centred area because a drag cannot be made without sight.
    public static let blurLayerLabel = "Blur areas"
    public static let blurLayerHint = "Drag across the photo to add a blur area"
    public static let addBlurAreaLabel = "Add blur area"
    /// One area's label by where it came from, and the hint that says how to remove it.
    public static let blurDetectedLabel = "Face blur"
    public static let blurDrawnLabel = "Blur area"
    public static let blurItemHint = "Double-tap to remove"

    /// The layer's value: how many areas the photo carries.
    public static func blurCountValue(_ count: Int) -> String {
        switch count {
        case 0: "No blur areas"
        case 1: "1 blur area"
        default: "\(count) blur areas"
        }
    }

    /// An area's accessibility label.
    public static func blurItemLabel(_ origin: CameraBlurArea.Origin) -> String {
        switch origin {
        case .detected: blurDetectedLabel
        case .drawn: blurDrawnLabel
        }
    }

    /// The status line over the photo while Blur faces is active (`camera-edit-blur-status`): detection still running
    /// (Send is disabled meanwhile), a photo with no face, or a detector that threw. Nil when there is nothing to say —
    /// not started, or faces found (their outlines say it).
    public static func faceDetectionStatus(_ state: CameraFaceDetectionState) -> String? {
        switch state {
        case .idle: nil
        case .detecting: "Finding faces…"
        case let .finished(count): count == 0 ? "No faces found. Drag to blur." : nil
        case .failed: "Couldn't find faces. Drag to blur."
        }
    }

    /// MSGR-31.18-IOS: Add text's entry field, its Done button, and a placed item's hint (its label is its text).
    public static let textFieldLabel = "Text"
    public static let textFieldPlaceholder = "Type your text"
    public static let textDoneLabel = "Done"
    /// MSGR-11.260-IOS: the hint names what VoiceOver can do (swipe to resize, the Move actions), not the gestures.
    public static let textItemHint = "Swipe up or down to resize. Use actions to move."
    public static let textItemMoveLeft = "Move left"
    public static let textItemMoveRight = "Move right"
    public static let textItemMoveUp = "Move up"
    public static let textItemMoveDown = "Move down"

    /// A placed item's size read aloud: its scale as a percentage ("Size 125 %").
    public static func textItemValue(scale: CGFloat) -> String {
        "Size \(Int((scale * 100).rounded())) %"
    }

    /// A crop preset's pill label (also its accessibility label); nil for a free crop, which has no pill.
    public static func cropLabel(_ crop: CameraCrop) -> String? {
        switch crop {
        case .original: "Original"
        case .square: "Square"
        case .fourThree: "4:3"
        case .sixteenNine: "16:9"
        case .free: nil
        }
    }

    /// The rotate button's label: one 90° step clockwise.
    public static let rotateLabel = "Rotate 90 degrees"
    /// The crop frame over the photo while Crop and rotate is active, and its value for a free crop.
    public static let cropAreaLabel = "Crop area"
    public static let cropAreaHint = "Drag across the photo to crop it freely"
    public static let freeCropValue = "Free crop"

    // MARK: Draw (MSGR-31.17-IOS)

    /// Undo stroke's label: it removes the last stroke.
    public static let undoStrokeLabel = "Undo stroke"
    /// The drawing area over the photo while Draw is active.
    public static let drawAreaLabel = "Drawing area"
    public static let drawAreaHint = "Drag across the photo to draw"

    /// A pen width button's label.
    public static func penWidthLabel(_ width: CameraPenWidth) -> String {
        switch width {
        case .thin: "Thin pen"
        case .medium: "Medium pen"
        case .thick: "Thick pen"
        }
    }

    /// A pen colour swatch's label.
    public static func penColorLabel(_ color: CameraPenColor) -> String {
        switch color {
        case .white: "White"
        case .inkBlue: "Blue"
        case .inkPurple: "Purple"
        case .warn1: "Red"
        case .tintGreen: "Green"
        }
    }

    /// The drawing area's value: how many strokes the photo carries.
    public static func strokeCountValue(_ count: Int) -> String {
        switch count {
        case 0: "No strokes"
        case 1: "1 stroke"
        default: "\(count) strokes"
        }
    }

    // MARK: Sheet

    public static let sheetTitle = "Send to"
    /// The sheet note while View once is off.
    public static let locationNote = "Location data is removed"
    /// The sheet note while View once is on (`onceNote`).
    public static let viewOnceNote = "View once: not available for stories"

    /// The sheet note for the View once state.
    public static func note(viewOnce: Bool) -> String {
        viewOnce ? viewOnceNote : locationNote
    }

    public static let searchPlaceholder = "Search chats and contacts"
    public static let myStoryTitle = "My story"
    public static let myStorySubtitle = "Visible for 24 hours"
    /// My story's subtitle while View once is on (the row is greyed out and cannot be picked).
    public static let myStoryViewOnceSubtitle = "Not available for view-once"

    /// My story's subtitle for the View once state.
    public static func myStoryRowSubtitle(viewOnce: Bool) -> String {
        viewOnce ? myStoryViewOnceSubtitle : myStorySubtitle
    }

    /// My story's avatar initials (`'ME'`).
    public static let myStoryInitials = "ME"
    public static let chatSubtitle = "Chat"

    /// MSGR-11.223-IOS: shown under My story while the chats could not be read, so a failed read never looks like
    /// having no chats; Retry reads them again.
    public static let recipientsUnavailable = "Couldn't load your chats."
    public static let recipientsRetry = "Retry"

    /// A group row's subtitle, "Group · 248 members".
    public static func groupSubtitle(members: Int) -> String {
        members == 1 ? "Group · 1 member" : "Group · \(members) members"
    }

    /// A recipient row's subtitle.
    public static func subtitle(for recipient: CameraSendRecipient) -> String {
        recipient.groupMembers.map(groupSubtitle(members:)) ?? chatSubtitle
    }

    /// The Send button: "Choose who to send to" with nobody picked, "Send to N" otherwise (also its label).
    public static func sendLabel(count: Int) -> String {
        count == 0 ? "Choose who to send to" : "Send to \(count)"
    }

    /// MSGR-31.10-IOS: the Send button of a review opened from a conversation (no Send to sheet, one fixed chat).
    public static let sendOnlyLabel = "Send"

    // MARK: Discard

    /// Close / swipe down with an unsent capture asks this once.
    public static func discardTitle(kind: CameraCaptureKind) -> String {
        switch kind {
        case .photo: "Discard photo?"
        case .video: "Discard video?"
        }
    }

    public static let discard = "Discard"
    public static let keepEditing = "Keep editing"

    // MARK: Capture

    public static func captureLabel(kind: CameraCaptureKind) -> String {
        switch kind {
        case .photo: "Captured photo"
        case .video: "Captured video"
        }
    }

    /// The clip's accessibility value: it always plays muted, in a loop.
    public static let videoPlaybackValue = "muted, looping"
}
