import SwiftUI
import AppKit
import UserNotifications
import AIMeterCore

// MARK: - Notifications
extension Notification.Name {
    static let showDesktopWidgetRequest = Notification.Name("com.local.AIMeter.showDesktopWidgetRequest")
}

// MARK: - Launch window preference
/// The introduction must stay reachable, so it overrides the "off" setting.
func shouldShowDesktopWindowAtLaunch(defaults: UserDefaults) -> Bool {
    !CollectionIntroduction.hasAcknowledged(in: defaults)
        || (defaults.object(forKey: "autoShowWidgetOnLaunch") as? Bool ?? true)
}

/// The status item label exists from launch, unlike the menu's content which
/// appears only when the user first opens it.
private struct MenuBarLabelView: View {
    @ObservedObject var monitor: UsageMonitor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "gauge.with.needle.fill")
            Text(monitor.menuBarTitle)
        }
        .font(.system(size: 13, weight: .semibold).monospacedDigit())
        .onAppear {
            guard !monitor.hasAppliedLaunchWindowPreference else { return }
            monitor.hasAppliedLaunchWindowPreference = true
            guard shouldShowDesktopWindowAtLaunch(defaults: .standard) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                openOrRestoreDesktopWidgetWindow(monitor: monitor) { openWindow(id: $0) }
            }
        }
    }
}

// MARK: - App Delegate
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        if SystemUsageNotificationCenter.isSupportedInCurrentProcess {
            UNUserNotificationCenter.current().delegate = self
        }
        // SwiftUI opens the first Window scene by itself; honor "off" here.
        if !shouldShowDesktopWindowAtLaunch(defaults: .standard) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { closeDesktopWidgetWindow() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NotificationCenter.default.post(name: .showDesktopWidgetRequest, object: nil)
        return true
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .showDesktopWidgetRequest, object: nil)
        }
        completionHandler()
    }
}

// MARK: - App Entrypoint
@main
struct AIMeterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var monitor = UsageMonitor()

    init() {
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        Window("AIMeter", id: "desktop-widget") {
            DesktopMeterView(monitor: monitor)
        }
        .windowToolbarStyle(.unifiedCompact)
        .windowResizability(.contentSize)

        MenuBarExtra {
            AIMeterCardView(monitor: monitor, isMenuBar: true)
        } label: {
            MenuBarLabelView(monitor: monitor)
        }
        .menuBarExtraStyle(.window)

        Window("AIMeter 設定", id: "settings") {
            settingsContent
        }
        .defaultSize(width: 980, height: 680)
        .windowResizability(.contentMinSize)

        Settings {
            settingsContent
        }
        .defaultSize(width: 980, height: 680)
        .windowResizability(.contentMinSize)
    }

    @ViewBuilder
    private var settingsContent: some View {
        if monitor.requiresCollectionIntroduction {
            CollectionIntroductionView(monitor: monitor)
                .padding(20)
                .frame(width: 388)
        } else {
            SettingsView(monitor: monitor)
        }
    }
}
