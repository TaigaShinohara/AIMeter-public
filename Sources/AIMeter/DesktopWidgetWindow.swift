import SwiftUI
import AppKit

// MARK: - Window Accessor for Reliable Floating Window Configuration
final class FirstMouseHostingHelperView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

func isDesktopWidgetWindow(_ window: NSWindow) -> Bool {
    window.identifier?.rawValue.contains("desktop-widget") == true
        || window.title == "AIMeter"
        || window.title == "AI Meter Widget"
}

func closeDesktopWidgetWindow(monitor: UsageMonitor? = nil) {
    DispatchQueue.main.async {
        for window in NSApp.windows where isDesktopWidgetWindow(window) {
            window.close()
        }
        monitor?.isDesktopWidgetOpen = false
    }
}

func miniaturizeDesktopWidgetWindow(monitor: UsageMonitor? = nil) {
    DispatchQueue.main.async {
        for window in NSApp.windows where isDesktopWidgetWindow(window) {
            window.miniaturize(nil)
        }
        monitor?.isDesktopWidgetOpen = false
    }
}

func openOrRestoreDesktopWidgetWindow(monitor: UsageMonitor? = nil, openWindow: @escaping (String) -> Void) {
    DispatchQueue.main.async {
        var found = false
        for window in NSApp.windows where isDesktopWidgetWindow(window) {
            found = true
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        if !found {
            openWindow("desktop-widget")
        }
        monitor?.isDesktopWidgetOpen = true
    }
}

struct DesktopWidgetWindowAccessor: NSViewRepresentable {
    var allowBackgroundDrag: Bool = true
    var isPinned: Bool = true
    var onVisibilityChange: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = FirstMouseHostingHelperView()
        DispatchQueue.main.async {
            if let window = view.window {
                Self.configure(window: window, allowBackgroundDrag: allowBackgroundDrag, isPinned: isPinned)
                onVisibilityChange?(window.isVisible && !window.isMiniaturized)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                Self.configure(window: window, allowBackgroundDrag: allowBackgroundDrag, isPinned: isPinned)
                onVisibilityChange?(window.isVisible && !window.isMiniaturized)
            }
        }
    }

    static func configure(window: NSWindow, allowBackgroundDrag: Bool, isPinned: Bool) {
        makeWindowSeeThrough(window)
        window.level = isPinned ? .floating : .normal
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = allowBackgroundDrag
        window.setFrameAutosaveName("AIMeterDesktopWidgetFrame")
        if !allowBackgroundDrag {
            NSApplication.shared.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }
}

func openSettingsWindow(openWindow: OpenWindowAction) {
    NSApplication.shared.activate(ignoringOtherApps: true)
    openWindow(id: "settings")
}
