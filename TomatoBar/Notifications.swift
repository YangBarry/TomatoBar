import Foundation
import UserNotifications

enum TBNotification {
    enum Category: String {
        case restStarted, restFinished, overtimeStarted, workAborted, musicWithoutFocus
    }

    enum Action: String {
        case skipRest, startRest, startFocus, pauseMusic
    }

    static let musicWithoutFocusIdentifier = "tomatobar.musicWithoutFocus"
}

typealias TBNotificationHandler = (TBNotification.Action) -> Void

class TBNotificationCenter: NSObject, UNUserNotificationCenterDelegate {
    private var center: UNUserNotificationCenter?
    private var handler: TBNotificationHandler?

    override init() {
        super.init()

        guard Bundle.main.bundleIdentifier != nil else {
            return
        }

        let notificationCenter = UNUserNotificationCenter.current()
        self.center = notificationCenter

        notificationCenter.requestAuthorization(
            options: [.alert, .sound]
        ) { _, error in
            if let error = error {
                print("Error requesting notification authorization: \(error)")
            }
        }

        notificationCenter.delegate = self

        let actionSkipRest = UNNotificationAction(
            identifier: TBNotification.Action.skipRest.rawValue,
            title: NSLocalizedString("TBTimer.onRestStart.skip.title", value: "Skip", comment: "Skip"),
            options: []
        )
        let actionStartRest = UNNotificationAction(
            identifier: TBNotification.Action.startRest.rawValue,
            title: NSLocalizedString("TBPopoverView.startRest.label", value: "Start Break", comment: "Start Break"),
            options: []
        )
        let actionStartFocus = UNNotificationAction(
            identifier: TBNotification.Action.startFocus.rawValue,
            title: NSLocalizedString("TBPopoverView.start.label", value: "Start Focus", comment: "Start Focus"),
            options: []
        )
        let actionPauseMusic = UNNotificationAction(
            identifier: TBNotification.Action.pauseMusic.rawValue,
            title: NSLocalizedString("TBTimer.musicWithoutFocus.pause.title", value: "Pause Music", comment: "Pause Music"),
            options: []
        )

        let restStartedCategory = UNNotificationCategory(
            identifier: TBNotification.Category.restStarted.rawValue,
            actions: [actionSkipRest],
            intentIdentifiers: []
        )
        let restFinishedCategory = UNNotificationCategory(
            identifier: TBNotification.Category.restFinished.rawValue,
            actions: [],
            intentIdentifiers: []
        )
        let overtimeStartedCategory = UNNotificationCategory(
            identifier: TBNotification.Category.overtimeStarted.rawValue,
            actions: [actionStartRest],
            intentIdentifiers: []
        )
        let workAbortedCategory = UNNotificationCategory(
            identifier: TBNotification.Category.workAborted.rawValue,
            actions: [],
            intentIdentifiers: []
        )
        let musicWithoutFocusCategory = UNNotificationCategory(
            identifier: TBNotification.Category.musicWithoutFocus.rawValue,
            actions: [actionStartFocus, actionPauseMusic],
            intentIdentifiers: []
        )

        notificationCenter.setNotificationCategories([
            restStartedCategory,
            restFinishedCategory,
            overtimeStartedCategory,
            workAbortedCategory,
            musicWithoutFocusCategory
        ])
    }

    func setActionHandler(handler: @escaping TBNotificationHandler) {
        self.handler = handler
    }

    func userNotificationCenter(_: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if notification.request.content.sound != nil {
            completionHandler([.banner, .list, .sound])
        } else {
            completionHandler([.banner, .list])
        }
    }

    func userNotificationCenter(_: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let handler = handler,
           let action = TBNotification.Action(rawValue: response.actionIdentifier) {
            DispatchQueue.main.async {
                handler(action)
            }
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
                  response.notification.request.content.categoryIdentifier == TBNotification.Category.musicWithoutFocus.rawValue {
            DispatchQueue.main.async {
                TBStatusItem.shared?.showPopover(nil)
            }
        }
        completionHandler()
    }

    func send(title: String,
              body: String,
              category: TBNotification.Category,
              identifier: String = UUID().uuidString,
              sound: UNNotificationSound? = nil) {
        guard let center = center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category.rawValue
        content.sound = sound
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        center.add(request) { error in
            if let error = error {
                print("Error adding notification: \(error)")
            }
        }
    }

    func removeDelivered(identifiers: [String]) {
        guard let center = center, !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}
