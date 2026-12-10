import AppKit
import SwiftUI

/// View › Zoom In and Zoom Out (⌘= and ⌘-): every font in the main window is set at the zoom, so text
/// and symbols grow or shrink and the layout reflows around them, drawn sharp at their real size.
/// Spacing stays as it is, like larger text in Mail or Notes.
///
/// Scaling the window's drawing instead (laying the SwiftUI view out smaller and stretching it) blurred
/// text, which was drawn at the small size and then enlarged, and threw clicks and hover off, as
/// SwiftUI's hit testing didn't follow the stretched coordinates. macOS has no Dynamic Type, so the
/// app's own fonts go through `Font.zoomed`, `Font.zoomedSystem`, and `NSFont.zoomed`; views that read
/// them redraw when the zoom changes, since reading `zoom` is observed.
@MainActor @Observable
final class WindowZoom {
    static let shared = WindowZoom()
    static let steps: [Double] = [0.8, 0.9, 1, 1.1, 1.2, 1.35, 1.5]

    /// Read from the settings once; saved again on every change.
    private var level: Double = {
        let saved = Launch.defaults.double(forKey: SettingKey.windowZoom)
        return saved > 0 ? min(max(saved, steps.first ?? 1), steps.last ?? 1) : 1
    }()

    var zoom: Double {
        get { level }
        set {
            level = min(max(newValue, Self.steps.first ?? 1), Self.steps.last ?? 1)
            Launch.defaults.set(level == 1 ? nil : level, forKey: SettingKey.windowZoom)
        }
    }

    var canZoomIn: Bool { zoom < (Self.steps.last ?? 1) - 0.001 }
    var canZoomOut: Bool { zoom > (Self.steps.first ?? 1) + 0.001 }

    func zoomIn() {
        zoom = Self.steps.first { $0 > zoom + 0.001 } ?? zoom
    }

    func zoomOut() {
        zoom = Self.steps.last { $0 < zoom - 0.001 } ?? zoom
    }

    func reset() {
        zoom = 1
    }

    /// The point size macOS gives a text style at actual size.
    static func points(of style: Font.TextStyle) -> CGFloat {
        let native: NSFont.TextStyle = switch style {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
        return NSFont.preferredFont(forTextStyle: native).pointSize
    }
}

extension Font {
    /// A text style at the window zoom: the system's own style at actual size, the same size scaled
    /// otherwise.
    @MainActor static func zoomed(_ style: Font.TextStyle) -> Font {
        let zoom = WindowZoom.shared.zoom
        guard zoom != 1 else { return .system(style) }
        let size = WindowZoom.points(of: style) * zoom
        return style == .headline ? .system(size: size, weight: .bold) : .system(size: size)
    }

    /// `Font.system(size:weight:design:)` at the window zoom.
    @MainActor static func zoomedSystem(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> Font {
        .system(size: size * WindowZoom.shared.zoom, weight: weight, design: design)
    }
}

extension NSFont {
    /// This font at the window zoom, for AppKit text (the notes editor, plain text fields).
    @MainActor func zoomed(by zoom: Double = WindowZoom.shared.zoom) -> NSFont {
        zoom == 1 ? self : withSize(pointSize * zoom)
    }
}
