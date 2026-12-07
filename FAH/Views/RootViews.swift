import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        Group {
            if app.isLoggedIn { MainView() } else { LoginView() }
        }
        .animation(.easeInOut, value: app.isLoggedIn)
    }
}

/* ======================= الدخول ======================= */

struct LoginView: View {
    @EnvironmentObject var app: AppState
    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ZStack {
            LinearGradient(colors: [.fahDeep, .fahBlue], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) {
                    Image("Logo").resizable().scaledToFit().frame(width: 120, height: 120)
                        .padding(14).background(Circle().fill(.white))
                        .padding(.top, 50)
                    Text("Formation At Home").font(.title.bold()).foregroundColor(.white)
                    Text("التميز يبدأ من بيتك").font(.headline).foregroundColor(.fahGold)

                    VStack(spacing: 14) {
                        if app.authExpired {
                            Banner(text: "انتهت الجلسة أو تم الدخول من جهاز آخر. سجّل الدخول من جديد.", color: .orange)
                        }
                        Text("تسجيل الدخول").font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
                        Text("استعمل نفس حسابك في منصة formationathome.com")
                            .font(.footnote).foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        FieldBox(icon: "person.fill") {
                            TextField("البريد الإلكتروني أو اسم المستخدم", text: $username)
                                .textContentType(.username).keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .environment(\.layoutDirection, .leftToRight)
                                .multilineTextAlignment(.leading)
                        }
                        FieldBox(icon: "lock.fill") {
                            HStack {
                                Group {
                                    if showPassword { TextField("كلمة المرور", text: $password) }
                                    else { SecureField("كلمة المرور", text: $password) }
                                }
                                .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                                Button { showPassword.toggle() } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye").foregroundColor(.secondary)
                                }
                            }
                        }
                        if let error { Banner(text: error, color: .fahRed) }
                        Button(action: submit) {
                            HStack {
                                if loading { ProgressView().tint(.white) }
                                Text("دخول").bold()
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.fahBlue))
                            .foregroundColor(.white)
                        }
                        .disabled(loading || username.isEmpty || password.isEmpty)
                        .opacity(username.isEmpty || password.isEmpty ? 0.6 : 1)

                        if let lost = app.config?.lost_password, let u = URL(string: lost), !lost.isEmpty {
                            Link("نسيت كلمة المرور؟", destination: u).font(.footnote)
                        }
                        if let note = app.config?.login_note, !note.isEmpty {
                            Text(stripHTML(note)).font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center)
                        }
                    }
                    .padding(20)
                    .background(RoundedRectangle(cornerRadius: 24).fill(Color(.systemBackground)))
                    .padding(.horizontal, 20)

                    if let reg = app.config?.register_url, let u = URL(string: reg), !reg.isEmpty {
                        Link(destination: u) {
                            Text("ليس لديك حساب؟ سجّل في المنصة").foregroundColor(.white).underline()
                        }
                    }
                    Spacer(minLength: 30)
                }
            }
        }
        .task { if app.config == nil { app.config = try? await Api.shared.config() } }
    }

    private func submit() {
        error = nil
        loading = true
        Task {
            defer { loading = false }
            do { try await app.login(username, password) }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct FieldBox<Content: View>: View {
    let icon: String
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundColor(.fahBlue).frame(width: 22)
            content
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.fahBg))
    }
}

struct Banner: View {
    let text: String
    var color: Color = .fahBlue
    var body: some View {
        Text(text).font(.footnote).foregroundColor(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(color.opacity(0.1)))
    }
}

struct EmptyStateView: View {
    let icon: String
    let text: String
    var action: String?
    var onAction: (() -> Void)?
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 44)).foregroundColor(.fahBlue.opacity(0.6))
            Text(text).multilineTextAlignment(.center).foregroundColor(.secondary)
            if let action, let onAction {
                Button(action, action: onAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AvatarView: View {
    let url: String?
    let name: String
    var size: CGFloat = 40
    var body: some View {
        Group {
            if let url, let u = URL(string: url), !url.isEmpty {
                AsyncImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { initials }
            } else { initials }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var initials: some View {
        ZStack {
            Circle().fill(Color.fahBlue.opacity(0.15))
            Text(String(name.prefix(1))).font(.system(size: size * 0.42, weight: .bold)).foregroundColor(.fahBlue)
        }
    }
}

/* ======================= الشاشة الرئيسية ======================= */

/// شاشات تُفتح فوق التبويبات
enum Overlay: Identifiable {
    case video(key: String, title: String, youtube: String, course: String)
    case pdf(source: PdfSource, title: String)
    case exam(Int)
    var id: String {
        switch self {
        case .video(let k, _, _, _): return "v" + k
        case .pdf(let s, _): return "p" + s.id
        case .exam(let i): return "e\(i)"
        }
    }
}

struct MainView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var web = WebController.shared
    @State private var overlay: Overlay?
    private let timer = Timer.publish(every: 90, on: .main, in: .common).autoconnect()

    var body: some View {
        TabView(selection: $app.tab) {
            PlatformTab()
                .tabItem { Label("دوراتي", systemImage: "graduationcap.fill") }.tag(0)
            CommunityTab()
                .tabItem { Label("المجتمع", systemImage: "person.3.fill") }.tag(3)
                .badge((app.badges.feed ?? 0) + (app.badges.messages ?? 0))
            LibraryTab(overlay: $overlay)
                .tabItem { Label("المحمّلات", systemImage: "arrow.down.circle.fill") }.tag(1)
            AccountTab()
                .tabItem { Label("حسابي", systemImage: "person.crop.circle.fill") }.tag(2)
        }
        .fullScreenCover(item: $overlay) { o in
            Group {
                switch o {
                case .video(let k, let t, let y, let c): VideoScreen(key: k, title: t, youtube: y, course: c)
                case .pdf(let s, let t): PdfScreen(source: s, title: t)
                case .exam(let id): ExamScreen(examId: id)
                }
            }
            .environmentObject(app)
            .environmentObject(Net.shared)
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.light)
        }
        .onAppear {
            web.onVideo = { id, title, course in overlay = .video(key: "yt:" + id, title: title, youtube: id, course: course) }
            web.onPdf = { url, title in overlay = .pdf(source: .web(url), title: title) }
            web.onExam = { id in overlay = .exam(id) }
            web.onAuthError = { app.handleAuthError() }
            if web.webView.url == nil { web.openHome() }
            app.onForeground()
            PushManager.shared.requestAndRegister()
        }
        .onReceive(timer) { _ in Task { await app.refreshBadges() } }
    }
}
