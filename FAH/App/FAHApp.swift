import SwiftUI
import WebKit
import Combine

@main
struct FAHApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var app = AppState.shared
    @Environment(\.scenePhase) private var phase

    init() {
        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = UIColor(Color.fahBlue)
        nav.titleTextAttributes = [.foregroundColor: UIColor.white]
        nav.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav
        UINavigationBar.appearance().tintColor = .white
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(Net.shared)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
                .tint(.fahBlue)
                .preferredColorScheme(.light)
                // عودة الإنترنت والتطبيق مفتوح: نجلب الإشعارات الفائتة ونزامن
                .onReceive(Net.shared.$isOnline.removeDuplicates().dropFirst()) { online in
                    if online { app.onForeground() }
                }
        }
        .onChange(of: phase) { p in
            if p == .active { app.onForeground() }
        }

    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        PushManager.shared.configure()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushManager.shared.setAPNsToken(deviceToken)
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        DownloadManager.shared.backgroundCompletion = completionHandler
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppState.shared.allowLandscape ? .allButUpsideDown : .portrait
    }
}

/// حالة التطبيق العامة
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var user: User? = Session.shared.token != nil ? Session.shared.user : nil
    @Published var config: AppConfig?
    @Published var tab = 0
    @Published var badges = Badges(feed: 0, messages: 0)
    @Published var authExpired = false
    var allowLandscape = false

    var isLoggedIn: Bool { user != nil }

    func login(_ username: String, _ password: String) async throws {
        let r = try await Api.shared.login(username, password)
        Session.shared.save(token: r.token, user: r.user)
        user = r.user
        tab = 0
        authExpired = false
        WebController.shared.openHome()
        PushManager.shared.requestAndRegister()
    }

    /// الضغط على إشعار: روابط المنصة داخل التطبيق، وروابط Meet وواتساب في تطبيقاتها
    @Published var showNotifications = false

    func handlePushTap(type: String, url: String) {
        guard isLoggedIn else { return }
        if let u = URL(string: url), !url.isEmpty {
            let host = (u.host ?? "").replacingOccurrences(of: "www.", with: "")
            if host == Config.siteHost { openOnPlatform(url) } else { UIApplication.shared.open(u) }
        } else if type == "exam" {
            tab = 1
        } else {
            tab = 2
            showNotifications = true
        }
    }

    func onForeground() {
        guard isLoggedIn, Net.shared.isOnline else { return }
        Task {
            DownloadManager.shared.purgeExpired()
            DownloadManager.shared.resumePending()
            await refreshMe()
            await refreshBadges()
            await PushManager.shared.catchUp()
            await OfflineStore.shared.syncInBackground()
        }
    }

    func refreshMe() async {
        do {
            let u = try await Api.shared.me()
            Session.shared.user = u
            user = u
        } catch let e as ApiError where e.isAuth {
            handleAuthError()
        } catch {}
    }

    func refreshBadges() async {
        if let b = try? await Api.shared.badges() { badges = b }
    }

    /// انتهت صلاحية الجلسة (أو سُجّل الدخول من جهاز آخر)
    func handleAuthError() {
        guard isLoggedIn else { return }
        authExpired = true
        logout(remote: false)
    }

    func logout(remote: Bool = true) {
        // الرمز يُحذف بعد إلغاء تسجيل الهاتف في المنصة (الطلبات تحتاجه)
        Task {
            await PushManager.shared.unregister(remote: remote)
            PushManager.shared.resetCatchUp()
            if remote { await Api.shared.logout() }
            Session.shared.clear()
        }
        Session.shared.user = nil
        DownloadManager.shared.clearAll()
        OfflineStore.shared.clearAll()
        WebController.shared.clearAll()
        user = nil
        tab = 0
        badges = Badges(feed: 0, messages: 0)
    }

    /// فتح صفحة من المنصة في تبويب «دوراتي»
    func openOnPlatform(_ url: String) {
        tab = 0
        WebController.shared.open(url)
    }
}
