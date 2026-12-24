import Foundation
import BackgroundTasks
@MainActor enum BackgroundRefresh {
    static let identifier="com.rassvet.lecturial2.refresh"
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier:identifier,using:.main) { task in
            Task { @MainActor in
                schedule()
                let worker=Task { guard Agreement.accepted else { return }; await TutorService.validate(); await OutlookSync.shared.retryPending();await PhoneCalendar.shared.sync();if AccountSecrets.read("cookies") != nil { await AccountStore.shared.refresh() } }
                task.expirationHandler={ worker.cancel() }
                await worker.value;task.setTaskCompleted(success:!worker.isCancelled)
            }
        }
        schedule()
    }
    static func schedule() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:identifier)
        let request=BGAppRefreshTaskRequest(identifier:identifier);request.earliestBeginDate=Date().addingTimeInterval(30*60)
        do { try BGTaskScheduler.shared.submit(request) } catch { UserDefaults.standard.set(error.localizedDescription,forKey:"backgroundRefreshStatus") }
    }
}
