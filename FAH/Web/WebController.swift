import SwiftUI
import WebKit

/// متصفح المنصة الداخلي: دخول تلقائي، حفظ الصفحات للعمل بدون إنترنت، وتوجيه الفيديو والوثائق للتطبيق
@MainActor
final class WebController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    static let shared = WebController()

    let webView: WKWebView
    @Published var progress: Double = 0
    @Published var title = ""
    @Published var canGoBack = false
    @Published var error: String?
    @Published var offlineMode = false
    @Published var notice: String?

    var onVideo: ((String, String, String) -> Void)?
    var onPdf: ((URL, String) -> Void)?
    var onExam: ((Int) -> Void)?
    var onAuthError: (() -> Void)?

    private var observers: [NSKeyValueObservation] = []
    private var allowOfflineLoad = false
    private var lastForcedLogin = Date.distantPast
    private let pagesDir: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pages", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    private override init() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.applicationNameForUserAgent = "Mobile/15E148 " + Config.uaSuffix
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: PlatformJS.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.addUserScript(WKUserScript(source: PlatformJS.main, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        cfg.userContentController = ucc
        webView = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        ucc.add(WeakScriptHandler(self), name: "fah")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        observers = [
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] w, _ in
                let p = w.estimatedProgress
                Task { @MainActor in self?.progress = p }
            },
            webView.observe(\.title, options: [.new]) { [weak self] w, _ in
                let t = (w.title ?? "").components(separatedBy: "|").first?.trimmingCharacters(in: .whitespaces) ?? ""
                Task { @MainActor in if !t.isEmpty { self?.title = t } }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] w, _ in
                let b = w.canGoBack
                Task { @MainActor in self?.canGoBack = b }
            },
        ]
    }

    /* ---------- الفتح ---------- */

    func openHome() { open(Config.coursesURL) }

    /// دخول تلقائي للمنصة ثم فتح الصفحة المطلوبة
    func open(_ url: String, forceLogin: Bool = false) {
        error = nil
        guard Net.shared.isOnline else { loadOffline(url); return }
        Task {
            if !forceLogin, await hasWpSession() { loadLive(url); return }
            do {
                loadLive(try await Api.shared.webLogin(url))
            } catch let e as ApiError {
                if e.isAuth { onAuthError?() }
                else if e.isOffline { loadOffline(url) }
                else { error = e.message }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func loadLive(_ url: String) {
        guard let u = URL(string: url) else { return }
        offlineMode = false
        webView.load(URLRequest(url: u))
    }

    func reload() {
        if offlineMode {
            if Net.shared.isOnline { openHome() }
        } else {
            webView.reload()
        }
    }

    private func hasWpSession() async -> Bool {
        let cookies = await allCookies()
        return cookies.contains { $0.name.hasPrefix("wordpress_logged_in") && ($0.expiresDate ?? .distantFuture) > Date() }
    }

    func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { c in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { c.resume(returning: $0) }
        }
    }

    func cookies(for url: URL) async -> [HTTPCookie] {
        let host = url.host ?? ""
        return await allCookies().filter { ck in
            let d = ck.domain.hasPrefix(".") ? String(ck.domain.dropFirst()) : ck.domain
            return host == d || host.hasSuffix("." + d)
        }
    }

    func clearAll() {
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        try? FileManager.default.removeItem(at: pagesDir)
        try? FileManager.default.createDirectory(at: pagesDir, withIntermediateDirectories: true)
        webView.load(URLRequest(url: URL(string: "about:blank")!))
        title = ""
    }

    /* ---------- بدون إنترنت: نسخ محفوظة من الصفحات ---------- */

    private func pageFile(_ url: String) -> URL {
        pagesDir.appendingPathComponent(String(sha256(normalizeUrl(url)).prefix(32)) + ".webarchive")
    }

    func hasSnapshot(_ url: String) -> Bool { FileManager.default.fileExists(atPath: pageFile(url).path) }

    func loadOffline(_ url: String) {
        var file = pageFile(url)
        if !FileManager.default.fileExists(atPath: file.path) { file = pageFile(Config.coursesURL) }
        guard let data = try? Data(contentsOf: file), let base = URL(string: url) else {
            error = "لا يوجد اتصال بالإنترنت. افتح الصفحات مرة واحدة مع الإنترنت لتصبح متاحة بدونه."
            return
        }
        error = nil
        offlineMode = true
        allowOfflineLoad = true
        webView.load(data, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: base)
    }

    private func saveSnapshot() {
        guard !offlineMode, let url = webView.url?.absoluteString, isSite(webView.url) else { return }
        if url.contains("/weblogin") { return }
        let file = pageFile(url)
        webView.createWebArchiveData { result in
            if case .success(let data) = result { try? data.write(to: file, options: .atomic) }
        }
    }

    private func isSite(_ u: URL?) -> Bool {
        let h = (u?.host ?? "").replacingOccurrences(of: "www.", with: "")
        return h == Config.siteHost
    }

    /* ---------- التوجيه ---------- */

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .allow }
        if allowOfflineLoad { allowOfflineLoad = false; return .allow }
        let isMain = action.targetFrame?.isMainFrame ?? true
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme == "data" || scheme == "blob" { return .allow }
        if !isMain { return .allow }

        let u = url.absoluteString
        let path = url.path.lowercased()
        if let id = youtubeId(u) {
            onVideo?(id, title.isEmpty ? "فيديو" : title, title)
            return .cancel
        }
        if path.hasSuffix(".pdf") || u.contains("e2pdf-download") {
            onPdf?(url, url.lastPathComponent)
            return .cancel
        }
        if isSite(url) {
            if !Net.shared.isOnline {
                if hasSnapshot(u) { loadOffline(u) }
                else { notice = "هذه الصفحة غير محفوظة. افتحها مرة واحدة مع الإنترنت لتصبح متاحة بدونه." }
                return .cancel
            }
            if path.contains("/wp-content/uploads/"),
               path.range(of: #"\.(jpe?g|png|webp|avif|gif|svg)$"#, options: .regularExpression) == nil {
                notice = "تحميل الملفات غير متاح داخل التطبيق."
                return .cancel
            }
            if u.contains("action=logout") || path.contains("/logout") {
                return .cancel // الخروج يتم من التطبيق فقط
            }
            // نموذج كلمة مرور الوثائق المحمية في ووردبريس يمر عبر wp-login.php?action=postpass
            if path.hasPrefix("/wp-login"), (url.query ?? "").contains("action=postpass") {
                return .allow
            }
            if path.hasPrefix("/wp-login") {
                // انتهت جلسة المنصة: نعيد الدخول التلقائي مرة واحدة
                if Date().timeIntervalSince(lastForcedLogin) > 30 {
                    lastForcedLogin = Date()
                    open(Config.coursesURL, forceLogin: true)
                }
                return .cancel
            }
            return .allow
        }
        if ["http", "https", "mailto", "tel", "whatsapp"].contains(scheme) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        error = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if offlineMode {
            webView.evaluateJavaScript("window.__fahOffline=true;", completionHandler: nil)
        } else {
            saveSnapshot()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError err: Error) {
        let ns = err as NSError
        if ns.code == NSURLErrorCancelled || ns.code == 102 { return }
        if let u = ns.userInfo[NSURLErrorFailingURLStringErrorKey] as? String, hasSnapshot(u) || hasSnapshot(Config.coursesURL) {
            loadOffline(u)
        } else {
            error = "تعذّر فتح الصفحة. تحقق من الاتصال بالإنترنت."
        }
    }

    /// روابط target=_blank تُفتح في نفس المتصفح
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = action.request.url { webView.load(URLRequest(url: u)) }
        return nil
    }

    /* ---------- الجسر مع صفحات المنصة ---------- */

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let t = body["t"] as? String else { return }
        switch t {
        case "video":
            let id = body["id"] as? String ?? ""
            guard id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return }
            onVideo?(id, String((body["title"] as? String ?? "فيديو").prefix(120)), String((body["course"] as? String ?? "").prefix(120)))
        case "pdf":
            guard let s = body["url"] as? String, let u = URL(string: s) else { return }
            let h = (u.host ?? "").replacingOccurrences(of: "www.", with: "")
            guard h == Config.siteHost || h.hasSuffix("google.com") else { return }
            onPdf?(u, String((body["title"] as? String ?? "وثيقة").prefix(120)))
        case "exam":
            if let n = Int("\(body["id"] ?? "")") { onExam?(n) }
        default: break
        }
    }
}

/// يمنع الاحتفاظ الدائري بين WKUserContentController والمتحكم
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(ucc, didReceive: message)
    }
}

enum PlatformJS {
    /// واجهة FAHApp نفسها المستعملة في تطبيق الأندرويد
    static let bridge = """
    window.FAHApp = {
      openVideo: function(id, title, course){ window.webkit.messageHandlers.fah.postMessage({t:'video', id:String(id), title:String(title||''), course:String(course||'')}); },
      openPdf: function(url, title){ window.webkit.messageHandlers.fah.postMessage({t:'pdf', url:String(url), title:String(title||'')}); },
      openExam: function(id){ window.webkit.messageHandlers.fah.postMessage({t:'exam', id:String(id)}); }
    };
    """

    static let main = #"""
    (function(){
      if (window.__fahApp) return; window.__fahApp = true;
      var s = document.createElement('style');
      s.innerHTML = '*{-webkit-user-select:none!important;user-select:none!important;-webkit-touch-callout:none!important}' +
                    'input,textarea,[contenteditable=true]{-webkit-user-select:text!important;user-select:text!important}';
      (document.head||document.documentElement).appendChild(s);
      ['copy','cut','contextmenu','dragstart','selectstart'].forEach(function(ev){
        document.addEventListener(ev, function(e){
          var t = e.target; if (t && (t.tagName==='INPUT'||t.tagName==='TEXTAREA')) return;
          e.preventDefault();
        }, true);
      });
      function yt(u){ var m = /(?:youtu\.be\/|youtube(?:-nocookie)?\.com\/(?:embed\/|watch\?(?:.*&)?v=|shorts\/|live\/))([A-Za-z0-9_-]{11})/.exec(u||''); return m ? m[1] : null; }
      function clean(t){ return (t||'').replace(/\s+/g,' ').trim(); }
      function ctx(el){
        var cur = el, hops = 0;
        while (cur && hops < 60) {
          var p = cur.previousElementSibling;
          while (p) {
            var hs = p.matches && p.matches('h1,h2,h3,h4,h5,h6') ? [p] : (p.querySelectorAll ? p.querySelectorAll('h1,h2,h3,h4,h5,h6') : []);
            if (hs.length) { var t = clean(hs[hs.length-1].innerText); if (t && t.length < 120) return t; }
            var txt = clean(p.innerText);
            var m = /الحصة[^\n:]{0,25}(:[^\n]{0,60})?/.exec(txt);
            if (m) return clean(m[0]);
            p = p.previousElementSibling; hops++;
          }
          cur = cur.parentElement;
        }
        return clean(document.title.split('|')[0]) || 'فيديو';
      }
      document.addEventListener('click', function(e){
        var ex = e.target.closest && e.target.closest('[data-fha-exam]');
        if (ex && window.__fahOffline) {
          var btn = e.target.closest('button,a,.fha-btn');
          if (btn) { e.preventDefault(); e.stopImmediatePropagation(); FAHApp.openExam(String(ex.getAttribute('data-fha-exam'))); return; }
        }
        var lv = e.target.closest && e.target.closest('.lazy-video');
        if (lv && lv.getAttribute('data-src')) {
          var id = yt(lv.getAttribute('data-src'));
          if (id) { e.preventDefault(); e.stopImmediatePropagation(); FAHApp.openVideo(id, ctx(lv), clean(document.title.split('|')[0])); return; }
        }
        var a = e.target.closest && e.target.closest('a[href]');
        if (!a) return;
        var href = a.href;
        var id2 = yt(href);
        if (id2) { e.preventDefault(); e.stopImmediatePropagation(); FAHApp.openVideo(id2, clean(a.innerText) || ctx(a), clean(document.title.split('|')[0])); return; }
        if (/\.pdf(\?|#|$)/i.test(href) || /e2pdf-download/.test(href)) {
          e.preventDefault(); e.stopImmediatePropagation();
          FAHApp.openPdf(href, clean(a.innerText) || ctx(a));
        }
      }, true);
    })();
    """#
}

/* ======================= تبويب «دوراتي» ======================= */

struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct PlatformTab: View {
    @ObservedObject var web = WebController.shared
    @EnvironmentObject var net: Net

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                WebViewHost(webView: web.webView).screenProtected()
                if web.progress > 0 && web.progress < 1 {
                    ProgressView(value: web.progress).tint(.fahCyan)
                }
                if let err = web.error {
                    EmptyStateView(icon: "wifi.exclamationmark", text: err, action: "إعادة المحاولة") { web.openHome() }
                        .background(Color(.systemBackground))
                }
                if web.offlineMode {
                    VStack {
                        Spacer()
                        Text("أنت بدون إنترنت — تعرض الآن النسخة المحفوظة")
                            .font(.footnote).foregroundColor(.white)
                            .padding(10).background(Capsule().fill(Color.black.opacity(0.7)))
                            .padding(.bottom, 12)
                    }
                }
            }
            .navigationTitle(web.title.isEmpty ? "Formation At Home" : web.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if web.canGoBack {
                        Button { web.webView.goBack() } label: { Image(systemName: "chevron.backward") }
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { web.openHome() } label: { Image(systemName: "house.fill") }
                    Button { web.reload() } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .alert(web.notice ?? "", isPresented: Binding(get: { web.notice != nil }, set: { if !$0 { web.notice = nil } })) {
                Button("حسناً", role: .cancel) {}
            }
        }
    }
}
