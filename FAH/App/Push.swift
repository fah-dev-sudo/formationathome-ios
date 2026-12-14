import SwiftUI
import UserNotifications
import FirebaseCore
import FirebaseMessaging
import FirebaseCrashlytics

/// إعداد Firebase لتطبيق الآيفون (من إعدادات مشروع Firebase ← تطبيق iOS).
/// إذا بقيت هذه القيم فارغة يعمل التطبيق بشكل عادي بدون إشعارات.
enum FirebaseConfig {
    static let googleAppID = "1:1008453703759:ios:a9de26b4b88b95ed4e323a"
    static let gcmSenderID = "1008453703759"
    static let apiKey = "AIzaSyAWPVeopAxOp187Vpc72Ms8ALH5M6rm4nM"
    static let projectID = "formation-at-home"
    static var isSet: Bool { !googleAppID.isEmpty && !apiKey.isEmpty }
}

/// الإشعارات الفورية: الحصص المباشرة، الرسوم الشهرية، تذكير الاختبارات، الإعلانات
final class PushManager: NSObject, UNUserNotificationCenterDelegate, MessagingDelegate {
    static let shared = PushManager()
    private(set) var ready = false

    func configure() {
        UNUserNotificationCenter.current().delegate = self
        guard FirebaseConfig.isSet else { return }
        let o = FirebaseOptions(googleAppID: FirebaseConfig.googleAppID, gcmSenderID: FirebaseConfig.gcmSenderID)
        o.apiKey = FirebaseConfig.apiKey
        o.projectID = FirebaseConfig.projectID
        o.bundleID = Bundle.main.bundleIdentifier ?? "com.formationathome.teacher"
        FirebaseApp.configure(options: o)
        // تقارير الأعطال تصل إلى لوحة Firebase ← Crashlytics
        Crashlytics.crashlytics().setCrashlyticsCollectionEnabled(true)
        Messaging.messaging().delegate = self
        ready = true
    }

    /// يُستدعى بعد الدخول: طلب الإذن ثم تسجيل الهاتف
    func requestAndRegister() {
        guard ready else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else { return }
            DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
        }
        sendTokenToServer()
    }

    func setAPNsToken(_ token: Data) {
        guard ready else { return }
        Messaging.messaging().apnsToken = token
    }

    private func sendTokenToServer() {
        guard ready, Session.shared.token != nil else { return }
        Messaging.messaging().token { token, _ in
            guard let token else { return }
            Task { try? await Api.shared.pushRegister(token) }
        }
    }

    /// عند الخروج: لا تصل إشعارات هذا الحساب لهذا الهاتف بعد الآن
    func unregister(remote: Bool) async {
        guard ready else { return }
        if remote, let token = try? await Messaging.messaging().token() {
            await Api.shared.pushUnregister(token)
        }
        try? await Messaging.messaging().deleteToken()
    }

    /* ---------- MessagingDelegate ---------- */

    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        sendTokenToServer()
    }

    /* ---------- UNUserNotificationCenterDelegate ---------- */

    /// إظهار الإشعار حتى والتطبيق مفتوح
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { Task { await AppState.shared.refreshBadges() } }
        return [.banner, .list, .sound]
    }

    /// الضغط على الإشعار: فتح الرابط المناسب
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let type = info["type"] as? String ?? "general"
        let url = info["url"] as? String ?? ""
        await MainActor.run { AppState.shared.handlePushTap(type: type, url: url) }
    }
}
