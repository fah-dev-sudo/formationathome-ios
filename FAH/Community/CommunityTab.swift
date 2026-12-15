import SwiftUI
import PhotosUI

/// تبويب «المجتمع»: المنشورات، الإعجابات والتعليقات، والتواصل مع الإدارة
struct CommunityTab: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var net: Net
    @State private var posts: [FeedPost] = []
    @State private var more = false
    @State private var loading = false
    @State private var error: String?
    @State private var showCompose = false
    @State private var commentsFor: FeedPost?

    var body: some View {
        NavigationStack {
            Group {
                if posts.isEmpty && loading {
                    ProgressView("جارٍ التحميل…")
                } else if posts.isEmpty, let error {
                    EmptyStateView(icon: "wifi.exclamationmark", text: error, action: "إعادة المحاولة") { Task { await load() } }
                } else {
                    List {
                        Section { supportCard }
                        ForEach(posts) { p in
                            PostCard(post: p, me: app.user, onLike: { like(p) }, onComments: { commentsFor = p }, onDelete: { delete(p) })
                                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .onAppear { if p.id == posts.last?.id && more { Task { await load(more: true) } } }
                        }
                        if posts.isEmpty {
                            Text("لا توجد منشورات بعد.").foregroundColor(.secondary).frame(maxWidth: .infinity)
                                .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { await load() }
                }
            }
            .background(Color.fahBg.ignoresSafeArea())
            .navigationTitle("المجتمع")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    // النشر في المجتمع خاص بالإدارة فقط؛ الأساتذة يتفاعلون بالإعجاب والتعليق
                    if app.user?.isManager ?? false {
                        Button { showCompose = true } label: { Image(systemName: "square.and.pencil") }
                            .disabled(!net.isOnline)
                    }
                }
            }
            .sheet(isPresented: $showCompose) {
                ComposeView { Task { await load() } }
                    .environment(\.layoutDirection, .rightToLeft)
                    .environmentObject(app)
            }
            .sheet(item: $commentsFor) { p in
                CommentsView(post: p) { count in
                    if let i = posts.firstIndex(where: { $0.id == p.id }) { posts[i].comments = count }
                }
                .environment(\.layoutDirection, .rightToLeft)
                .environmentObject(app)
            }
        }
        .task {
            if posts.isEmpty { await load() }
            app.badges.feed = 0
        }
    }

    private var supportCard: some View {
        NavigationLink {
            if app.user?.isManager ?? false { SupportInboxView() } else { SupportChatView(teacher: 0) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "bubble.left.and.bubble.right.fill").foregroundColor(.white)
                    .frame(width: 42, height: 42).background(Circle().fill(Color.fahBlue))
                VStack(alignment: .leading) {
                    Text(app.user?.isManager ?? false ? "رسائل الأساتذة" : "تواصل مع الإدارة").font(.subheadline.bold())
                    Text("أسئلتك وملاحظاتك تصل مباشرة لفريق المنصة").font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                if (app.badges.messages ?? 0) > 0 {
                    Text("\(app.badges.messages ?? 0)").font(.caption.bold()).foregroundColor(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Color.fahRed))
                }
            }
        }
    }

    private func load(more loadMore: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let r = try await Api.shared.feed(before: loadMore ? (posts.last?.id ?? 0) : 0)
            let list = r.posts ?? []
            posts = loadMore ? posts + list.filter { n in !posts.contains { $0.id == n.id } } : list
            more = r.more ?? false
            error = nil
        } catch let e as ApiError {
            if e.isAuth { app.handleAuthError() } else { error = e.message }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func like(_ p: FeedPost) {
        guard let i = posts.firstIndex(where: { $0.id == p.id }) else { return }
        let was = posts[i].liked ?? false
        posts[i].liked = !was
        posts[i].likes = max(0, (posts[i].likes ?? 0) + (was ? -1 : 1))
        Task {
            if let r = try? await Api.shared.like(p.id), let j = posts.firstIndex(where: { $0.id == p.id }) {
                posts[j].liked = r.liked
                posts[j].likes = r.likes
            }
        }
    }

    private func delete(_ p: FeedPost) {
        Task {
            do {
                try await Api.shared.deletePost(p.id)
                posts.removeAll { $0.id == p.id }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct PostCard: View {
    let post: FeedPost
    let me: User?
    let onLike: () -> Void
    let onComments: () -> Void
    let onDelete: () -> Void
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AvatarView(url: post.author?.avatar, name: post.author?.name ?? "")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(post.author?.name ?? "").font(.subheadline.bold())
                        if post.author?.manager ?? false { Image(systemName: "checkmark.seal.fill").font(.caption).foregroundColor(.fahBlue) }
                    }
                    Text(relativeDate(post.created ?? 0)).font(.caption2).foregroundColor(.secondary)
                }
                Spacer()
                if post.pinned ?? false { Image(systemName: "pin.fill").foregroundColor(.fahGold) }
                if (me?.isManager ?? false) || post.author?.id == me?.id {
                    Menu {
                        Button(role: .destructive) { confirmDelete = true } label: { Label("حذف المنشور", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis").padding(6) }
                }
            }
            if let c = post.content, !c.isEmpty {
                Text(c).font(.body).fixedSize(horizontal: false, vertical: true)
            }
            if let imgs = post.images, !imgs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(imgs, id: \.url) { im in
                            AsyncImage(url: URL(string: im.url)) { img in img.resizable().scaledToFill() } placeholder: { Color.fahBg }
                                .frame(width: imgs.count == 1 ? UIScreen.main.bounds.width - 56 : 220, height: 220)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
            }
            Divider()
            HStack {
                Button(action: onLike) {
                    Label("\(post.likes ?? 0)", systemImage: (post.liked ?? false) ? "heart.fill" : "heart")
                        .foregroundColor((post.liked ?? false) ? .fahRed : .secondary)
                }
                Spacer()
                Button(action: onComments) {
                    Label("\(post.comments ?? 0) تعليق", systemImage: "bubble.right").foregroundColor(.secondary)
                }
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(.systemBackground)))
        .confirmationDialog("حذف هذا المنشور؟", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("حذف", role: .destructive, action: onDelete)
            Button("إلغاء", role: .cancel) {}
        }
    }
}

struct ComposeView: View {
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var app: AppState
    @State private var text = ""
    @State private var pinned = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var images: [UIImage] = []
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("بماذا تفكر؟ شارك سؤالاً أو تجربة مع زملائك…", text: $text, axis: .vertical).lineLimit(5...12)
                }
                Section {
                    PhotosPicker(selection: $picks, maxSelectionCount: 4, matching: .images) {
                        Label("إضافة صور (حتى 4)", systemImage: "photo.on.rectangle")
                    }
                    if !images.isEmpty {
                        ScrollView(.horizontal) {
                            HStack { ForEach(images.indices, id: \.self) { i in
                                Image(uiImage: images[i]).resizable().scaledToFill().frame(width: 80, height: 80).clipShape(RoundedRectangle(cornerRadius: 10))
                            } }
                        }
                    }
                }
                if app.user?.isManager ?? false {
                    Toggle("تثبيت المنشور في الأعلى", isOn: $pinned)
                }
                if let error { Text(error).foregroundColor(.fahRed) }
            }
            .navigationTitle("منشور جديد")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if sending { ProgressView() } else {
                        Button("نشر") { send() }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty)
                    }
                }
            }
            .onChange(of: picks) { items in
                Task {
                    var out: [UIImage] = []
                    for it in items {
                        if let d = try? await it.loadTransferable(type: Data.self), let im = UIImage(data: d) { out.append(im) }
                    }
                    images = out
                }
            }
        }
    }

    private func send() {
        sending = true
        error = nil
        Task {
            defer { sending = false }
            do {
                let files = images.compactMap { im -> (mime: String, data: Data)? in
                    resized(im).jpegData(compressionQuality: 0.8).map { (mime: "image/jpeg", data: $0) }
                }
                try await Api.shared.createPost(content: text.trimmingCharacters(in: .whitespacesAndNewlines), images: files, pinned: pinned)
                onDone()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func resized(_ im: UIImage, max side: CGFloat = 1600) -> UIImage {
        let s = im.size
        let k = min(1, side / max(s.width, s.height))
        guard k < 1 else { return im }
        let size = CGSize(width: s.width * k, height: s.height * k)
        return UIGraphicsImageRenderer(size: size).image { _ in im.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

struct CommentsView: View {
    let post: FeedPost
    let onCount: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var app: AppState
    @State private var comments: [CComment] = []
    @State private var text = ""
    @State private var loading = true
    @State private var sending = false
    @State private var replyTo: CComment?
    @State private var reportTarget: CComment?
    @State private var notice: String?
    @State private var blockedTick = 0
    @FocusState private var focused: Bool

    private var visible: [CComment] {
        _ = blockedTick
        return comments.filter { !BlockList.isBlocked($0.user?.id) }
    }
    private var roots: [CComment] { visible.filter { ($0.parent ?? 0) == 0 } }
    private func replies(_ id: Int) -> [CComment] { visible.filter { $0.parent == id } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if loading {
                    ProgressView().frame(maxHeight: .infinity)
                } else if roots.isEmpty {
                    EmptyStateView(icon: "bubble.right", text: "لا توجد تعليقات بعد. كن أول من يعلّق!")
                } else {
                    List {
                        ForEach(roots) { c in
                            row(c, reply: false)
                            ForEach(replies(c.id)) { r in row(r, reply: true) }
                        }
                    }
                    .listStyle(.plain)
                }
                if let notice {
                    Text(notice).font(.caption).foregroundColor(.fahBlue).padding(.horizontal).padding(.top, 6)
                }
                if let r = replyTo {
                    HStack {
                        Text("الرد على \(r.user?.name ?? "")").font(.caption.bold()).foregroundColor(.fahBlue)
                        Spacer()
                        Button { replyTo = nil } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                    }
                    .padding(.horizontal).padding(.vertical, 6).background(Color.fahBg)
                }
                HStack {
                    TextField(replyTo == nil ? "اكتب تعليقاً…" : "اكتب ردك…", text: $text, axis: .vertical).lineLimit(1...4)
                        .focused($focused)
                        .padding(10).background(RoundedRectangle(cornerRadius: 20).fill(Color.fahBg))
                    Button { send() } label: { Image(systemName: "paperplane.fill").font(.title3) }
                        .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding()
            }
            .navigationTitle("التعليقات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("إغلاق") { dismiss() } } }
            .confirmationDialog("الإبلاغ عن تعليق مسيء؟", isPresented: Binding(get: { reportTarget != nil }, set: { if !$0 { reportTarget = nil } }), titleVisibility: .visible) {
                Button("إبلاغ الإدارة", role: .destructive) { if let c = reportTarget { report(c) } }
                Button("إلغاء", role: .cancel) {}
            } message: { Text("سيُرسل التعليق إلى إدارة المنصة لمراجعته وحذفه إن خالف القواعد.") }
        }
        .task {
            comments = (try? await Api.shared.comments(post.id).comments) ?? []
            loading = false
        }
    }

    @ViewBuilder
    private func row(_ c: CComment, reply: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(url: c.user?.avatar, name: c.user?.name ?? "", size: reply ? 28 : 34)
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(c.user?.name ?? "").font(.caption.bold())
                        if c.user?.manager ?? false { Image(systemName: "checkmark.seal.fill").font(.caption2).foregroundColor(.fahBlue) }
                        Spacer(minLength: 0)
                        Menu {
                            if c.user?.id != app.user?.id {
                                Button { reportTarget = c } label: { Label("إبلاغ عن التعليق", systemImage: "exclamationmark.bubble") }
                            }
                            if c.user?.id != app.user?.id && !(c.user?.manager ?? false) {
                                Button(role: .destructive) {
                                    BlockList.block(c.user?.id); blockedTick += 1
                                    notice = "لن تظهر لك تعليقات \(c.user?.name ?? "هذا المستخدم") بعد الآن."
                                } label: { Label("حظر \(c.user?.name ?? "المستخدم")", systemImage: "hand.raised") }
                            }
                            if c.can_delete ?? false {
                                Button(role: .destructive) { delete(c) } label: { Label("حذف", systemImage: "trash") }
                            }
                        } label: { Image(systemName: "ellipsis").font(.caption).foregroundColor(.secondary).padding(4) }
                    }
                    Text(c.content ?? "").font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.fahBg))
                HStack(spacing: 16) {
                    Text(relativeDate(c.created ?? 0)).font(.caption2).foregroundColor(.secondary)
                    Button { like(c) } label: {
                        Text((c.liked ?? false) ? "أعجبني" : "إعجاب").font(.caption.bold())
                            .foregroundColor((c.liked ?? false) ? .fahRed : .secondary)
                    }.buttonStyle(.borderless)
                    Button { replyTo = c; focused = true } label: {
                        Text("رد").font(.caption.bold()).foregroundColor(.secondary)
                    }.buttonStyle(.borderless)
                    if (c.likes ?? 0) > 0 {
                        Label("\(c.likes ?? 0)", systemImage: "heart.fill").font(.caption2).foregroundColor(.fahRed)
                    }
                }
                .padding(.leading, 8)
            }
        }
        .padding(.leading, reply ? 40 : 0)
        .listRowSeparator(.hidden)
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = replyTo.map { ($0.parent ?? 0) != 0 ? ($0.parent ?? 0) : $0.id } ?? 0
        sending = true
        Task {
            defer { sending = false }
            if let r = try? await Api.shared.addComment(post.id, t, parent: parent) {
                comments.append(r.comment)
                text = ""; replyTo = nil
                onCount(r.comments ?? comments.count)
            }
        }
    }

    private func like(_ c: CComment) {
        guard let i = comments.firstIndex(where: { $0.id == c.id }) else { return }
        let was = comments[i].liked ?? false
        comments[i].liked = !was
        comments[i].likes = max(0, (comments[i].likes ?? 0) + (was ? -1 : 1))
        Task {
            if let r = try? await Api.shared.likeComment(c.id), let j = comments.firstIndex(where: { $0.id == c.id }) {
                comments[j].liked = r.liked
                comments[j].likes = r.likes
            }
        }
    }

    private func report(_ c: CComment) {
        let body = "🚩 بلاغ عن تعليق مسيء\nالمنشور: #\(post.id)\nالتعليق: #\(c.id)\nالكاتب: \(c.user?.name ?? "") (#\(c.user?.id ?? 0))\nالنص: \(c.content ?? "")"
        Task {
            try? await Api.shared.sendSupport(body)
            notice = "وصل بلاغك إلى الإدارة وستتم مراجعته خلال 24 ساعة."
        }
    }

    private func delete(_ c: CComment) {
        Task {
            if (try? await Api.shared.deleteComment(c.id)) != nil {
                comments.removeAll { $0.id == c.id || $0.parent == c.id }
                onCount(comments.count)
            }
        }
    }
}

struct SupportChatView: View {
    let teacher: Int
    @EnvironmentObject var app: AppState
    @State private var messages: [SupportMessage] = []
    @State private var title = "تواصل مع الإدارة"
    @State private var text = ""
    @State private var sending = false
    @State private var error: String?
    private let timer = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if messages.isEmpty {
                            Text("اكتب رسالتك وسيرد عليك فريق المنصة في أقرب وقت.").font(.footnote).foregroundColor(.secondary).padding(30)
                        }
                        ForEach(messages) { m in bubble(m).id(m.id) }
                    }
                    .padding()
                }
                .onChange(of: messages.count) { _ in
                    if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            if let error { Text(error).font(.caption).foregroundColor(.fahRed) }
            HStack {
                TextField("اكتب رسالتك…", text: $text, axis: .vertical).lineLimit(1...5)
                    .padding(10).background(RoundedRectangle(cornerRadius: 20).fill(Color(.systemBackground)))
                Button { send() } label: { Image(systemName: "paperplane.fill").font(.title3) }
                    .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
        }
        .background(Color.fahBg.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onReceive(timer) { _ in Task { await load() } }
    }

    private func bubble(_ m: SupportMessage) -> some View {
        // رسائلي على جهة، ورسائل الطرف الآخر على الجهة المقابلة
        let mine = (app.user?.isManager ?? false) ? (m.from_staff ?? false) : !(m.from_staff ?? false)
        return HStack {
            if mine { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 3) {
                if !mine, let n = m.sender?.name, !n.isEmpty { Text(n).font(.caption2.bold()).foregroundColor(.fahBlue) }
                Text(m.body ?? "").foregroundColor(mine ? .white : .primary)
                Text(relativeDate(m.created ?? 0)).font(.caption2).foregroundColor(mine ? .white.opacity(0.8) : .secondary)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 16).fill(mine ? Color.fahBlue : Color(.systemBackground)))
            if !mine { Spacer(minLength: 40) }
        }
    }

    private func load() async {
        do {
            let t = try await Api.shared.support(teacher: teacher)
            messages = t.messages ?? []
            if teacher > 0, let n = t.teacher?.name { title = n }
            error = nil
            if teacher == 0 { app.badges.messages = 0 }
        } catch let e as ApiError {
            if messages.isEmpty { error = e.message }
        } catch {}
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        sending = true
        Task {
            defer { sending = false }
            do {
                try await Api.shared.sendSupport(t, teacher: teacher)
                text = ""
                await load()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct SupportInboxView: View {
    @State private var threads: [ThreadSummary] = []
    @State private var loading = true

    var body: some View {
        List(threads) { t in
            NavigationLink {
                SupportChatView(teacher: t.teacher?.id ?? 0)
            } label: {
                HStack(spacing: 10) {
                    AvatarView(url: t.teacher?.avatar, name: t.teacher?.name ?? "")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.teacher?.name ?? "").font(.subheadline.bold())
                        Text(t.last ?? "").font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text(relativeDate(t.updated ?? 0)).font(.caption2).foregroundColor(.secondary)
                        if (t.unread ?? 0) > 0 {
                            Text("\(t.unread ?? 0)").font(.caption2.bold()).foregroundColor(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Color.fahRed))
                        }
                    }
                }
            }
        }
        .overlay { if loading { ProgressView() } else if threads.isEmpty { EmptyStateView(icon: "tray", text: "لا توجد رسائل.") } }
        .navigationTitle("رسائل الأساتذة")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        threads = (try? await Api.shared.threads().threads) ?? threads
        loading = false
    }
}


/// قائمة المستخدمين المحظورين محلياً: تُخفى تعليقاتهم عن هذا الجهاز
enum BlockList {
    private static let key = "fah.blocked.users"
    static func isBlocked(_ id: Int?) -> Bool {
        guard let id else { return false }
        return (UserDefaults.standard.array(forKey: key) as? [Int] ?? []).contains(id)
    }
    static func block(_ id: Int?) {
        guard let id else { return }
        var a = UserDefaults.standard.array(forKey: key) as? [Int] ?? []
        if !a.contains(id) { a.append(id) }
        UserDefaults.standard.set(a, forKey: key)
    }
}
