import SwiftUI
import AppKit

// MARK: - Full-window glass for the desktop meter

/// One glass sheet behind the whole window, title bar included, so the desktop
/// stays visible through it.
struct WindowGlassBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if reduceTransparency {
            Color(nsColor: .windowBackgroundColor)
        } else if #available(macOS 26.0, *) {
            // The system behind-window blur softens what shows through; clear
            // glass on top keeps the Liquid Glass finish without adding opacity.
            ZStack {
                BehindWindowBlur()
                // In dark mode the blur turns milky over bright content; a dark
                // tint removes the haze.
                Color.clear.glassEffect(
                    .clear.tint(colorScheme == .dark ? Color.black.opacity(0.35) : nil),
                    in: Rectangle())
            }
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
        // Below 1 a little of the sharp desktop mixes in, easing the blur.
        view.alphaValue = 0.8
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
