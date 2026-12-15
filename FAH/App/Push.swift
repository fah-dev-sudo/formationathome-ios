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

    /* ---------- الإشعارات الفائتة: تظهر كلها فور عودة الإنترنت ---------- */

    private let shownKey = "fah.push.shown"
    private let readyKey = "fah.push.catchupReady"
    private var catchingUp = false

    private func shown() -> Set<Int> { Set(UserDefaults.standard.array(forKey: shownKey) as? [Int] ?? []) }

    private func remember(_ ids: [Int]) {
        let all = shown().union(ids).sorted(by: >).prefix(300)
        UserDefaults.standard.set(Array(all), forKey: shownKey)
    }

    /// يجلب سجل الإشعارات ويعرض محلياً كل إشعار لم يظهر على هذا الهاتف (أُرسل وهو بدون إنترنت).
    /// أول مرة: السجل القديم يُعتبر مقروءاً حتى لا تنهال الإشعارات.
    func catchUp() async {
        guard Session.shared.token != nil, !catchingUp else { return }
        catchingUp = true
        defer { catchingUp = false }
        guard let list = try? await Api.shared.notifications() else { return }
        if !UserDefaults.standard.bool(forKey: readyKey) {
            remember(list.map(\.id))
            UserDefaults.standard.set(true, forKey: readyKey)
            return
        }
        // ما وصل فعلاً عبر Apple ما زال في مركز الإشعارات: لا نكرره
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
            .compactMap { $0.request.content.userInfo["id"] as? String }.compactMap(Int.init)
        let seen = shown().union(delivered)
        let cutoff = Int64(Date().timeIntervalSince1970) - 28 * 86400
        let missed = list.filter { !seen.contains($0.id) && ($0.created ?? 0) >= cutoff }.sorted { ($0.created ?? 0) < ($1.created ?? 0) }
        for n in missed {
            let c = UNMutableNotificationContent()
            c.title = n.title ?? "Formation At Home"
            c.body = n.body ?? ""
            c.sound = .default
            c.userInfo = ["id": String(n.id), "type": n.type ?? "general", "url": n.url ?? ""]
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "fah-\(n.id)", content: c, trigger: nil))
        }
        remember(list.map(\.id))
    }

    /// عند الخروج: نبدأ سجل الإشعارات من جديد لأي حساب آخر
    func resetCatchUp() {
        UserDefaults.standard.removeObject(forKey: shownKey)
        UserDefaults.standard.removeObject(forKey: readyKey)
    }

    /* ---------- MessagingDelegate ---------- */

    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        sendTokenToServer()
    }

    /* ---------- UNUserNotificationCenterDelegate ---------- */

    /// إظهار الإشعار حتى والتطبيق مفتوح
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if let s = notification.request.content.userInfo["id"] as? String, let id = Int(s) { remember([id]) }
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
