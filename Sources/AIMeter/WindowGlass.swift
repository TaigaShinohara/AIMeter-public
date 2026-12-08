import SwiftUI
import AppKit

// MARK: - Full-window glass for the desktop meter

/// One glass sheet behind the whole window, title bar included, so the desktop
/// stays visible through it.
struct WindowGlassBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            Color(nsColor: .windowBackgroundColor)
        } else if #available(macOS 26.0, *) {
            // Clear glass for see-through; the wash sets how much of the
            // desktop competes with the text.
            Color(nsColor: .windowBackgroundColor).opacity(0.45)
                .glassEffect(.clear, in: Rectangle())
        } else {
            BehindWindowBlur()
        }
    }
}

private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

extension View {
    @ViewBuilder
    func windowGlassBackground() -> some View {
        if #available(macOS 15.0, *) {
            containerBackground(for: .window) { WindowGlassBackdrop() }
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            background(WindowGlassBackdrop().ignoresSafeArea())
                .toolbarBackground(.hidden, for: .windowToolbar)
        }
    }
}

/// Without a non-opaque window the backdrop has nothing behind it to sample.
@MainActor
func makeWindowSeeThrough(_ window: NSWindow) {
    window.isOpaque = false
    window.backgroundColor = .clear
}
