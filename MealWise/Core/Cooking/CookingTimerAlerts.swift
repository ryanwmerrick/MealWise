import Foundation
import OSLog
import UserNotifications

protocol CookingTimerAlerts: Sendable {
    func authorize() async throws -> Bool
    func schedule(id: String, deadline: Date) async throws
    func cancel(ids: [String])
}

struct LocalCookingTimerAlerts: CookingTimerAlerts {
    func authorize() async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            return try await center.requestAuthorization(options: [.alert, .sound])
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    func schedule(id: String, deadline: Date) async throws {
        let content = UNMutableNotificationContent()
        content.title = "MealWise"
        content.body = String(localized: "Your cooking timer is done.")
        content.sound = .default
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: remaining, repeats: false)
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    func cancel(ids: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }
}

extension PlanRepository {
    func updateTimerAlert(id: String, deadline: Date?) -> Task<Void, Never>? {
        guard let timerAlerts else { return nil }
        let previous = timerAlertOperations[id]
        previous?.cancel()
        timerAlerts.cancel(ids: [id])
        guard deadline != nil || previous != nil else { return nil }

        // Wait for an in-flight add before submitting a replacement for the same identifier.
        let operation = Task { [weak self, clock] in
            await previous?.value
            guard !Task.isCancelled else { return }
            if let deadline, deadline > clock() {
                do {
                    if try await timerAlerts.authorize(), !Task.isCancelled, deadline > clock() {
                        try await timerAlerts.schedule(id: id, deadline: deadline)
                    }
                } catch {
                    Logger(subsystem: "MealWise", category: "CookingTimer")
                        .error("Could not schedule cooking reminder: \(error.localizedDescription)")
                }
            }
            await self?.finishTimerAlertOperation(id: id)
        }
        timerAlertOperations[id] = operation
        return operation
    }

    func cancelTimerAlerts(ids: [String]) {
        for id in ids { _ = updateTimerAlert(id: id, deadline: nil) }
    }

    private func finishTimerAlertOperation(id: String) {
        if Task.isCancelled {
            // An add already submitted to iOS can finish after a clear or replacement.
            timerAlerts?.cancel(ids: [id])
        } else {
            timerAlertOperations[id] = nil
        }
    }
}
