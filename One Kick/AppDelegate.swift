//
//  AppDelegate.swift
//  One Kick
//

import UIKit
import UserNotifications
import FirebaseAuth
import FirebaseFirestore
import FirebaseMessaging

class AppDelegate: NSObject, UIApplicationDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Messaging.messaging().delegate = self
        registerNotificationCategories()
        LiveActivityManager.shared.startObserving()
        // Hier statt im App-init: dort ist der AppDelegate noch nicht angebunden, Apples Antwort (Geräte-Token)
        // kam nie an → Firebase bekam keinen APNs-Token und vergab keinen Push-Token.
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Messaging.messaging().apnsToken = deviceToken
        AppLog.info("APNs-Token erhalten")
        Task { await LiveActivityManager.shared.syncUserFields() }
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        AppLog.error("APNs-Registrierung fehlgeschlagen", error)
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        processPendingTips()
    }

    // MARK: - Notification Kategorien registrieren

    private func registerNotificationCategories() {
        let tippen = UNNotificationAction(
            identifier: "ACTION_TIPPEN",
            title: LanguageManager.shared.t("notif.tip.save"),
            options: [.foreground]
        )
        let later = UNNotificationAction(
            identifier: "ACTION_LATER",
            title: LanguageManager.shared.t("notif.tip.later"),
            options: []
        )
        let category = UNNotificationCategory(
            identifier: "TIP_MATCH",
            actions: [tippen, later],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    // MARK: - Ausstehende Tipps in Firebase speichern

    func processPendingTips() {
        guard let defaults = UserDefaults(suiteName: "group.com.Benni.One-Kick") else { return }
        let pending = defaults.array(forKey: "pendingTips") as? [[String: Any]] ?? []
        guard !pending.isEmpty else { return }
        // Noch nicht eingeloggt → pending behalten, beim nächsten applicationDidBecomeActive erneut versuchen.
        guard Auth.auth().currentUser != nil else { return }
        defaults.removeObject(forKey: "pendingTips")

        // Speichern über den BetManager → gleiche Doc-ID + Felder (inkl. kickoff) wie reguläres Tippen.
        let betManager = BetManager()
        for tip in pending {
            guard let fixtureId    = fsInt(tip["fixtureId"]),
                  let homeGoals    = fsInt(tip["homeGoals"]),
                  let awayGoals    = fsInt(tip["awayGoals"]),
                  let communityIds = tip["communityIds"] as? [String] else { continue }
            let kickoff = Date(timeIntervalSince1970: tip["kickoff"] as? Double ?? Date().timeIntervalSince1970)
            Task {
                let failed = await betManager.saveBetToMultipleCommunities(
                    fixtureId: fixtureId, communityIds: communityIds,
                    homeGoals: homeGoals, awayGoals: awayGoals, kickoff: kickoff)
                // Je gespeicherter Runde melden → offene Tipps/Zähler aktualisieren sich sofort.
                await MainActor.run {
                    for cid in communityIds where !failed.contains(cid) {
                        NotificationCenter.default.post(name: .tipSaved, object: nil,
                                                        userInfo: ["communityId": cid, "fixtureId": fixtureId])
                    }
                }
            }
        }
    }
}

// MARK: - MessagingDelegate (FCM Token für Chat-Notifications)

extension AppDelegate: MessagingDelegate {
    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard let token = fcmToken else { return }
        guard let uid = Auth.auth().currentUser?.uid else {
            // Anmeldung noch nicht wiederhergestellt → wird nach dem Login per syncUserFields nachgetragen.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                await LiveActivityManager.shared.syncUserFields()
            }
            return
        }
        Firestore.firestore().collection("users").document(uid)
            .setData(["fcmToken": token, "language": LanguageManager.shared.currentLanguage], merge: true)
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension AppDelegate: UNUserNotificationCenterDelegate {

    // Reaktion auf Aktions-Button (z.B. "Später" oder Direkttipp aus dem Custom-UI)
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        processPendingTips()

        if response.actionIdentifier == "ACTION_TIPPEN" {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .openTippenTab, object: nil)
            }
        }
        completionHandler()
    }

    // Benachrichtigung auch anzeigen wenn App im Vordergrund ist
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}
