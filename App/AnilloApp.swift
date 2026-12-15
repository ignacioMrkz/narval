import RingCore
import AudioToolbox
import BackgroundTasks
import SwiftUI
import UserNotifications

@main
struct AnilloApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup { RootView().environmentObject(delegate.model).environmentObject(delegate.model.health).environmentObject(delegate.model.ring) }
            .onChange(of: phase) { _, p in if p == .active { delegate.model.island.appActive(); delegate.model.ring.refreshHealth(); Task { await delegate.model.process() } } }
    }
}

/// El modelo vive aqui para que exista tambien cuando iOS abre la app en segundo plano por Bluetooth.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor lazy var model = AppModel()
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        SendFailure.register()
        BGTaskScheduler.shared.register(forTaskWithIdentifier: SendFailure.taskID, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                RingLog.add("reintento en segundo plano")
                let work = Task { await self?.model.process(); task.setTaskCompleted(success: true) }
                task.expirationHandler = { work.cancel() }
            }
        }
        _ = model
        return true
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        if r.actionIdentifier == SendFailure.retry { await model.retryFailed() }
    }

    /// Con la app abierta iOS no ensena avisos si no se pide.
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        if n.request.identifier == LongRecordingAlert.id { AudioServicesPlaySystemSound(kSystemSoundID_Vibrate) }
        return [.banner, .sound]
    }
}
