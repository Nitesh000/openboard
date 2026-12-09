import AppKit
import SwiftUI

// The main window's AppKit side: its traffic lights, and its frame saved without Resume.

/// Shows or hides the window's close, minimize, and zoom buttons.
struct WindowControls: NSViewRepresentable {
    let isHidden: Bool

    func makeNSView(context: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        let hidden = isHidden
        DispatchQueue.main.async {
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                view.window?.standardWindowButton(kind)?.isHidden = hidden
            }
        }
    }
}

/// Keeps the window out of macOS's Resume: AppKit would otherwise photograph the whole window after
/// every state change to save with it (a 19 MB image plus a 19 MB copy each time, which left the app
/// 40 to 80 MB heavier after a while). The window's frame is saved by name instead.
struct MainWindowSetup: NSViewRepresentable {
    final class Probe: NSView {
        private var lights: TrafficLights?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Once per window. (SwiftUI may already have turned `isRestorable` off, so that can't tell.)
            guard let window, lights == nil else { return }
            window.isRestorable = false
            lights = TrafficLights(window: window)
            // Not while AppKit is still adding this view to the window.
            DispatchQueue.main.async { WindowZoom.shared.attach(window) }
            if !Launch.isTest {
                window.setFrameUsingName("Main")
                window.setFrameAutosaveName("Main")
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

/// Sets the close, minimize, and zoom buttons further in from the corner, where macOS's own apps with
/// a toolbar have them, instead of tight in a 28-point title bar. SwiftUI drops a real toolbar from a
/// window with a hidden title bar, so this moves the buttons itself, again whenever AppKit puts them
/// back (a resize, leaving full screen, a change of key window). Full screen keeps AppKit's layout.
@MainActor
final class TrafficLights {
    /// The close button's center, from the window's top left.
    static let center = CGPoint(x: 22, y: 24)
    /// From one button's center to the next.
    static let spacing = 22.0

    private weak var window: NSWindow?
    // Read in deinit to remove them; only touched on the main thread.
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private var isPlacing = false
    private var appearance: NSKeyValueObservation?

    init(window: NSWindow) {
        self.window = window
        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didBecomeMainNotification, NSWindow.didChangeScreenNotification] {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
        }
        // The buttons, and the title bar views around them: a change of light and dark mode (or an
        // inactive app) lays the title bar out again at its own 28-point height without moving the
        // buttons themselves, which left them pressed against the top edge.
        let close = window.standardWindowButton(.closeButton)
        let views = Self.kinds.compactMap { window.standardWindowButton($0) } + [close?.superview, close?.superview?.superview].compactMap { $0 }
        for view in views {
            view.postsFrameChangedNotifications = true
            observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
        }
        appearance = window.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.place() } }
        }
        place()
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private static let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    func place() {
        guard !isPlacing, let window, !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let bar = close.superview, let container = bar.superview
        else { return }
        isPlacing = true
        defer { isPlacing = false }
        // The title bar grows to hold the buttons at their new height, so they stay clickable.
        let height = Self.center.y * 2
        var frame = container.frame
        if frame.height != height {
            frame.size.height = height
            frame.origin.y = window.frame.height - height
            container.frame = frame
        }
        for (index, kind) in Self.kinds.enumerated() {
            guard let button = window.standardWindowButton(kind) else { continue }
            let size = button.frame.size
            let origin = CGPoint(
                x: Self.center.x + Self.spacing * Double(index) - size.width / 2,
                y: bar.isFlipped ? Self.center.y - size.height / 2 : bar.bounds.height - Self.center.y - size.height / 2
            )
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }
}

/// View › Zoom In and Zoom Out (⌘= and ⌘-), like a browser: the whole window draws larger or smaller
/// and lays out for the room that leaves. SwiftUI lays a hosting view out by its frame, so at launch
/// the window's SwiftUI view moves into a container whose coordinates are scaled: the hosting view's
/// frame is the room left at that zoom, and AppKit draws it scaled up or down. AppKit views inside
/// (text fields, the notes editor) scale with it, and clicks land where they look. The move happens
/// once, at launch: leaving the window and coming back runs `onAppear` and restarts `.task`s, which
/// would cut into whatever was being edited if it happened at the first zoom.
@MainActor @Observable
final class WindowZoom {
    static let shared = WindowZoom()
    static let steps: [Double] = [0.75, 0.85, 1, 1.1, 1.25, 1.5, 1.75, 2]

    @ObservationIgnored private weak var window: NSWindow?
    /// Read from the settings once; the menu items observe it.
    private var level: Double = {
        let saved = Launch.defaults.double(forKey: SettingKey.windowZoom)
        return saved > 0 ? saved : 1
    }()

    func attach(_ window: NSWindow) {
        self.window = window
        apply()
    }

    var zoom: Double {
        get { level }
        set {
            level = min(max(newValue, Self.steps.first ?? 1), Self.steps.last ?? 1)
            Launch.defaults.set(level == 1 ? nil : level, forKey: SettingKey.windowZoom)
            apply()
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

    private func apply() {
        guard let window else { return }
        if let container = window.contentView as? ZoomContainer {
            container.zoom = level
            return
        }
        guard let hosting = window.contentView else { return }
        let container = ZoomContainer(frame: hosting.frame)
        window.contentView = container
        container.host(hosting)
        container.zoom = level
    }
}

/// The window's content view once it has been zoomed: holds the SwiftUI view, laid out for its frame
/// divided by `zoom`, and draws it scaled by `zoom`.
final class ZoomContainer: NSView {
    var zoom: Double = 1 {
        didSet { if zoom != oldValue { fit() } }
    }
    private weak var hosted: NSView?

    func host(_ view: NSView) {
        view.autoresizingMask = []
        addSubview(view)
        hosted = view
        fit()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }

    private func fit() {
        let size = NSSize(width: frame.width / zoom, height: frame.height / zoom)
        if bounds.size != size { setBoundsSize(size) }
        hosted?.frame = NSRect(origin: .zero, size: size)
        needsDisplay = true
    }
}
