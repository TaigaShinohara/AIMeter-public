import SwiftUI
import ServiceManagement

// MARK: - Launch at Login Manager
@MainActor
final class LaunchAtLoginManager: ObservableObject {
    static let shared = LaunchAtLoginManager()

    @Published var isEnabled: Bool = false
    /// Shown under the toggle when the system did not apply the change.
    @Published var notice: String?

    init() {
        refresh()
    }

    func refresh() {
        if #available(macOS 13.0, *) {
            isEnabled = (SMAppService.mainApp.status == .enabled)
        }
    }

    func setEnabled(_ enable: Bool) {
        if #available(macOS 13.0, *) {
            do {
                if enable {
                    if SMAppService.mainApp.status != .enabled {
                        try SMAppService.mainApp.register()
                    }
                } else {
                    if SMAppService.mainApp.status == .enabled {
                        try SMAppService.mainApp.unregister()
                    }
                }
                isEnabled = (SMAppService.mainApp.status == .enabled)
                notice = SMAppService.mainApp.status == .requiresApproval
                    ? "システム設定の「一般 → ログイン項目」で許可してください。" : nil
            } catch {
                notice = "設定を変更できませんでした。システム設定の「一般 → ログイン項目」を確認してください。"
                refresh()
            }
        }
    }
}
