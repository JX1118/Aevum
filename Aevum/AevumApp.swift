import SwiftUI
import UserNotifications

@main
struct AevumApp: App {
    @UIApplicationDelegateAdaptor(AevumAppDelegate.self) private var appDelegate

    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.light

    var body: some Scene {
        WindowGroup {
            LocalRoot()
                .preferredColorScheme(appearance.colorScheme)
                .environment(\.locale, Locale(identifier: "zh_CN"))
        }
    }
}

final class AevumAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
