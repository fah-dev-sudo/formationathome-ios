import SwiftUI

struct AppNotification: Decodable, Identifiable {
    var id: Int
    var type: String?
    var title: String?
    var body: String?
    var url: String?
    var created: Int64?
}

struct NotificationsResponse: Decodable { var notifications: [AppNotification]? }

extension Api {
    func notifications() async throws -> [AppNotification] {
        let data = try await rawGet("notifications")
        return (try? JSONDecoder().decode(NotificationsResponse.self, from: data))?.notifications ?? []
    }
}

/// تبويب «حسابي»
struct AccountTab: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var dm = DownloadManager.shared
    @State private var confirmLogout = false
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteDone = false
    @State private var deleteError: String?

    private let site = Config.site

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        AvatarView(url: app.user?.avatar, name: app.user?.displayName ?? "", size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.user?.displayName ?? "").font(.title3.bold())
                            Text(app.user?.email ?? "").font(.footnote).foregroundColor(.secondary)
                            if let codes = app.user?.codes, !codes.isEmpty {
                                Text("الدورات المفعّلة: \(codes.count)").font(.caption).foregroundColor(.fahBlue)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section("الإشعارات") {
                    NavigationLink { NotificationsView() } label: {
                        Label("سجل الإشعارات", systemImage: "bell.fill")
                    }
                }

                Section("المنصة") {
                    row("فضائي على المنصة", "person.fill") { app.openOnPlatform(site + "/user-page/") }
                    row("اختبارات اللغة الفرنسية", "questionmark.circle.fill") { app.openOnPlatform(site + "/test/") }
                    row("الترتيب", "trophy.fill") { app.openOnPlatform(site + "/ranking/") }
                    row("المفتش عبد القادر (مساعد ذكي)", "sparkles") {
                        app.openOnPlatform(site + "/%d8%a7%d9%84%d9%85%d9%81%d8%aa%d8%b4-%d8%b9%d8%a8%d8%af-%d8%a7%d9%84%d9%82%d8%a7%d8%af%d8%b1-v1-1/")
                    }
                }

                Section("التطبيق") {
                    Label("الفيديوهات المحمّلة: \(formatSize(dm.totalSize))", systemImage: "arrow.down.circle")
                    Label("المحتوى محمي: يُمنع تسجيل الشاشة ونسخ الملفات", systemImage: "lock.shield")
                    Link(destination: URL(string: Config.whatsapp)!) {
                        Label("الدعم عبر واتساب", systemImage: "message.fill")
                    }
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("حذف الحساب", systemImage: "person.crop.circle.badge.xmark")
                    }
                    Button(role: .destructive) { confirmLogout = true } label: {
                        Label("تسجيل الخروج", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }

                Section {
                    Text("الإصدار \(Config.version)").font(.caption).foregroundColor(.secondary).frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)
            }
            .navigationTitle("حسابي")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $app.showNotifications) { NotificationsView() }
            .confirmationDialog("تسجيل الخروج؟ ستُحذف الفيديوهات والوثائق المحمّلة من هذا الهاتف.", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("تسجيل الخروج", role: .destructive) { app.logout() }
                Button("إلغاء", role: .cancel) {}
            }
            .confirmationDialog("حذف حسابك نهائياً؟", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("نعم، احذف حسابي", role: .destructive) { requestDeletion() }
                Button("إلغاء", role: .cancel) {}
            } message: {
                Text("سيُحذف حسابك وبياناتك الشخصية (الملف الشخصي، التعليقات، الرسائل، نتائج الاختبارات) خلال 30 يوماً على الأكثر، وستفقد الوصول إلى دوراتك. لا يمكن التراجع بعد الحذف.")
            }
            .alert("تم استلام طلب الحذف", isPresented: $deleteDone) {
                Button("حسناً") { app.logout() }
            } message: {
                Text("سيُحذف حسابك خلال 30 يوماً على الأكثر، وستصلك رسالة تأكيد على بريدك. سيتم تسجيل خروجك الآن.")
            }
            .alert("تعذّر إرسال الطلب", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
                Button("حسناً", role: .cancel) {}
            } message: { Text(deleteError ?? "") }
        }
    }

    /// طلب حذف الحساب من داخل التطبيق: يصل للإدارة في «رسائل الأساتذة» ثم يُحذف الحساب
    private func requestDeletion() {
        guard !deleting else { return }
        deleting = true
        let u = app.user
        let body = "🗑️ طلب حذف الحساب من التطبيق\nالاسم: \(u?.displayName ?? "")\nالبريد: \(u?.email ?? "")\nالمعرّف: #\(u?.id ?? 0)\nيطلب الأستاذ حذف حسابه وبياناته نهائياً."
        Task {
            defer { deleting = false }
            do {
                try await Api.shared.sendSupport(body)
                deleteDone = true
            } catch {
                deleteError = "تأكد من الاتصال بالإنترنت ثم أعد المحاولة."
            }
        }
    }

    private func row(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: icon).foregroundColor(.primary)
                Spacer()
                Image(systemName: "chevron.backward").font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

struct NotificationsView: View {
    @EnvironmentObject var app: AppState
    @State private var items: [AppNotification]?
    @State private var error: String?

    var body: some View {
        Group {
            if let items {
                if items.isEmpty {
                    EmptyStateView(icon: "bell.slash", text: "لا توجد إشعارات بعد.\nستجد هنا تنبيهات الحصص المباشرة والاختبارات والرسوم.")
                } else {
                    List(items) { n in
                        Button { open(n) } label: {
                            HStack(alignment: .top, spacing: 12) {
                                let st = style(n.type ?? "")
                                Image(systemName: st.0).foregroundColor(st.1)
                                    .frame(width: 40, height: 40).background(Circle().fill(st.1.opacity(0.14)))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(n.title ?? "").font(.subheadline.bold()).foregroundColor(.primary)
                                    Text(n.body ?? "").font(.subheadline).foregroundColor(.primary)
                                    Text(relativeDate(n.created ?? 0)).font(.caption2).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
            } else if let error {
                EmptyStateView(icon: "wifi.exclamationmark", text: error)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("الإشعارات")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { items = try await Api.shared.notifications() } catch { self.error = error.localizedDescription }
        }
        .refreshable { items = (try? await Api.shared.notifications()) ?? items }
    }

    private func style(_ t: String) -> (String, Color) {
        switch t {
        case "live": return ("video.fill", .fahRed)
        case "fees": return ("creditcard.fill", .orange)
        case "exam": return ("checklist", .fahGreen)
        default: return ("megaphone.fill", .fahBlue)
        }
    }

    private func open(_ n: AppNotification) {
        guard let s = n.url, !s.isEmpty, let u = URL(string: s) else {
            if n.type == "exam" { app.tab = 1 }
            return
        }
        let host = (u.host ?? "").replacingOccurrences(of: "www.", with: "")
        if host == Config.siteHost { app.openOnPlatform(s) } else { UIApplication.shared.open(u) }
    }
}
